import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/github/application/device_authorization.dart';
import 'package:plumo/features/github/application/github_accounts.dart';
import 'package:plumo/features/github/application/github_remote_access.dart';
import 'package:plumo/features/github/data/account_lock.dart';
import 'package:plumo/features/github/data/github_credential_provider.dart';
import 'package:plumo/features/github/data/github_http.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';
import 'package:plumo/features/sync/data/json_sync_accounts.dart';
import 'package:plumo/features/sync/domain/hosted_transport.dart';
import 'package:plumo/features/sync/domain/remote_access.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';
import 'package:plumo/features/sync/domain/sync_account.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../support/fake_github.dart';

/// Accounts, Disconnect, and GitHub remotes for sync (M7, slices 6 and 8;
/// ADR-017, sections 6, 7, and 8).
void main() {
  late FakeGitHub gh;
  late GitHubHttp http;
  late Directory dir;
  late MemorySecureStore secure;
  late JsonSyncAccounts store;
  late GitHubAccounts accounts;
  final DateTime now = DateTime.now().toUtc();
  const GitHubUser octo = GitHubUser(id: 583231, login: 'octocat');

  GitHubTokenPair pair(String tag) => GitHubTokenPair(
    accessToken: 'ghu_$tag',
    accessExpiresAt: now.add(const Duration(hours: 8)),
    refreshToken: 'ghr_$tag',
    refreshExpiresAt: now.add(const Duration(days: 180)),
  );

  setUp(() async {
    gh = await FakeGitHub.start();
    http = GitHubHttp(timeout: const Duration(seconds: 2));
    dir = Directory.systemTemp.createTempSync('plumo_accounts_');
    secure = MemorySecureStore();
    store = JsonSyncAccounts(dir);
    accounts = GitHubAccounts(
      app: const GitHubAppConfig(clientId: 'Iv1.test', slug: 'plumo-test'),
      store: store,
      credentials: GitHubCredentials(secure),
      http: http,
      lock: FileAccountLock(folder: Directory('${dir.path}/locks')),
      endpoints: gh.endpoints,
    );
  });

  tearDown(() async {
    accounts.dispose();
    http.close();
    await gh.close();
    dir.deleteSync(recursive: true);
  });

  test(
    'no configuration, no account, then connected after confirmation',
    () async {
      final GitHubAccounts unconfigured = GitHubAccounts(
        app: null,
        store: store,
        credentials: GitHubCredentials(secure),
        http: http,
      );
      expect(await unconfigured.state(), isA<GitHubNotConfigured>());
      expect(unconfigured.startConnect, throwsStateError);

      expect(await accounts.state(), isA<GitHubNoAccount>());
      await accounts.confirm(DeviceAuthorized(pair('a'), octo));
      expect(((await accounts.state()) as GitHubConnected).user, octo);
      // The reference names no secret; the pair is in secure storage only.
      final String file = File('${dir.path}/${JsonSyncAccounts.fileName}')
          .readAsStringSync();
      expect(file, contains('583231'));
      expect(file, isNot(contains('gh')));
      expect(secure.entries.keys, <String>['Plumo/github/583231']);
    },
  );

  test('Disconnect on this device removes the credential, keeps the account '
      'known, and calls nothing on GitHub', () async {
    await accounts.confirm(DeviceAuthorized(pair('a'), octo));
    final int calls = gh.requests.length;
    await accounts.disconnect(octo.id);
    expect(secure.entries, isEmpty);
    expect(await accounts.state(), isA<GitHubNotConnected>());
    expect(gh.requests.length, calls);
    expect(accounts.authorizedAppsUrl.path, '/settings/apps/authorizations');
  });

  test('connecting again as the same user resumes; a different user '
      'disconnects the other on this device', () async {
    await accounts.confirm(DeviceAuthorized(pair('a'), octo));
    await accounts.markReconnect(octo.id, ReconnectReason.lostDuringRefresh);
    expect(
      ((await accounts.state()) as GitHubReconnectRequired).reason,
      ReconnectReason.lostDuringRefresh,
    );
    await accounts.confirm(DeviceAuthorized(pair('b'), octo));
    expect(await accounts.state(), isA<GitHubConnected>());

    const GitHubUser other = GitHubUser(id: 7, login: 'other');
    await accounts.confirm(DeviceAuthorized(pair('c'), other));
    expect(((await accounts.state()) as GitHubConnected).user, other);
    expect(secure.entries.keys, <String>['Plumo/github/7']);
    final List<SyncAccount> all = await store.load();
    expect(
      all.firstWhere((SyncAccount a) => a.id == octo.id).connected,
      isFalse,
    );
  });

  test(
    'a missing credential for a connected account is Reconnect required',
    () async {
      await accounts.confirm(DeviceAuthorized(pair('a'), octo));
      secure.entries.clear();
      expect(
        ((await accounts.state()) as GitHubReconnectRequired).reason,
        ReconnectReason.noCredential,
      );
    },
  );

  test('a 401 refreshes once and repeats the call', () async {
    await accounts.confirm(DeviceAuthorized(pair('a'), octo));
    gh.on('GET', '/api/user/installations', (FakeRequest r) {
      return r.bearer == 'ghu_a'
          ? const FakeReply(401)
          : const FakeReply(
              200,
              json: <String, Object?>{'installations': <Object?>[]},
            );
    });
    gh.on('POST', '/login/oauth/access_token', (_) {
      return const FakeReply(
        200,
        json: <String, Object?>{
          'access_token': 'ghu_b',
          'expires_in': 28800,
          'refresh_token': 'ghr_b',
          'refresh_token_expires_in': 15897600,
        },
      );
    });
    expect(await accounts.installations(), isEmpty);
    expect(gh.to('POST', '/login/oauth/access_token'), hasLength(1));
  });

  test('a refused refresh marks the account for reconnecting', () async {
    await accounts.confirm(DeviceAuthorized(pair('a'), octo));
    gh.on('GET', '/api/user/installations', (_) => const FakeReply(401));
    gh.on('POST', '/login/oauth/access_token', (_) {
      return const FakeReply(
        200,
        json: <String, Object?>{'error': 'bad_refresh_token'},
      );
    });
    await expectLater(
      accounts.installations(),
      throwsA(
        isA<GitHubAccessFailure>().having(
          (GitHubAccessFailure f) => f.reconnect,
          'reconnect',
          isTrue,
        ),
      ),
    );
    expect(
      ((await accounts.state()) as GitHubReconnectRequired).reason,
      ReconnectReason.revokedOrUsedElsewhere,
    );
  });

  group('remote access', () {
    SyncBinding binding({String? url, HostedRemote? hosted}) => SyncBinding(
      bindingId: StableVaultId.generate().value,
      vault: const VaultId('00000000000000000000000000000001'),
      vaultId: StableVaultId.generate(),
      remoteUrl: url,
      hosted: hosted,
    );
    const HostedRemote hosted = HostedRemote(
      provider: 'github',
      accountId: 583231,
      repositoryId: 42,
      displayName: 'octocat/notes',
    );

    GitHubRemoteAccess access({HostedTransport? gate}) => GitHubRemoteAccess(
      accounts: accounts,
      hosted: gate ?? const HostedTransportAllowed(),
    );

    test('clone URLs Plumo reaches', () {
      expect(isGitHubCloneUrl('https://github.com/octocat/notes.git'), isTrue);
      for (final String url in <String>[
        'http://github.com/octocat/notes.git',
        'https://github.com:444/octocat/notes.git',
        'https://u:p@github.com/octocat/notes.git',
        'https://github.com.evil.example/octocat/notes.git',
        'https://github.com/octocat/notes',
        'https://github.com/octocat/notes.git?x=1',
        'https://github.com/a/b/c.git',
        'git@github.com:octocat/notes.git',
      ]) {
        expect(isGitHubCloneUrl(url), isFalse, reason: url);
      }
    });

    test('remotes on this device as in M6; hosted ones only with a '
        'reference', () async {
      final GitHubRemoteAccess a = access();
      final SyncBinding local = binding(url: '/data/remote.git');
      expect(a.reaches(local), isTrue);
      expect(await a.prepare(local), isA<RemoteAccessReady>());
      final String url = 'https://${gh.endpoints.gitHost}/octocat/notes.git';
      expect(a.reaches(binding(url: url)), isFalse);
      expect(a.reaches(binding(url: url, hosted: hosted)), isTrue);
    });

    test('a refused gate, an unknown or disconnected account, and a '
        'reconnect each block, with nothing changed', () async {
      final SyncBinding b = binding(
        url: 'https://${gh.endpoints.gitHost}/octocat/notes.git',
        hosted: hosted,
      );
      expect(
        ((await access(
          gate: const HostedTransportRefused('not the tested build'),
        ).prepare(b)) as RemoteAccessBlocked).problem,
        RemoteAccessProblem.hostedTransportOff,
      );
      expect(
        ((await access().prepare(b)) as RemoteAccessBlocked).problem,
        RemoteAccessProblem.notConnected,
      );
      await accounts.confirm(DeviceAuthorized(pair('a'), octo));
      await accounts.disconnect(octo.id);
      expect(
        ((await access().prepare(b)) as RemoteAccessBlocked).problem,
        RemoteAccessProblem.notConnected,
      );
    });

    test('a refused remote is told apart by its repository ID', () async {
      await accounts.confirm(DeviceAuthorized(pair('a'), octo));
      final SyncBinding b = binding(
        url: 'https://${gh.endpoints.gitHost}/octocat/notes.git',
        hosted: hosted,
      );
      const TransportFailure refused = TransportFailure(
        TransportFailureKind.authentication,
        'HTTP 403',
      );
      // Renamed: found by ID at a new address, offered, never followed.
      gh.on('GET', '/api/repositories/42', (_) {
        return FakeReply(
          200,
          json: gh.repositoryJson(id: 42, owner: 'octocat', name: 'journal'),
        );
      });
      final RemoteDiagnosis moved = (await access().diagnose(b, refused))!;
      expect(moved.movedTo, 'http://127.0.0.1:${gh.port}/octocat/journal.git');
      expect(moved.movedName, 'octocat/journal');
      expect(moved.message, contains('octocat/journal'));

      // A permission to approve.
      gh.on('GET', '/api/repositories/42', (_) {
        return const FakeReply(
          403,
          headers: <String, String>{
            'X-Accepted-GitHub-Permissions': 'contents=read',
          },
        );
      });
      expect(
        (await access().diagnose(b, refused))!.message,
        contains('updated permissions'),
      );

      // Gone from the installation, uninstalled, or deleted.
      gh.on('GET', '/api/repositories/42', (_) => const FakeReply(404));
      expect(
        (await access().diagnose(b, refused))!.message,
        contains('can no longer reach octocat/notes'),
      );

      gh.on('GET', '/api/repositories/42', (_) {
        return const FakeReply(
          403,
          headers: <String, String>{'X-GitHub-SSO': 'required'},
        );
      });
      expect(
        (await access().diagnose(b, refused))!.message,
        contains('single sign-on'),
      );

      // A remote on this device has nothing to diagnose.
      expect(
        await access().diagnose(binding(url: '/data/r.git'), refused),
        isNull,
      );
    });

    test('a connected account hands the transport its token for the '
        'clone URL only', () async {
      await accounts.confirm(DeviceAuthorized(pair('a'), octo));
      final String url = 'https://${gh.endpoints.gitHost}/octocat/notes.git';
      // The fake's host is 127.0.0.1 over http; the provider hands
      // credentials only for HTTPS on that host.
      final RemoteAccessReady ready = await access().prepare(
        binding(url: url, hosted: hosted),
      ) as RemoteAccessReady;
      expect(ready.credentials.credentialsFor(url)!.secret, 'ghu_a');
      expect(
        ready.credentials.credentialsFor('https://evil.example/o/r.git'),
        isNull,
      );
    });
  });
}
