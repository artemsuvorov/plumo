import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/github/application/device_authorization.dart';
import 'package:plumo/features/github/application/github_accounts.dart';
import 'package:plumo/features/github/application/github_vault_setup.dart';
import 'package:plumo/features/github/data/account_lock.dart';
import 'package:plumo/features/github/data/github_http.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';
import 'package:plumo/features/sync/application/vault_identity_store.dart';
import 'package:plumo/features/sync/data/json_sync_accounts.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';

import '../../sync/support/git_fixtures.dart';
import '../../sync/support/sync_fixture.dart';
import '../../sync/support/push_outcome_backends.dart';
import '../support/fake_github.dart';

/// What setting up sync with a repository would do (M7, slice 8), decided
/// from the vault and the repository before anything runs.
void main() {
  late FakeGitHub gh;
  late GitHubHttp http;
  late GitHubAccounts accounts;
  late SyncFixture fixture;
  late SyncDevice device;
  late SyncServices services;
  late GitHubVaultSetup setup;
  final DateTime now = DateTime.now().toUtc();

  setUp(() async {
    gh = await FakeGitHub.start();
    http = GitHubHttp(timeout: const Duration(seconds: 2));
    final Directory dir = tempFolder('setup_plan');
    fixture = SyncFixture(dir.path);
    device = fixture.device('a');
    accounts = GitHubAccounts(
      app: const GitHubAppConfig(clientId: 'Iv1.test', slug: 'plumo-test'),
      store: JsonSyncAccounts(device.bindings.folder),
      credentials: GitHubCredentials(MemorySecureStore()),
      http: http,
      lock: FileAccountLock(folder: Directory('${dir.path}/locks')),
      endpoints: gh.endpoints,
    );
    await accounts.confirm(
      DeviceAuthorized(
        GitHubTokenPair(
          accessToken: 'ghu_a',
          accessExpiresAt: now.add(const Duration(hours: 8)),
          refreshToken: 'ghr_a',
          refreshExpiresAt: now.add(const Duration(days: 180)),
        ),
        const GitHubUser(id: 583231, login: 'octocat'),
      ),
    );
    services = SyncServices(
      bindings: device.bindings,
      records: device.records,
      backends: device.backends,
      vaults: device,
    );
    await services.attach(device.vault.id, device.storage, device.hooks);
    setup = GitHubVaultSetup(accounts: accounts, sync: services);
  });

  tearDown(() async {
    await services.stopAll();
    accounts.dispose();
    http.close();
    await gh.close();
  });

  GitHubRepository repo({bool private = true}) => GitHubRepository(
    id: 42,
    ownerId: 583231,
    ownerLogin: 'octocat',
    name: 'notes',
    private: private,
    cloneUrl: 'http://127.0.0.1:${gh.port}/octocat/notes.git',
  );

  void branches(List<String> names) {
    gh.on('GET', '/api/repositories/42/branches', (_) {
      return FakeReply(
        200,
        json: <Object?>[
          for (final String n in names) <String, Object?>{'name': n},
        ],
      );
    });
  }

  test('a public repository is refused before any call', () async {
    expect(
      await setup.plan(device.vault.id, repo(private: false)),
      isA<SetupRefused>(),
    );
    expect(gh.requests, isEmpty);
  });

  test('no vault in the repository: upload', () async {
    writeText(device.folder, 'Plan.md', 'one\n');
    branches(<String>['main']);
    expect(await setup.plan(device.vault.id, repo()), isA<SetupUpload>());
  });

  test('this vault\'s ID in the repository: reconnect', () async {
    final StableVaultId id = StableVaultId.generate();
    await writeVaultIdentity(device.storage, VaultIdentity(id));
    branches(<String>['vaults/${id.value}']);
    final SetupReconnect plan =
        await setup.plan(device.vault.id, repo()) as SetupReconnect;
    expect(plan.vaultId, id);
  });

  test('another vault into an empty vault: download, after its identity '
      'was read and matched', () async {
    final StableVaultId id = StableVaultId.generate();
    branches(<String>['vaults/${id.value}']);
    gh.on('GET', '/api/repositories/42/contents/.plumo/vault.json', (
      FakeRequest r,
    ) {
      expect(r.query['ref'], 'vaults/${id.value}');
      return FakeReply(200, text: utf8.decode(VaultIdentity(id).encode()));
    });
    final SetupDownload plan =
        await setup.plan(device.vault.id, repo()) as SetupDownload;
    expect(plan.vaultId, id);
  });

  test('another vault into a vault with its own identity is refused, and '
      'so is a repository with two vaults', () async {
    final StableVaultId mine = StableVaultId.generate();
    final StableVaultId theirs = StableVaultId.generate();
    await writeVaultIdentity(device.storage, VaultIdentity(mine));
    branches(<String>['vaults/${theirs.value}']);
    gh.on('GET', '/api/repositories/42/contents/.plumo/vault.json', (_) {
      return FakeReply(200, text: utf8.decode(VaultIdentity(theirs).encode()));
    });
    expect(await setup.plan(device.vault.id, repo()), isA<SetupRefused>());

    branches(<String>['vaults/${mine.value}', 'vaults/${theirs.value}']);
    expect(await setup.plan(device.vault.id, repo()), isA<SetupRefused>());
  });

  // F1 (M7 manual test, 2026-11-29): a vault with no sync identity that
  // holds any file is never offered a download, synced file or not.
  for (final String file in <String>['Plan.md', 'photo.png', '.hidden/x']) {
    test('another vault into a vault holding $file is refused', () async {
      writeText(device.folder, file, 'one\n');
      final StableVaultId id = StableVaultId.generate();
      branches(<String>['vaults/${id.value}']);
      gh.on('GET', '/api/repositories/42/contents/.plumo/vault.json', (_) {
        return FakeReply(200, text: utf8.decode(VaultIdentity(id).encode()));
      });
      expect(await setup.plan(device.vault.id, repo()), isA<SetupRefused>());
    });
  }

  test('a branch whose identity file does not match is refused', () async {
    final StableVaultId id = StableVaultId.generate();
    branches(<String>['vaults/${id.value}']);
    gh.on('GET', '/api/repositories/42/contents/.plumo/vault.json', (_) {
      return FakeReply(
        200,
        text: utf8.decode(VaultIdentity(StableVaultId.generate()).encode()),
      );
    });
    expect(await setup.plan(device.vault.id, repo()), isA<SetupRefused>());
  });

  test('a first upload GitHub does not confirm is never reported as '
      'done', () async {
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
    await services.stopAll();
    await refusing.attach(device.vault.id, device.storage, device.hooks);
    writeText(device.folder, 'Plan.md', 'one\n');
    final GitHubVaultSetup s = GitHubVaultSetup(
      accounts: accounts,
      sync: refusing,
    );
    final GitHubRepository local = GitHubRepository(
      id: 42,
      ownerId: 583231,
      ownerLogin: 'octocat',
      name: 'notes',
      private: true,
      cloneUrl: fixture.remote,
    );
    final SetupResult r = await s.run(device.vault, SetupUpload(local));
    expect(r, isA<SetupNotPublished>());
    expect((r as SetupNotPublished).message, contains('protected'));
  });

  test('running needs a connected account', () async {
    await accounts.disconnect(583231);
    final SetupResult r = await setup.run(device.vault, SetupUpload(repo()));
    expect((r as SetupFailed).reconnect, isTrue);
  });
}
