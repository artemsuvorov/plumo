import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/application/sync_safety.dart';
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_setup.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/application/vault_identity_store.dart';
import 'package:plumo/features/sync/application/vault_import.dart';
import 'package:plumo/features/sync/domain/remote_directory.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../support/fake_remote_directory.dart';
import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

/// One remote, one vault per device (owner, 2026-11-29): two vaults on the
/// same device never bind to the same remote, known by its stable identity
/// (provider and repository ID), never by name or URL. Checked on import,
/// bind, relink, and before every sync; nothing is replaced or changed,
/// and the other vault is offered to open. Two devices on one remote stay
/// valid (the rest of the suite).
void main() {
  late SyncFixture fixture;
  late SyncDevice device;
  late SyncServices services;

  const HostedRemote hosted = HostedRemote(
    provider: 'test',
    accountId: 1,
    repositoryId: 42,
    displayName: 'octo/notes',
  );

  setUp(() async {
    fixture = SyncFixture(tempFolder('shared_remote').path);
    device = fixture.device('a');
    services = SyncServices(
      bindings: device.bindings,
      records: device.records,
      backends: device.backends,
      vaults: device,
    );
    addTearDown(services.stopAll);
    await services.attach(device.vault.id, device.storage, device.hooks);
    writeText(device.folder, 'Plan.md', 'one\n');
    expect(
      await services.setUpWithUpload(
        device.vault,
        url: fixture.remote,
        hosted: hosted,
      ),
      isA<SyncEnabled>(),
    );
  });

  /// A second vault on the same device, empty and opened.
  Future<({VaultId id, Vault vault, String folder})> second() async {
    final String folder = p.join(fixture.root, 'second');
    Directory(folder).createSync();
    final VaultId id = device.register(folder);
    await services.attach(id, device.storageOfVault(id), device.hooks);
    return (
      id: id,
      vault: Vault(
        id: id,
        name: 'Second',
        location: ExternalVaultLocation(folder),
      ),
      folder: folder,
    );
  }

  test('the key is the provider and the repository ID, not the name or '
      'the address', () {
    const HostedRemote renamed = HostedRemote(
      provider: 'test',
      accountId: 7,
      repositoryId: 42,
      displayName: 'someone/else',
    );
    expect(
      remoteKeyOf(renamed, 'https://elsewhere/x.git'),
      remoteKeyOf(hosted, fixture.remote),
    );
    expect(
      remoteKeyOf(hosted, fixture.remote),
      isNot(
        remoteKeyOf(
          const HostedRemote(
            provider: 'test',
            accountId: 1,
            repositoryId: 43,
            displayName: 'octo/notes',
          ),
          fixture.remote,
        ),
      ),
    );
  });

  test('binding a second vault to the same remote is refused, by its '
      'identity even under another address', () async {
    final s = await second();
    final SyncEnabler enabler = device.enabler;
    expect(
      await enabler.enableWithUpload(
        vault: s.vault,
        storage: device.storageOfVault(s.id),
        remoteUrl: 'https://elsewhere/renamed.git',
        hosted: hosted,
      ),
      isA<EnableRefused>().having(
        (EnableRefused r) => r.reason,
        'reason',
        EnableRefusal.remoteAlreadyBound,
      ),
    );
    final StableVaultId id =
        (await device.bindings.load()).bindings.single.vaultId;
    expect(
      await enabler.enableWithDownload(
        vault: s.vault,
        storage: device.storageOfVault(s.id),
        vaultId: id,
        remoteUrl: fixture.remote,
        hosted: hosted,
      ),
      isA<EnableRefused>(),
    );
    expect(
      await services.setUpWithReconnect(
        s.vault,
        vaultId: id,
        url: fixture.remote,
        hosted: hosted,
      ),
      isA<SyncNotStarted>(),
    );
    expect((await device.bindings.load()).bindings, hasLength(1));
    expect(listing(s.folder), isEmpty, reason: 'nothing written');
  });

  test('the setup plan offers the vault that already syncs with it', () async {
    final s = await second();
    final SyncSetup setup = SyncSetup(
      sync: services,
      directory: FakeRemoteDirectory(),
    );
    final SetupPlan plan = await setup.plan(
      s.id,
      RemoteLocation(hosted: hosted, url: 'https://moved/x.git', name: 'x'),
    );
    expect(
      plan,
      isA<SetupAlreadyHere>().having(
        (SetupAlreadyHere a) => a.vault,
        'vault',
        device.vault.id,
      ),
    );
    expect(await setup.run(s.vault, plan), isA<SetupFailed>());
  });

  test('importing a vault already here creates nothing and names it', () async {
    final RemoteLocation l = RemoteLocation(
      hosted: hosted,
      url: fixture.remote,
      name: 'notes',
    );
    final StableVaultId id = ((await readVaultIdentity(
      device.storage,
    )) as IdentityFound).identity.vaultId;
    final FakeRemoteDirectory directory = FakeRemoteDirectory()
      ..listed.add(l)
      ..contents[l] = RemoteHoldsVault(id);
    final List<String> created = <String>[];
    final VaultImport importer = VaultImport(
      folderIdentity: (_) async => null,
      register: (_) async => throw StateError('no folder here'),
      setup: SyncSetup(sync: services, directory: directory),
      bindings: device.bindings,
      vaultNames: () async => <String>[],
      create: (String name) async {
        created.add(name);
        throw StateError('not to be called');
      },
      open: (_) async {},
    );
    final FoundVault found = (await importer.find()).vaults.single;
    expect(found.localVault, device.vault.id);
    expect(
      await importer.run(found, 'Copy'),
      isA<ImportAlreadyHere>().having(
        (ImportAlreadyHere a) => a.vault,
        'vault',
        device.vault.id,
      ),
    );
    expect(created, isEmpty);
  });

  test('two bindings already sharing a remote: neither syncs, nothing '
      'changes, and relink is refused', () async {
    final s = await second();
    final SyncBinding first = (await device.bindings.load()).bindings.single;
    // As an earlier version could have left it: written directly.
    final SyncBinding copy = SyncBinding(
      bindingId: StableVaultId.generate().value,
      vault: s.id,
      vaultId: StableVaultId.generate(),
      remoteUrl: 'https://moved/notes.git',
      hosted: hosted,
    );
    await writeVaultIdentity(
      device.storageOfVault(s.id),
      VaultIdentity(copy.vaultId),
    );
    await device.bindings.save(copy);
    final SyncSafety safety = device.safety;
    expect(
      await safety.readiness(first),
      isA<BindingSharesRemote>().having(
        (BindingSharesRemote r) => r.vaults,
        'vaults',
        <VaultId>[s.id],
      ),
    );
    expect(await safety.readiness(copy), isA<BindingSharesRemote>());

    final String tip = fixture.remoteTip(first.target)!;
    writeText(device.folder, 'Plan.md', 'two\n');
    final SyncOutcome o = await device.step().run(first);
    expect(o, isA<SyncNotStarted>());
    expect((o as SyncNotStarted).detail, isA<BindingSharesRemote>());
    expect(fixture.remoteTip(first.target), tip, reason: 'nothing sent');
    expect(File(p.join(device.folder, 'Plan.md')).readAsStringSync(), 'two\n');
    expect((await device.bindings.load()).bindings, hasLength(2));

    expect(
      await safety.previewRelink(first, device.vault.id),
      isA<RelinkRefused>().having(
        (RelinkRefused r) => r.reason,
        'reason',
        RelinkRefusal.remoteBoundElsewhere,
      ),
    );
  });
}
