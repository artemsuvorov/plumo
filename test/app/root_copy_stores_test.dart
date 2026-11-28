import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/app/app_stores.dart';
import 'package:plumo/core/write_gate.dart';
import 'package:plumo/features/data_root/application/root_copy.dart';
import 'package:plumo/features/data_root/data/data_root_files.dart';
import 'package:plumo/features/data_root/data/data_root_locks.dart';
import 'package:plumo/features/data_root/data/root_manifest_reader.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/data_root/domain/data_root_records.dart';
import 'package:plumo/features/settings/domain/app_settings.dart';
import 'package:plumo/features/sync/data/git/git_vault_repository.dart';
import 'package:plumo/features/sync/data/json_sync_bindings.dart';
import 'package:plumo/features/sync/domain/commit_messages.dart';
import 'package:plumo/features/sync/domain/history.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/workspace/domain/workspace_snapshot.dart';

const VaultId _vault = VaultId('0123456789abcdef0123456789abcdef');
final RootId _sourceId = RootId('11111111111111111111111111111111');
final RootId _destinationId = RootId('22222222222222222222222222222222');

/// The seven real stores, with an index open and written and a vault's
/// sync history in the sync area, copied as a move
/// copies them: prepare must leave each a consistent snapshot, and every
/// area must accept the copy.
void main() {
  late Directory base;

  setUp(() => base = Directory.systemTemp.createTempSync('plumo_move_'));
  tearDown(() => base.deleteSync(recursive: true));

  test('a root in use copies and validates with every real area', () async {
    final String source = p.join(base.path, 'source');
    final String destination = p.join(base.path, 'destination');
    final Directory vault = Directory(p.join(base.path, 'vault'))..createSync();
    Directory(source).createSync();
    Directory(destination).createSync();
    for (int i = 0; i < 20; i++) {
      File(p.join(vault.path, 'note $i.md'))
          .writeAsStringSync('# Note $i\n\n[[note ${i + 1}]] #tag$i\n');
    }
    await writeRecord(
      File(p.join(source, DataRootFileNames.marker)),
      DataRootMarker(rootId: _sourceId, createdAt: DateTime.utc(2026)).toJson(),
    );

    final AppStores stores = AppStores.over(source, AreaLayout.dataRoot);
    await stores.registry.save(<Vault>[
      Vault(
        id: _vault,
        name: 'Garden',
        location: ExternalVaultLocation(vault.path),
      ),
    ]);
    await stores.settings.save(AppSettings.defaults);
    await stores.layouts.save(_vault, WorkspaceSnapshot.empty);
    await stores.indexes.open(
      _vault,
      vault.path,
      SerializedVaultStorage(LocalVaultStorage(vault.path)),
    );
    await stores.indexes.idleAll();
    // A binding and its Git directory with one revision (M6, slice 3).
    const SyncBinding binding = SyncBinding(
      bindingId: '6f1d2c3b-4a59-4e8d-9c7b-1a2b3c4d5e6f',
      vault: _vault,
      vaultId: StableVaultId('0f8e2c1a-6b9d-4e3f-a1c2-7d5e9b3a4c10'),
    );
    final GitVaultRepository repo = GitVaultRepository.create(
      gitDir: stores.syncBindings.gitDirOf(binding.bindingId),
      vaultRoot: vault.path,
      target: binding.target,
    );
    final Revision first;
    try {
      repo.stage(<String>['note 0.md', 'note 1.md']);
      first = repo.commitIndex(
        parents: <Revision>[],
        anchor: 'step',
        message: CommitMessages.enableSync,
      );
      expect(repo.advance(binding.target, expected: null, next: first), isTrue);
      repo.deleteRef(GitRefs.anchor('step'));
    } finally {
      repo.close();
    }
    await stores.syncBindings.save(binding.copyWith(firstRevision: first.id));
    final File log = File(
      p.join(stores.indexes.folderOf(_vault).path, 'index.sqlite-wal'),
    );
    expect(
      log.existsSync() && log.lengthSync() > 0,
      isTrue,
      reason: 'the open index has a write-ahead log to checkpoint',
    );

    final InstanceLock instance = (await acquireInstanceLock(
      p.join(base.path, 'Plumo', 'instance.lock'),
    ) as LockAcquired<InstanceLock>).lock;
    addTearDown(instance.release);
    final MigrationLocks locks = (await acquireMigrationLocks(
      instance,
      source: source,
      destination: destination,
      destinationKind: RootKind.created,
    ) as LockAcquired<MigrationLocks>).lock;
    final RootMove move = RootMove(
      id: MoveId('33333333333333333333333333333333'),
      state: MoveState.copying,
      source: RootLocation(path: source, rootId: _sourceId),
      destination: RootLocation(path: destination, rootId: _destinationId),
      startedAt: DateTime.utc(2026, 11, 28),
    );

    final CopyOutcome outcome = await RootCopy(manager: stores.manager)
        .copy(move, locks);
    expect(outcome, isA<CopyVerified>());
    final CopyVerified verified = outcome as CopyVerified;
    expect(verified.validation.results.values, everyElement(isA<AreaValid>()));
    expect(verified.discarded, isEmpty);
    expect(
      verified.manifest.files.keys,
      containsAll(<String>[
        'vaults/registry.json',
        'settings/settings.json',
        'workspace/${_vault.value}.json',
        'indexes/${_vault.value}/index.sqlite',
        'sync/${binding.bindingId}.binding.json',
        'sync/${binding.bindingId}.git/HEAD',
      ]),
    );

    // The source's stores stay closed: nothing writes it after the copy.
    await expectLater(
      stores.settings.save(AppSettings.defaults),
      throwsA(isA<StoreClosedForMove>()),
    );
    expect(
      verified.manifest.differencesFrom(await readRootManifest(source)),
      isEmpty,
    );

    // The copy reads back through stores of its own.
    final AppStores copied = AppStores.over(destination, AreaLayout.dataRoot);
    expect((await copied.registry.load()).single.id, _vault);
    expect((await copied.settings.load()).settings, AppSettings.defaults);
    final JsonSyncBindings copiedSync = copied.syncBindings;
    expect((await copiedSync.load()).bindings.single.firstRevision, first.id);
    final GitVaultRepository reopened = GitVaultRepository.open(
      gitDir: copiedSync.gitDirOf(binding.bindingId),
      vaultRoot: vault.path,
      target: binding.target,
    );
    addTearDown(reopened.close);
    expect(reopened.revisionOf(binding.target), first);
  });
}
