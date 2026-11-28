import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/domain/conflict_data.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/sync_record.dart';
import 'package:plumo/features/sync/domain/sync_scope.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/sync/data/json_sync_records.dart';
import 'package:plumo/features/sync/data/json_sync_bindings.dart';
import 'package:plumo/features/sync/data/git/git_sync_backends.dart';
import 'package:plumo/features/sync/application/sync_safety.dart';

import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

final class _Crash implements Exception {
  const _Crash(this.point);
  final String point;
}

/// Conflict data on two devices (ADR-018; doc 16, "Cases"): every case
/// keeps both versions, and the receiving device ends with the same files.
void main() {
  late SyncFixture fixture;
  late SyncDevice a;
  late SyncDevice b;

  Future<SyncBinding> bindingOf(SyncDevice d) async =>
      (await d.bindings.load()).bindings.single;

  Future<SyncOutcome> sync(SyncDevice d) async =>
      d.step().run(await bindingOf(d));

  Map<String, List<int>> synced(SyncDevice d) => <String, List<int>>{
    for (final String path in listing(d.folder))
      if (isSyncedPath(path) &&
          File(p.join(d.folder, path)).statSync().type ==
              FileSystemEntityType.file)
        path: File(p.join(d.folder, path)).readAsBytesSync(),
  };

  String read(SyncDevice d, String path) =>
      File(p.join(d.folder, path)).readAsStringSync();

  bool exists(SyncDevice d, String path) =>
      File(p.join(d.folder, path)).existsSync();

  ConflictRecord recordOn(SyncDevice d, String id) => ConflictRecord.decode(
    File(p.join(d.folder, recordPathOf(id))).readAsBytesSync(),
  );

  /// B integrates A's change; returns the one conflict B recorded.
  Future<ConflictRecord> conflictOnB() async {
    expect(await sync(a), isA<SyncDone>());
    final SyncOutcome outcome = await sync(b);
    final SyncReport report = (outcome as SyncDone).report!;
    expect(report.conflicts, hasLength(1), reason: '$report');
    return recordOn(b, report.conflicts.single);
  }

  /// A integrates B's result: both end with the same synced files.
  Future<void> converge() async {
    expect(await sync(a), isA<SyncDone>());
    expect(synced(a), synced(b));
  }

  setUp(() async {
    fixture = SyncFixture(tempFolder('conflicts').path);
    a = fixture.device('a');
    writeText(a.folder, 'Plan.md', 'plan\nline two\nline three\n');
    writeText(a.folder, 'Other.md', 'other\n');
    final SyncEnabled up = await a.enabler.enableWithUpload(
      vault: a.vault,
      storage: a.storage,
      remoteUrl: fixture.remote,
    ) as SyncEnabled;
    b = fixture.device('b');
    await b.enabler.enableWithDownload(
      vault: b.vault,
      storage: b.storage,
      vaultId: up.binding.vaultId,
      remoteUrl: fixture.remote,
    );
  });

  test('both modified: one version at the path, the other as a copy, every '
      'version an object, and the other device gets the same files', () async {
    writeText(a.folder, 'Plan.md', 'A rewrote it\n');
    writeText(b.folder, 'Plan.md', 'B rewrote it\n');
    writeText(b.folder, 'Other.md', 'other, B\n');

    final ConflictRecord r = await conflictOnB();

    expect(r.kind, ConflictKind.bothModified);
    expect(r.placed.path, 'Plan.md');
    final String copy = r.copy!.path!;
    expect(copy, copyPathOf('Plan.md', r.conflictId));
    expect(
      <String>{read(b, 'Plan.md'), read(b, copy)},
      <String>{'A rewrote it\n', 'B rewrote it\n'},
    );
    for (final String hash in <String>[
      r.base!.hash!,
      ...r.sides.map((s) => s.hash!),
    ]) {
      expect(exists(b, objectPathOf(hash)), isTrue);
    }
    expect(read(b, 'Other.md'), 'other, B\n', reason: 'unrelated changes sync');
    await converge();
    expect(recordOn(a, r.conflictId).encode(), r.encode());
  });

  test('delete vs. edit: the edit stays at its path, the deletion is only '
      'recorded', () async {
    deleteFile(a.folder, 'Plan.md');
    writeText(b.folder, 'Plan.md', 'B edited\n');

    final ConflictRecord r = await conflictOnB();

    expect(r.kind, ConflictKind.deleteVsEdit);
    expect(r.copy, isNull);
    expect(read(b, 'Plan.md'), 'B edited\n');
    await converge();
    expect(read(a, 'Plan.md'), 'B edited\n', reason: 'never lost');
  });

  test('edit vs. delete, the other way round', () async {
    writeText(a.folder, 'Plan.md', 'A edited\n');
    deleteFile(b.folder, 'Plan.md');

    final ConflictRecord r = await conflictOnB();

    expect(r.kind, ConflictKind.deleteVsEdit);
    expect(read(b, 'Plan.md'), 'A edited\n');
    await converge();
  });

  test('a certain rename and an edit both apply, without a conflict', () async {
    File(p.join(a.folder, 'Plan.md'))
        .renameSync(p.join(a.folder, 'Roadmap.md'));
    writeText(b.folder, 'Plan.md', 'plan\nline two\nline three, B\n');
    expect(await sync(a), isA<SyncDone>());

    final SyncReport report = ((await sync(b)) as SyncDone).report!;

    expect(report.conflicts, isEmpty);
    expect(exists(b, 'Plan.md'), isFalse);
    expect(read(b, 'Roadmap.md'), 'plan\nline two\nline three, B\n');
    await converge();
  });

  test('an uncertain rename vs. an edit keeps both', () async {
    File(p.join(a.folder, 'Plan.md'))
        .renameSync(p.join(a.folder, 'Roadmap.md'));
    writeText(a.folder, 'Roadmap.md', 'plan\nline two\nline three, A\n');
    writeText(b.folder, 'Plan.md', 'B rewrote the plan\n');

    final ConflictRecord r = await conflictOnB();

    expect(r.kind, ConflictKind.renameVsEdit);
    expect(read(b, 'Plan.md'), 'B rewrote the plan\n');
    expect(r.copy!.path, copyPathOf('Roadmap.md', r.conflictId));
    expect(read(b, r.copy!.path!), 'plan\nline two\nline three, A\n');
    expect(exists(b, 'Roadmap.md'), isFalse);
    await converge();
  });

  test('rename vs. rename: the destination that sorts first keeps its '
      'version; the other is a copy', () async {
    File(p.join(a.folder, 'Plan.md')).renameSync(p.join(a.folder, 'Z.md'));
    File(p.join(b.folder, 'Plan.md')).renameSync(p.join(b.folder, 'Alpha.md'));
    writeText(b.folder, 'Alpha.md', 'plan\nline two\nline three, B\n');

    final ConflictRecord r = await conflictOnB();

    expect(r.kind, ConflictKind.renameVsRename);
    expect(r.placed.path, 'Alpha.md');
    expect(r.copy!.path, copyPathOf('Z.md', r.conflictId));
    expect(exists(b, 'Z.md'), isFalse);
    expect(exists(b, 'Plan.md'), isFalse);
    await converge();
  });

  test('add vs. add at one path keeps both', () async {
    writeText(a.folder, 'New.md', 'A added\n');
    writeText(b.folder, 'New.md', 'B added\n');

    final ConflictRecord r = await conflictOnB();

    expect(r.kind, ConflictKind.addVsAdd);
    expect(r.base, isNull);
    expect(
      <String>{read(b, 'New.md'), read(b, r.copy!.path!)},
      <String>{'A added\n', 'B added\n'},
    );
    await converge();
  });

  test('a copy name another file holds: nothing written, a blocked record '
      'keeps every version, and the step goes on once the name is '
      'free', () async {
    writeText(a.folder, 'Plan.md', 'A rewrote it\n');
    writeText(b.folder, 'Plan.md', 'B rewrote it\n');
    // The copy's name, taken in advance by a note of the user's.
    final String id = conflictIdOf(
      vaultId: (await bindingOf(b)).vaultId.value,
      base: (
        path: 'Plan.md',
        hash: contentHash(utf8.encode('plan\nline two\nline three\n')),
      ),
      a: (
        op: SideOp.modified,
        path: 'Plan.md',
        hash: contentHash(utf8.encode('A rewrote it\n')),
      ),
      b: (
        op: SideOp.modified,
        path: 'Plan.md',
        hash: contentHash(utf8.encode('B rewrote it\n')),
      ),
    );
    final String copy = copyPathOf('Plan.md', id);
    writeText(b.folder, copy, 'a note of my own\n');
    expect(await sync(a), isA<SyncDone>());
    final SyncBinding bound = await bindingOf(b);

    final SyncOutcome outcome = await sync(b);

    expect(outcome, isA<SyncBlocked>());
    final SyncBlocked blocked = outcome as SyncBlocked;
    expect(blocked.reason, BlockReason.copyNameTaken);
    expect(blocked.paths, <String>[copy]);
    expect(read(b, copy), 'a note of my own\n');
    expect(read(b, 'Plan.md'), 'B rewrote it\n');
    expect(
      exists(b, objectPathOf(contentHash(utf8.encode('A rewrote it\n')))),
      isFalse,
      reason: 'no orphaned objects',
    );
    expect(exists(b, recordPathOf(id)), isFalse);
    // The record keeps the other version, the base, and the occupant.
    final SyncRecord record =
        ((await b.records.load(bound.bindingId)) as RecordFound).record;
    expect(record.state, RecordState.blocked);
    expect(record.copiesBlocked, <String>[id]);
    for (final String text in <String>[
      'A rewrote it\n',
      'B rewrote it\n',
      'plan\nline two\nline three\n',
      'a note of my own\n',
    ]) {
      final List<int> bytes = utf8.encode(text);
      expect(
        utf8.decode(
          await b.records.version(bound.bindingId, contentHash(bytes)),
        ),
        text,
      );
    }
    // Every later step and startup recovery report it, unchanged.
    expect(await sync(b), isA<SyncBlocked>());
    expect(await b.step().recover(bound), isA<SyncBlocked>());

    // The user renames their note; retrying plans again and records the
    // conflict as usual.
    File(p.join(b.folder, copy)).renameSync(p.join(b.folder, 'Mine.md'));
    await b.step().retryBlocked(bound);
    final SyncReport report = ((await sync(b)) as SyncDone).report!;

    expect(report.conflicts, <String>[id]);
    expect(
      <String>{read(b, 'Plan.md'), read(b, copy)},
      <String>{'A rewrote it\n', 'B rewrote it\n'},
    );
    expect(read(b, 'Mine.md'), 'a note of my own\n');
    await converge();
  });

  test('a blocked copy name is device-local, survives a restart, and '
      'replans once the name is free', () async {
    writeText(a.folder, 'Plan.md', 'A rewrote it\n');
    writeText(b.folder, 'Plan.md', 'B rewrote it\n');
    final String id = conflictIdOf(
      vaultId: (await bindingOf(b)).vaultId.value,
      base: (
        path: 'Plan.md',
        hash: contentHash(utf8.encode('plan\nline two\nline three\n')),
      ),
      a: (
        op: SideOp.modified,
        path: 'Plan.md',
        hash: contentHash(utf8.encode('A rewrote it\n')),
      ),
      b: (
        op: SideOp.modified,
        path: 'Plan.md',
        hash: contentHash(utf8.encode('B rewrote it\n')),
      ),
    );
    final String copy = copyPathOf('Plan.md', id);
    writeText(b.folder, copy, 'a note of my own\n');
    expect(await sync(a), isA<SyncDone>());
    final SyncBinding bound = await bindingOf(b);
    final String target = bound.target;
    final String? remoteBefore = fixture.remoteTip(target);
    final Map<String, List<int>> vaultBefore = synced(b);

    expect(await sync(b), isA<SyncBlocked>());

    // Device-local: the record is in B's sync area, never in the vault,
    // and nothing of it reaches the remote or the other device.
    final Directory recordDir = Directory(
      p.join(b.bindings.folder.path, '${bound.bindingId}.record'),
    );
    expect(recordDir.existsSync(), isTrue);
    expect(p.isWithin(b.folder, recordDir.path), isFalse);
    expect(synced(b), vaultBefore, reason: 'the vault is unchanged');
    expect(fixture.remoteTip(target), remoteBefore);
    expect(await sync(a), isA<SyncDone>());
    expect(exists(a, copy), isFalse);
    expect(
      listing(a.folder).where((String f) => f.startsWith('.plumo/conflicts')),
      isEmpty,
    );

    // A restart: every store and the step built again over the same
    // folders, as a new process would.
    final JsonSyncBindings bindings = JsonSyncBindings(b.bindings.folder);
    final GitSyncBackends backends = GitSyncBackends(
      bindings,
      folderOf: (VaultId v) => b.folders[v]!,
    );
    final SyncStep restarted = SyncStep(
      bindings: bindings,
      records: JsonSyncRecords(b.bindings.folder),
      backends: backends,
      safety: SyncSafety(vaults: b, bindings: bindings, backends: backends),
      storage: SerializedVaultStorage(LocalVaultStorage(b.folder)),
      hooks: FakeSyncHooks(),
    );
    final SyncOutcome recovered = await restarted.recover(bound);
    expect(
      recovered,
      isA<SyncBlocked>().having(
        (SyncBlocked s) => s.reason,
        'reason',
        BlockReason.copyNameTaken,
      ),
    );
    expect(await restarted.run(bound), isA<SyncBlocked>());
    expect(read(b, copy), 'a note of my own\n');

    // The name freed: Retry plans again from the files as they are now.
    File(p.join(b.folder, copy)).renameSync(p.join(b.folder, 'Mine.md'));
    await restarted.retryBlocked(bound);
    final SyncReport report =
        ((await restarted.run(bound)) as SyncDone).report!;
    expect(report.conflicts, <String>[id]);
    expect(read(b, 'Mine.md'), 'a note of my own\n');
    expect(await restarted.records.load(bound.bindingId), isA<NoRecord>());
    await converge();
  });

  group('killed while a conflict is created', () {
    for (final String point in <String>[
      'prepared',
      'applying:0',
      'applying:2',
      'applying:4',
      'applied',
      'committed',
    ]) {
      test('at "$point": one record, one copy, nothing lost', () async {
        writeText(a.folder, 'Plan.md', 'A rewrote it\n');
        writeText(b.folder, 'Plan.md', 'B rewrote it\n');
        expect(await sync(a), isA<SyncDone>());
        final SyncBinding bound = await bindingOf(b);

        await expectLater(
          b
              .step(
                fail: (String at) {
                  if (at == point) throw _Crash(at);
                },
              )
              .run(bound),
          throwsA(isA<_Crash>()),
        );
        await b.step().recover(bound);
        expect(await sync(b), isA<SyncDone>());

        final List<String> records = <String>[
          for (final String path in listing(b.folder))
            if (conflictIdOfRecordPath(path) != null) path,
        ];
        expect(records, hasLength(1));
        final List<String> copies = <String>[
          for (final String path in listing(b.folder))
            if (looksLikeCopy(path)) path,
        ];
        expect(copies, hasLength(1));
        expect(
          <String>{read(b, 'Plan.md'), read(b, copies.single)},
          <String>{'A rewrote it\n', 'B rewrote it\n'},
        );
        await converge();
      });
    }
  });
}
