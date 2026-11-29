import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_setup.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/application/vault_identity_store.dart';
import 'package:plumo/features/sync/application/vault_import.dart';
import 'package:plumo/features/sync/domain/remote_directory.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../support/fake_remote_directory.dart';
import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

/// Getting a vault whose folder is still on this device (owner,
/// 2026-11-30): a vault removed from Plumo keeps its files and its sync
/// data. Import looks at the folder first: when it is the remote vault, it
/// is reopened as it is, with nothing downloaded or overwritten; when it
/// cannot be verified, it can be opened as it is, or another name chosen.
void main() {
  late SyncFixture fixture;
  late SyncDevice a;
  late SyncServices services;
  late StableVaultId id;
  late RemoteLocation location;
  late FakeRemoteDirectory directory;
  final List<String> registered = <String>[];
  final List<String> created = <String>[];

  setUp(() async {
    registered.clear();
    created.clear();
    fixture = SyncFixture(tempFolder('reopen').path);
    a = fixture.device('a');
    services = SyncServices(
      bindings: a.bindings,
      records: a.records,
      backends: a.backends,
      vaults: a,
    );
    addTearDown(services.stopAll);
    await services.attach(a.vault.id, a.storage, a.hooks);
    writeText(a.folder, 'Plan.md', 'one\n');
    writeText(a.folder, 'photo.png', 'local only');
    await services.setUpWithUpload(a.vault, url: fixture.remote);
    id = ((await readVaultIdentity(
      a.storage,
    )) as IdentityFound).identity.vaultId;
    location = RemoteLocation(
      hosted: const HostedRemote(
        provider: 'test',
        accountId: 1,
        repositoryId: 42,
        displayName: 'octo/Journal',
      ),
      url: fixture.remote,
      name: 'Journal',
    );
    directory = FakeRemoteDirectory()
      ..listed.add(location)
      ..contents[location] = RemoteHoldsVault(id);
  });

  /// The vault is removed from Plumo: out of the list, files and sync data
  /// kept, as VaultService.removeVault does.
  Future<void> removeFromPlumo() async {
    await services.stopAll();
    services = SyncServices(
      bindings: a.bindings,
      records: a.records,
      backends: a.backends,
      vaults: a,
    );
    addTearDown(services.stopAll);
    a.unregister(a.vault.id);
  }

  /// An importer whose "Journal" folder is [folder].
  VaultImport importer(String folder) => VaultImport(
    setup: SyncSetup(sync: services, directory: directory),
    bindings: a.bindings,
    vaultNames: () async => <String>[],
    create: (String name) async {
      created.add(name);
      throw const VaultImportRejected('not created in this test');
    },
    open: (VaultId v) =>
        services.attach(v, a.storageOfVault(v), a.hooks).then((_) {}),
    folderIdentity: (String name) async =>
        name == 'Journal' && Directory(folder).existsSync()
        ? readVaultIdentity(LocalVaultStorage(folder))
        : null,
    register: (String name) async {
      registered.add(name);
      return Vault(
        id: a.register(folder),
        name: name,
        location: ExternalVaultLocation(folder),
      );
    },
  );

  test('a removed vault\'s folder is reopened and its sync relinked; '
      'nothing is downloaded or overwritten', () async {
    await removeFromPlumo();
    writeText(a.folder, 'Plan.md', 'edited while out of the list\n');
    final List<String> before = listing(a.folder);
    final VaultImport i = importer(a.folder);
    final FoundVault found = (await i.find()).vaults.single;
    expect(found.localVault, isNull, reason: 'a removed vault is not here');

    final ImportResult offered = await i.run(found, 'Journal');
    expect(
      offered,
      isA<ImportFolderHere>().having(
        (ImportFolderHere f) => f.isThisVault,
        'isThisVault',
        isTrue,
      ),
    );
    expect(created, isEmpty);

    final ImportResult r = await i.reopen(found, 'Journal');
    expect(r, isA<ImportReopened>());
    expect((r as ImportReopened).message, isNull);
    expect(registered, <String>['Journal']);
    expect(listing(a.folder), before);
    expect(
      File(p.join(a.folder, 'Plan.md')).readAsStringSync(),
      'edited while out of the list\n',
    );
    // The earlier binding now serves the reopened vault, and syncs.
    final SyncBinding b = (await a.bindings.load()).bindings.single;
    expect(b.vault, r.vault.id);
    expect(await services.of(r.vault.id)!.sync(), isA<SyncDone>());
  });

  test('a folder that cannot be verified is never synced into: open as it '
      'is, or another name', () async {
    await removeFromPlumo();
    final String other = p.join(fixture.root, 'Other');
    writeText(other, 'Mine.md', 'mine\n');
    final VaultImport i = importer(other);
    final FoundVault found = (await i.find()).vaults.single;
    final ImportResult r = await i.run(found, 'Journal');
    expect(
      r,
      isA<ImportFolderHere>()
          .having((ImportFolderHere f) => f.isThisVault, 'isThisVault', false)
          .having((ImportFolderHere f) => f.why, 'why', contains('no sync'))
          .having(
            (ImportFolderHere f) => f.suggestion,
            'suggestion',
            'Journal 2',
          ),
    );
    final ImportResult opened = await i.openExisting('Journal');
    expect(opened, isA<ImportReopened>());
    expect(listing(other), <String>['Mine.md']);
    expect(
      (await a.bindings.load()).bindings.where(
        (SyncBinding b) => b.vault == (opened as ImportReopened).vault.id,
      ),
      isEmpty,
      reason: 'opened as it is: not synced',
    );
    expect(created, isEmpty);
  });

  test('reopen refuses a folder that no longer holds the vault', () async {
    await removeFromPlumo();
    final VaultImport i = importer(a.folder);
    final FoundVault found = (await i.find()).vaults.single;
    File(p.join(a.folder, '.plumo', 'vault.json')).deleteSync();
    expect(await i.reopen(found, 'Journal'), isA<ImportRefused>());
    expect(registered, isEmpty);
  });
}
