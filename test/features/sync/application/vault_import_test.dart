import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_setup.dart';
import 'package:plumo/features/sync/application/vault_identity_store.dart';
import 'package:plumo/features/sync/application/vault_import.dart';
import 'package:plumo/features/sync/domain/remote_directory.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../support/fake_remote_directory.dart';
import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

/// Importing a vault that exists remotely (F4, owner, 2026-11-29): found
/// in the provider's locations, created as a new vault under a name the
/// user confirms, and downloaded into it.
void main() {
  late SyncFixture fixture;
  late FakeRemoteDirectory directory;
  late RemoteLocation location;
  late StableVaultId uploaded;
  late SyncDevice a;

  RemoteLocation locationAt(String url, int id, String name) => RemoteLocation(
    hosted: HostedRemote(
      provider: 'test',
      accountId: 1,
      repositoryId: id,
      displayName: 'octo/$name',
    ),
    url: url,
    name: name,
  );

  SyncServices servicesOf(SyncDevice d) {
    final SyncServices s = SyncServices(
      bindings: d.bindings,
      records: d.records,
      backends: d.backends,
      vaults: d,
    );
    addTearDown(s.stopAll);
    return s;
  }

  setUp(() async {
    fixture = SyncFixture(tempFolder('import').path);
    // Device A's vault is on the remote already.
    a = fixture.device('a');
    final SyncServices sa = servicesOf(a);
    await sa.attach(a.vault.id, a.storage, a.hooks);
    writeText(a.folder, 'Plan.md', 'one\n');
    writeText(a.folder, 'Ideas/Idea.md', 'idea\n');
    await sa.setUpWithUpload(a.vault, url: fixture.remote);
    uploaded = ((await readVaultIdentity(
      a.storage,
    )) as IdentityFound).identity.vaultId;
    location = locationAt(fixture.remote, 42, 'Journal');
    directory = FakeRemoteDirectory()
      ..listed.add(location)
      ..contents[location] = RemoteHoldsVault(uploaded);
  });

  /// Device B, empty, importing; [created] records what was created.
  ({VaultImport import, SyncDevice device, List<String> created}) importer({
    List<String> names = const <String>[],
    Object? refuse,
  }) {
    final SyncDevice b = fixture.device('b');
    final SyncServices sb = servicesOf(b);
    final List<String> created = <String>[];
    return (
      import: VaultImport(
        folderIdentity: (_) async => null,
        register: (_) async => throw StateError('no folder here'),
        setup: SyncSetup(sync: sb, directory: directory),
        bindings: b.bindings,
        vaultNames: () async => names,
        create: (String name) async {
          if (refuse != null) {
            throw const VaultImportRejected('folder exists');
          }
          created.add(name);
          return Vault(id: b.vault.id, name: name, location: b.vault.location);
        },
        open: (VaultId id) async {
          await sb.attach(id, b.storage, b.hooks);
        },
      ),
      device: b,
      created: created,
    );
  }

  test('finds the vaults the locations hold, and reports what it could '
      'not read', () async {
    final RemoteLocation empty = locationAt('unused', 43, 'empty');
    final RemoteLocation broken = locationAt('unused', 44, 'broken');
    directory.listed.addAll(<RemoteLocation>[empty, broken]);
    directory.contents[broken] = const RemoteUnusable('two vaults');
    final FoundVaults found = await importer().import.find();
    expect(found.vaults.single.location, location);
    expect(found.vaults.single.vaultId, uploaded);
    expect(found.vaults.single.syncedHere, isFalse);
    expect(found.vaults.single.suggestedName, 'Journal');
    expect(found.unreadable, isEmpty, reason: 'unusable is not unreadable');
  });

  test('a vault already synced on this device is marked', () async {
    final VaultImport onA = VaultImport(
      folderIdentity: (_) async => null,
      register: (_) async => throw StateError('no folder here'),
      setup: SyncSetup(sync: servicesOf(a), directory: directory),
      bindings: a.bindings,
      vaultNames: () async => <String>[],
      create: (_) => throw StateError('not called'),
      open: (_) async {},
    );
    expect((await onA.find()).vaults.single.syncedHere, isTrue);
  });

  test('imports into a new vault and downloads everything', () async {
    final i = importer();
    final FoundVault found = (await i.import.find()).vaults.single;
    final ImportResult r = await i.import.run(found, 'Journal');
    expect(r, isA<ImportDone>());
    expect(i.created, <String>['Journal']);
    expect(
      File(p.join(i.device.folder, 'Ideas', 'Idea.md')).readAsStringSync(),
      'idea\n',
    );
    expect((await i.device.bindings.load()).bindings.single.vaultId, uploaded);
  });

  test('a name already used here is never reused: nothing is created, and '
      'a free name is offered', () async {
    final i = importer(names: <String>['journal', 'Journal 2']);
    final FoundVault found = (await i.import.find()).vaults.single;
    final ImportResult r = await i.import.run(found, 'Journal');
    expect(
      r,
      isA<ImportNameTaken>().having(
        (ImportNameTaken t) => t.suggestion,
        'suggestion',
        'Journal 3',
      ),
    );
    expect(i.created, isEmpty);
  });

  test('a vault that cannot be created changes nothing', () async {
    final i = importer(refuse: true);
    final FoundVault found = (await i.import.find()).vaults.single;
    expect(await i.import.run(found, 'Journal'), isA<ImportRefused>());
    expect((await i.device.bindings.load()).bindings, isEmpty);
  });

  test(
    'a location that changed meanwhile downloads nothing and says so',
    () async {
      final i = importer();
      final FoundVault found = (await i.import.find()).vaults.single;
      directory.contents[location] = const RemoteHoldsNothing();
      final ImportResult r = await i.import.run(found, 'Journal');
      expect(r, isA<ImportIncomplete>());
      expect(listing(i.device.folder), isEmpty);
    },
  );

  test('free names ignore case and count up', () {
    expect(freeVaultName('Notes', <String>[]), 'Notes');
    expect(freeVaultName('Notes', <String>['NOTES']), 'Notes 2');
    expect(freeVaultName(' ', <String>[]), 'Vault');
  });
}
