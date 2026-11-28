import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/conflict_state.dart';
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/domain/conflict_data.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/sync_scope.dart';
import 'package:plumo/features/sync/application/vault_identity_store.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';

import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

typedef Edits = void Function(String a, String b);

/// Two-device convergence (M6 acceptance): for every doc 16 case, the
/// vault content and the conflict state end the same on both devices, and
/// the same whichever device syncs first.
void main() {
  // One identity for every run, so conflict IDs and copy names can be
  // compared across runs.
  final StableVaultId identity = StableVaultId.generate();

  final Map<String, Edits> cases = <String, Edits>{
    'non-overlapping edits merge': (String a, String b) {
      writeText(a, 'Plan.md', 'plan, A\nline two\nline three\n');
      writeText(b, 'Plan.md', 'plan\nline two\nline three, B\n');
    },
    'the same edit on both': (String a, String b) {
      writeText(a, 'Plan.md', 'same\n');
      writeText(b, 'Plan.md', 'same\n');
    },
    'both modified': (String a, String b) {
      writeText(a, 'Plan.md', 'A rewrote it\n');
      writeText(b, 'Plan.md', 'B rewrote it\n');
      writeText(b, 'Other.md', 'other, B\n'); // Unrelated: syncs anyway.
    },
    'delete vs. edit': (String a, String b) {
      deleteFile(a, 'Plan.md');
      writeText(b, 'Plan.md', 'B edited\n');
    },
    'add vs. add': (String a, String b) {
      writeText(a, 'New.md', 'A added\n');
      writeText(b, 'New.md', 'B added\n');
    },
    'a certain rename and an edit': (String a, String b) {
      File(p.join(a, 'Plan.md')).renameSync(p.join(a, 'Roadmap.md'));
      writeText(b, 'Plan.md', 'plan\nline two\nline three, B\n');
    },
    'an uncertain rename vs. an edit': (String a, String b) {
      File(p.join(a, 'Plan.md')).renameSync(p.join(a, 'Roadmap.md'));
      writeText(a, 'Roadmap.md', 'plan\nline two\nline three, A\n');
      writeText(b, 'Plan.md', 'B rewrote the plan\n');
    },
    'rename vs. rename': (String a, String b) {
      File(p.join(a, 'Plan.md')).renameSync(p.join(a, 'Z.md'));
      File(p.join(b, 'Plan.md')).renameSync(p.join(b, 'Alpha.md'));
    },
    'one-sided changes on both': (String a, String b) {
      writeText(a, 'From A.md', 'a\n');
      deleteFile(b, 'Other.md');
      writeText(b, 'From B.md', 'b\n');
    },
  };

  Map<String, List<int>> synced(String folder) => <String, List<int>>{
    for (final String path in listing(folder))
      if (isSyncedPath(path) &&
          File(p.join(folder, path)).statSync().type ==
              FileSystemEntityType.file)
        path: File(p.join(folder, path)).readAsBytesSync(),
  };

  Future<SyncBinding> bindingOf(SyncDevice d) async =>
      (await d.bindings.load()).bindings.single;

  Future<SyncOutcome> sync(SyncDevice d) async =>
      d.step().run(await bindingOf(d));

  /// Runs [edits] on two fresh devices, syncs with [first] first, and
  /// returns the files both end with and the unresolved conflicts.
  Future<({Map<String, List<int>> files, Set<String> unresolved})> run(
    Edits edits, {
    required bool aFirst,
  }) async {
    final SyncFixture fixture = SyncFixture(tempFolder('converge').path);
    final SyncDevice a = fixture.device('a');
    writeText(a.folder, 'Plan.md', 'plan\nline two\nline three\n');
    writeText(a.folder, 'Other.md', 'other\n');
    writeText(a.folder, 'Keep.md', 'keep\n');
    await writeVaultIdentity(
      SerializedVaultStorage(LocalVaultStorage(a.folder)),
      VaultIdentity(identity),
    );
    final SyncEnabled up = await a.enabler.enableWithUpload(
      vault: a.vault,
      storage: a.storage,
      remoteUrl: fixture.remote,
    ) as SyncEnabled;
    final SyncDevice b = fixture.device('b');
    await b.enabler.enableWithDownload(
      vault: b.vault,
      storage: b.storage,
      vaultId: up.binding.vaultId,
      remoteUrl: fixture.remote,
    );

    edits(a.folder, b.folder);
    final SyncDevice one = aFirst ? a : b;
    final SyncDevice two = aFirst ? b : a;
    for (final SyncDevice d in <SyncDevice>[one, two, one, two]) {
      expect(await sync(d), isA<SyncDone>(), reason: d.name);
    }

    expect(synced(a.folder), synced(b.folder), reason: 'both devices');
    Future<Set<String>> unresolved(SyncDevice d) async => <String>{
      for (final ConflictRecord r in (await readConflictState(
        d.storage,
      )).unresolved)
        r.conflictId,
    };
    final Set<String> onA = await unresolved(a);
    expect(await unresolved(b), onA, reason: 'one logical conflict');
    return (files: synced(a.folder), unresolved: onA);
  }

  for (final MapEntry<String, Edits> c in cases.entries) {
    test('${c.key}: the same on both devices, whichever syncs first', () async {
      final r1 = await run(c.value, aFirst: true);
      final r2 = await run(c.value, aFirst: false);

      expect(r2.files.keys.toSet(), r1.files.keys.toSet());
      for (final String path in r1.files.keys) {
        expect(r2.files[path], r1.files[path], reason: path);
      }
      expect(r2.unresolved, r1.unresolved);
    });
  }
}
