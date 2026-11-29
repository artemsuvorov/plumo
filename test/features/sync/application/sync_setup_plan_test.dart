import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_setup.dart';
import 'package:plumo/features/sync/application/vault_identity_store.dart';
import 'package:plumo/features/sync/domain/remote_access.dart';
import 'package:plumo/features/sync/domain/remote_directory.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';

import '../support/fake_remote_directory.dart';
import '../support/git_fixtures.dart';
import '../support/push_outcome_backends.dart';
import '../support/sync_fixture.dart';

/// What setting up sync with a remote location does (M7, slice 8;
/// provider-neutral since F5, owner, 2026-11-29), decided from the vault
/// and what the location holds before anything runs.
void main() {
  late SyncFixture fixture;
  late SyncDevice device;
  late SyncServices services;
  late FakeRemoteDirectory directory;
  late SyncSetup setup;
  late RemoteLocation location;

  setUp(() async {
    fixture = SyncFixture(tempFolder('setup_plan').path);
    device = fixture.device('a');
    services = SyncServices(
      bindings: device.bindings,
      records: device.records,
      backends: device.backends,
      vaults: device,
    );
    addTearDown(services.stopAll);
    await services.attach(device.vault.id, device.storage, device.hooks);
    location = RemoteLocation(
      hosted: const HostedRemote(
        provider: 'test',
        accountId: 1,
        repositoryId: 42,
        displayName: 'octo/notes',
      ),
      url: fixture.remote,
      name: 'notes',
    );
    directory = FakeRemoteDirectory();
    setup = SyncSetup(sync: services, directory: directory);
  });

  test('a location the provider cannot use is refused with its reason', () {
    directory.contents[location] = const RemoteUnusable('public');
    expect(
      setup.plan(device.vault.id, location),
      completion(
        isA<SetupRefused>().having((r) => r.reason, 'reason', 'public'),
      ),
    );
  });

  test('nothing there: upload', () async {
    writeText(device.folder, 'Plan.md', 'one\n');
    expect(await setup.plan(device.vault.id, location), isA<SetupUpload>());
  });

  test('this vault there: reconnect', () async {
    final StableVaultId id = StableVaultId.generate();
    await writeVaultIdentity(device.storage, VaultIdentity(id));
    directory.contents[location] = RemoteHoldsVault(id);
    final SetupReconnect plan =
        await setup.plan(device.vault.id, location) as SetupReconnect;
    expect(plan.vaultId, id);
  });

  test('another vault, into an empty vault: download', () async {
    final StableVaultId id = StableVaultId.generate();
    directory.contents[location] = RemoteHoldsVault(id);
    final SetupDownload plan =
        await setup.plan(device.vault.id, location) as SetupDownload;
    expect(plan.vaultId, id);
  });

  test('another vault, into a vault with its own identity: refused', () async {
    await writeVaultIdentity(
      device.storage,
      VaultIdentity(StableVaultId.generate()),
    );
    directory.contents[location] = RemoteHoldsVault(StableVaultId.generate());
    expect(await setup.plan(device.vault.id, location), isA<SetupRefused>());
  });

  // F1 (owner, 2026-11-29): never into a vault that holds any file.
  for (final String file in <String>['Plan.md', 'photo.png', '.hidden/x']) {
    test('another vault, into a vault holding $file: refused', () async {
      writeText(device.folder, file, 'one\n');
      directory.contents[location] = RemoteHoldsVault(StableVaultId.generate());
      expect(await setup.plan(device.vault.id, location), isA<SetupRefused>());
    });
  }

  test('a provider that cannot answer fails the plan, changing nothing', () {
    directory.failure = const RemoteDirectoryFailure('offline');
    expect(
      setup.plan(device.vault.id, location),
      throwsA(isA<RemoteDirectoryFailure>()),
    );
  });

  test('blocked access fails the run; a lost connection asks to connect '
      'again', () async {
    directory.access = const RemoteAccessBlocked(
      RemoteAccessProblem.reconnectRequired,
      'connect again',
    );
    final SetupResult r = await setup.run(device.vault, SetupUpload(location));
    expect((r as SetupFailed).reconnect, isTrue);
    expect((await device.bindings.load()).bindings, isEmpty);
  });

  test('an upload is done only once the remote confirms it', () async {
    writeText(device.folder, 'Plan.md', 'one\n');
    expect(
      await setup.run(device.vault, SetupUpload(location)),
      isA<SetupDone>(),
    );
  });

  test('a first upload the remote does not confirm is never reported as '
      'done', () async {
    await services.stopAll();
    final SyncServices refusing = SyncServices(
      bindings: device.bindings,
      records: device.records,
      backends: PushOutcomeBackends(
        device.backends,
        const PushRefused('protected'),
      ),
      vaults: device,
    );
    addTearDown(refusing.stopAll);
    await refusing.attach(device.vault.id, device.storage, device.hooks);
    writeText(device.folder, 'Plan.md', 'one\n');
    final SetupResult r = await SyncSetup(
      sync: refusing,
      directory: directory,
    ).run(device.vault, SetupUpload(location));
    expect(r, isA<SetupNotPublished>());
    expect((r as SetupNotPublished).message, contains('protected'));
    expect((await device.bindings.load()).bindings, hasLength(1));
  });
}
