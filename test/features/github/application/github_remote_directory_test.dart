import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/github/application/device_authorization.dart';
import 'package:plumo/features/github/application/github_accounts.dart';
import 'package:plumo/features/github/application/github_remote_access.dart';
import 'package:plumo/features/github/application/github_remote_directory.dart';
import 'package:plumo/features/github/data/account_lock.dart';
import 'package:plumo/features/github/data/github_http.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';
import 'package:plumo/features/sync/data/json_sync_accounts.dart';
import 'package:plumo/features/sync/domain/hosted_transport.dart';
import 'package:plumo/features/sync/domain/remote_access.dart';
import 'package:plumo/features/sync/domain/remote_directory.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';

import '../../sync/support/git_fixtures.dart';
import '../support/fake_github.dart';

/// GitHub as sync's discovery port (F5, owner, 2026-11-29): the private
/// repositories Plumo reaches, what each holds, and access for the first
/// transfer, all read without changing anything.
void main() {
  late FakeGitHub gh;
  late GitHubHttp http;
  late GitHubAccounts accounts;
  late GitHubRemoteDirectory directory;
  HostedTransport gate = const HostedTransportAllowed();
  final DateTime now = DateTime.now().toUtc();

  setUp(() async {
    gh = await FakeGitHub.start();
    http = GitHubHttp(timeout: const Duration(seconds: 2));
    final Directory dir = tempFolder('gh_directory');
    accounts = GitHubAccounts(
      app: const GitHubAppConfig(clientId: 'Iv1.test', slug: 'plumo-test'),
      store: JsonSyncAccounts(dir),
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
    gate = const HostedTransportAllowed();
    directory = GitHubRemoteDirectory(
      accounts: accounts,
      access: GitHubRemoteAccess(accounts: accounts, hosted: gate),
    );
  });

  tearDown(() async {
    accounts.dispose();
    http.close();
    await gh.close();
  });

  void repository({bool private = true, String name = 'notes'}) => gh.on(
    'GET',
    '/api/repositories/42',
    (_) => FakeReply(
      200,
      json: gh.repositoryJson(
        id: 42,
        owner: 'octocat',
        ownerId: 583231,
        name: name,
        private: private,
      ),
    ),
  );

  void branches(List<String> names) => gh.on(
    'GET',
    '/api/repositories/42/branches',
    (_) => FakeReply(
      200,
      json: <Object?>[
        for (final String n in names) <String, Object?>{'name': n},
      ],
    ),
  );

  void identity(StableVaultId id) => gh.on(
    'GET',
    '/api/repositories/42/contents/.plumo/vault.json',
    (_) => FakeReply(200, text: utf8.decode(VaultIdentity(id).encode())),
  );

  Future<RemoteLocation> location() => directory.locationOf(
    GitHubRepository(
      id: 42,
      ownerId: 583231,
      ownerLogin: 'octocat',
      name: 'notes',
      private: true,
      cloneUrl: 'http://127.0.0.1:${gh.port}/octocat/notes.git',
    ),
  );

  test(
    'a location keeps the immutable repository ID and its account',
    () async {
      final RemoteLocation l = await location();
      expect(l.hosted.provider, githubProvider);
      expect(l.hosted.accountId, 583231);
      expect(l.hosted.repositoryId, 42);
      expect(l.displayName, 'octocat/notes');
      expect(l.name, 'notes');
    },
  );

  test('lists only private repositories, once each, sorted', () async {
    gh.on(
      'GET',
      '/api/user/installations',
      (_) => const FakeReply(
        200,
        json: <String, Object?>{
          'installations': <Object?>[
            <String, Object?>{
              'id': 7,
              'account': <String, Object?>{'id': 583231, 'login': 'octocat'},
            },
            <String, Object?>{
              'id': 8,
              'account': <String, Object?>{
                'id': 9,
                'login': 'org',
                'type': 'Organization',
              },
            },
          ],
        },
      ),
    );
    gh.on(
      'GET',
      '/api/user/installations/7/repositories',
      (_) => FakeReply(
        200,
        json: <String, Object?>{
          'repositories': <Object?>[
            gh.repositoryJson(id: 1, owner: 'octocat', name: 'Zed'),
            gh.repositoryJson(
              id: 2,
              owner: 'octocat',
              name: 'open',
              private: false,
            ),
          ],
        },
      ),
    );
    gh.on(
      'GET',
      '/api/user/installations/8/repositories',
      (_) => FakeReply(
        200,
        json: <String, Object?>{
          'repositories': <Object?>[
            gh.repositoryJson(id: 3, owner: 'org', name: 'journal'),
            gh.repositoryJson(id: 1, owner: 'octocat', name: 'Zed'),
          ],
        },
      ),
    );
    expect(
      (await directory.locations()).map((RemoteLocation l) => l.displayName),
      <String>['octocat/Zed', 'org/journal'],
    );
  });

  test('a public repository is unusable', () async {
    repository(private: false);
    expect(await directory.contentsOf(await location()), isA<RemoteUnusable>());
    expect(gh.to('GET', '/api/repositories/42/branches'), isEmpty);
  });

  test('no vault branch: holds nothing', () async {
    repository();
    branches(<String>['main']);
    expect(
      await directory.contentsOf(await location()),
      isA<RemoteHoldsNothing>(),
    );
  });

  test('one vault whose identity matches its branch', () async {
    final StableVaultId id = StableVaultId.generate();
    repository();
    branches(<String>['vaults/${id.value}']);
    identity(id);
    final RemoteContents c = await directory.contentsOf(await location());
    expect((c as RemoteHoldsVault).vaultId, id);
  });

  test('two vaults, or an identity that does not match: unusable', () async {
    final StableVaultId id = StableVaultId.generate();
    repository();
    branches(<String>['vaults/${id.value}', 'vaults/other']);
    expect(await directory.contentsOf(await location()), isA<RemoteUnusable>());
    branches(<String>['vaults/${id.value}']);
    identity(StableVaultId.generate());
    expect(await directory.contentsOf(await location()), isA<RemoteUnusable>());
  });

  test('a GitHub failure is a directory failure, for the user', () async {
    gh.on('GET', '/api/repositories/42', (_) => const FakeReply(404));
    expect(
      directory.contentsOf(await location()),
      throwsA(isA<RemoteDirectoryFailure>()),
    );
  });

  test('without a connected account, nothing is listed', () async {
    await accounts.disconnect(583231);
    expect(
      directory.locations(),
      throwsA(
        isA<RemoteDirectoryFailure>().having(
          (RemoteDirectoryFailure f) => f.reconnect,
          'reconnect',
          isTrue,
        ),
      ),
    );
  });

  test('access for the first transfer goes through the hosted gate', () async {
    final GitHubRemoteDirectory refused = GitHubRemoteDirectory(
      accounts: accounts,
      access: GitHubRemoteAccess(
        accounts: accounts,
        hosted: const HostedTransportRefused('old DLL'),
      ),
    );
    final RemoteLocation l = RemoteLocation(
      hosted: (await location()).hosted,
      url: 'https://${gh.endpoints.gitHost}/octocat/notes.git',
      name: 'notes',
    );
    expect(
      await refused.prepareFor(l),
      isA<RemoteAccessBlocked>().having(
        (RemoteAccessBlocked b) => b.problem,
        'problem',
        RemoteAccessProblem.hostedTransportOff,
      ),
    );
  });
}
