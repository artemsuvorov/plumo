import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/conflict_state.dart';
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/domain/conflict_data.dart';
import 'package:plumo/features/sync/domain/conflict_resolution.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/sync_record.dart';
import 'package:plumo/features/sync/domain/sync_scope.dart';

import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

final class _Crash implements Exception {
  const _Crash(this.point);
  final String point;
}

Uint8List _b(String s) => Uint8List.fromList(utf8.encode(s));

/// Resolving conflicts (ADR-018, sections 7–9): every choice, under a
/// record, an event that is kept with every removed version, and two
/// devices that resolve differently.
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

  Future<ConflictState> stateOf(SyncDevice d) => readConflictState(d.storage);

  Future<SyncOutcome> resolve(
    SyncDevice d,
    ConflictRecord r,
    ResolutionPlan plan, {
    SyncStep? step,
  }) async => (step ?? d.step()).resolve(
    await bindingOf(d),
    conflictId: r.conflictId,
    choice: plan.choice,
    outcome: plan.outcome,
  );

  setUp(() async {
    fixture = SyncFixture(tempFolder('resolve').path);
    a = fixture.device('a');
    writeText(a.folder, 'Plan.md', 'plan\n');
    // A second note, so that deleting Plan.md is not most of the vault.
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

  /// A both-modified conflict, recorded on B and received by A.
  Future<ConflictRecord> conflict() async {
    writeText(a.folder, 'Plan.md', 'A\n');
    writeText(b.folder, 'Plan.md', 'B\n');
    await sync(a);
    await sync(b);
    await sync(a);
    expect(synced(a), synced(b));
    return (await stateOf(b)).unresolved.single;
  }

  test('keeping a version: the note holds it, the copy goes, the record '
      'and every version stay, and the other device follows', () async {
    final ConflictRecord r = await conflict();
    final String copy = r.copy!.path!;
    final Uint8List chosen = _b(read(b, copy));

    final SyncOutcome outcome = await resolve(
      b,
      r,
      keepVersion(r, 'Plan.md', chosen),
    );

    expect(outcome, isA<SyncDone>());
    expect(read(b, 'Plan.md'), utf8.decode(chosen));
    expect(exists(b, copy), isFalse);
    expect(exists(b, recordPathOf(r.conflictId)), isTrue, reason: 'kept');
    final ConflictState state = await stateOf(b);
    expect(state.unresolved, isEmpty);
    final ResolutionEvent e = state.events.single;
    expect(e.choice, ResolutionChoice.keepVersion);
    for (final FileRef gone in e.removed) {
      expect(exists(b, objectPathOf(gone.hash)), isTrue, reason: gone.path);
    }
    // Published by the next sync; the other device follows.
    await sync(b);
    await sync(a);
    expect(synced(a), synced(b));
    expect((await stateOf(a)).unresolved, isEmpty);
  });

  test('a merged result, and keeping both as separate notes', () async {
    final ConflictRecord r = await conflict();

    await resolve(b, r, mergedVersion(r, _b('A and B\n')));
    expect(read(b, 'Plan.md'), 'A and B\n');
    expect(exists(b, r.copy!.path!), isFalse);
  });

  test(
    'keeping both: the copy becomes an ordinary note the user named',
    () async {
      final ConflictRecord r = await conflict();
      final Uint8List copyBytes = _b(read(b, r.copy!.path!));

      await resolve(b, r, keepBoth(r, copyBytes, 'Plan, other version.md'));

      expect(read(b, 'Plan, other version.md'), utf8.decode(copyBytes));
      expect(exists(b, r.copy!.path!), isFalse);
      expect(
        (await stateOf(b)).copies,
        isNot(contains('Plan, other version.md')),
      );
    },
  );

  group('delete vs. edit', () {
    Future<ConflictRecord> deleteVsEdit() async {
      deleteFile(a.folder, 'Plan.md');
      writeText(b.folder, 'Plan.md', 'B edited\n');
      await sync(a);
      await sync(b);
      return (await stateOf(b)).unresolved.single;
    }

    test('keeping the edit leaves the note as it is', () async {
      final ConflictRecord r = await deleteVsEdit();

      await resolve(b, r, keepEdit(r));

      expect(read(b, 'Plan.md'), 'B edited\n');
      expect((await stateOf(b)).unresolved, isEmpty);
    });

    test('accepting the deletion keeps the edit as an object', () async {
      final ConflictRecord r = await deleteVsEdit();

      await resolve(b, r, acceptDelete(r));

      expect(exists(b, 'Plan.md'), isFalse);
      expect(
        await readConflictObject(b.storage, contentHash(_b('B edited\n'))),
        _b('B edited\n'),
      );
    });
  });

  test('two devices resolving differently: both events kept, and the '
      'divergence is a new conflict; nothing is lost', () async {
    final ConflictRecord r = await conflict();

    await resolve(a, r, keepVersion(r, 'Plan.md', _b('A\n')));
    await resolve(b, r, keepVersion(r, 'Plan.md', _b('B\n')));
    await sync(a);
    await sync(b);
    await sync(a);

    expect(synced(a), synced(b));
    final ConflictState state = await stateOf(b);
    expect(
      state.events.where((ResolutionEvent e) => e.conflictId == r.conflictId),
      hasLength(2),
    );
    expect(state.unresolved, hasLength(1), reason: 'the new conflict');
    expect(
      <String>{
        read(b, 'Plan.md'),
        read(b, state.unresolved.single.copy!.path!),
      },
      <String>{'A\n', 'B\n'},
    );
  });

  group('killed while resolving', () {
    for (final String point in <String>[
      'prepared',
      'applying:0',
      'applying:1',
      'applied',
      'committed',
      'advanced',
    ]) {
      test('at "$point": one event, the plan applied, nothing lost', () async {
        final ConflictRecord r = await conflict();
        final Uint8List chosen = _b(read(b, r.copy!.path!));
        final SyncBinding bound = await bindingOf(b);

        await expectLater(
          resolve(
            b,
            r,
            keepVersion(r, 'Plan.md', chosen),
            step: b.step(
              fail: (String at) {
                if (at == point) throw _Crash(at);
              },
            ),
          ),
          throwsA(isA<_Crash>()),
        );
        await b.step().recover(bound);
        final ConflictState mid = await stateOf(b);
        if (mid.unresolved.isNotEmpty) {
          // Rolled back before anything was durable: resolve again.
          await resolve(b, r, keepVersion(r, 'Plan.md', chosen));
        }

        final ConflictState state = await stateOf(b);
        expect(state.events, hasLength(1));
        expect(read(b, 'Plan.md'), utf8.decode(chosen));
        expect(exists(b, r.copy!.path!), isFalse);
        expect(await b.records.load(bound.bindingId), isA<NoRecord>());
        await sync(b);
        await sync(a);
        expect(synced(a), synced(b));
      });
    }
  });

  group('the lists', () {
    ResolutionEvent at(DateTime t) => ResolutionEvent(
      conflictId: 'c' * 64,
      choice: ResolutionChoice.keepVersion,
      kept: const <FileRef>[],
      removed: const <FileRef>[],
      resolvedAt: t,
    );

    test('recently resolved: 90 days by this clock, a future date '
        'flagged, everything still under all resolved', () {
      final DateTime now = DateTime.utc(2026, 11, 28);
      final ConflictState state = ConflictState(
        records: const <ConflictRecord>[],
        resolved: const <String>{},
        events: <ResolutionEvent>[
          at(now.subtract(const Duration(days: 10))),
          at(now.subtract(const Duration(days: 91))),
          at(now.add(const Duration(days: 3))),
        ],
      );

      final recent = state.recentlyResolvedAt(now);

      expect(recent, hasLength(2));
      expect(recent.first.uncertainDate, isTrue);
      expect(recent.last.uncertainDate, isFalse);
      expect(state.events, hasLength(3));
    });

    test('an event round-trips with its bytes, and names itself by them', () {
      final ResolutionEvent e = at(DateTime.utc(2026, 11, 28, 14, 3));
      final Uint8List bytes = e.encode();

      expect(ResolutionEvent.decode(bytes).encode(), bytes);
      expect(
        resolutionPathOf(e.conflictId, bytes),
        matches(
          RegExp(r'^\.plumo/conflicts/resolutions/c{64}-[0-9a-f]{16}\.json$'),
        ),
      );
    });

    test('a damaged object reads as missing, never as a version', () async {
      final ConflictRecord r = await conflict();
      final String hash = r.sides.first.hash!;
      writeBytes(b.folder, objectPathOf(hash), _b('tampered'));

      expect(await readConflictObject(b.storage, hash), isNull);
    });
  });
}
