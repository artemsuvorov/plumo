import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/github/data/github_api.dart';
import 'package:plumo/features/github/data/github_http.dart';
import 'package:plumo/features/github/domain/github_failure.dart';
import 'package:plumo/features/github/domain/github_models.dart';

import '../support/fake_github.dart';

/// The GitHub REST adapter against a fake GitHub (M7, slice 2; ADR-017,
/// sections 2, 3, and 8).
void main() {
  late FakeGitHub gh;
  late GitHubHttp http;
  late GitHubApi api;
  const String token = 'ghu_testtoken0123456789';

  setUp(() async {
    gh = await FakeGitHub.start();
    http = GitHubHttp(
      timeout: const Duration(seconds: 2),
      now: () => DateTime.utc(2026, 11, 29, 12),
    );
    api = GitHubApi(http, endpoints: gh.endpoints);
  });

  tearDown(() async {
    http.close();
    await gh.close();
  });

  Future<GitHubFailure> failureOf(Future<Object?> call) async {
    try {
      await call;
    } on GitHubFailure catch (f) {
      return f;
    }
    fail('no failure');
  }

  test('the user by numeric ID, with a bearer token and API headers', () async {
    gh.on('GET', '/api/user', (_) {
      return const FakeReply(
        200,
        json: <String, Object?>{'id': 583231, 'login': 'octocat'},
      );
    });
    expect(
      await api.user(token),
      const GitHubUser(id: 583231, login: 'octocat'),
    );
    final FakeRequest r = gh.requests.single;
    expect(r.bearer, token);
    expect(r.headers['accept'], 'application/vnd.github+json');
    expect(r.headers['x-github-api-version'], '2022-11-28');
    expect(r.headers['user-agent'], 'Plumo');
  });

  test('installations and their repositories, page by page', () async {
    gh.on('GET', '/api/user/installations', (FakeRequest r) {
      final int page = int.parse(r.query['page']!);
      return FakeReply(
        200,
        json: <String, Object?>{
          'installations': <Object?>[
            for (int i = 0; i < (page == 1 ? 100 : 1); i++)
              <String, Object?>{
                'id': page * 1000 + i,
                'repository_selection': i == 0 ? 'selected' : 'all',
                'account': <String, Object?>{
                  'id': 7,
                  'login': 'acme',
                  'type': i == 0 ? 'Organization' : 'User',
                },
              },
          ],
        },
      );
    });
    final List<GitHubInstallation> all = await api.installations(token);
    expect(all, hasLength(101));
    expect(all.first.organization, isTrue);
    expect(all.first.allRepositories, isFalse);
    expect(gh.to('GET', '/api/user/installations'), hasLength(2));

    gh.on('GET', '/api/user/installations/1000/repositories', (_) {
      return FakeReply(
        200,
        json: <String, Object?>{
          'repositories': <Object?>[
            gh.repositoryJson(id: 42, name: 'notes', defaultBranch: 'vaults/x'),
          ],
        },
      );
    });
    final List<GitHubRepository> repos = await api.installationRepositories(
      token,
      1000,
    );
    expect(repos.single.id, 42);
    expect(repos.single.fullName, 'octo/notes');
    expect(repos.single.private, isTrue);
    expect(repos.single.defaultBranch, 'vaults/x');
    expect(gh.to('GET', '/api/user/repos'), isEmpty);
  });

  test('creating sends private: true and auto_init: false, for a user and '
      'for an organization', () async {
    gh.on('POST', '/api/user/repos', (FakeRequest r) {
      return FakeReply(201, json: gh.repositoryJson(id: 9, name: 'Notes'));
    });
    gh.on('POST', '/api/orgs/acme/repos', (FakeRequest r) {
      return FakeReply(
        201,
        json: gh.repositoryJson(id: 10, owner: 'acme', name: 'Team'),
      );
    });
    expect((await api.createRepository(token, name: 'Notes')).id, 9);
    expect(
      (await api.createRepository(
        token,
        name: 'Team',
        organization: 'acme',
      )).ownerLogin,
      'acme',
    );
    for (final FakeRequest r in gh.requests) {
      expect(r.json, <String, Object?>{
        'name': r.path.contains('orgs') ? 'Team' : 'Notes',
        'private': true,
        'auto_init': false,
      });
    }
  });

  test('a repository created public is never accepted', () async {
    gh.on('POST', '/api/user/repos', (_) {
      return FakeReply(
        201,
        json: gh.repositoryJson(id: 9, name: 'Notes', private: false),
      );
    });
    expect(
      (await failureOf(api.createRepository(token, name: 'Notes'))).kind,
      GitHubFailureKind.malformed,
    );
  });

  test('a taken name is a validation failure with GitHub\'s message', () async {
    gh.on('POST', '/api/user/repos', (_) {
      return const FakeReply(
        422,
        json: <String, Object?>{
          'message': 'Repository creation failed.',
          'errors': <Object?>[
            <String, Object?>{'message': 'name already exists on this account'},
          ],
        },
      );
    });
    final GitHubFailure f = await failureOf(
      api.createRepository(token, name: 'Notes'),
    );
    expect(f.kind, GitHubFailureKind.validation);
    expect(f.message, contains('name already exists'));
  });

  test('a repository is found by its ID', () async {
    gh.on('GET', '/api/repositories/42', (_) {
      return FakeReply(200, json: gh.repositoryJson(id: 42, name: 'renamed'));
    });
    expect((await api.repository(token, 42)).name, 'renamed');
  });

  test('vault branches, and an empty repository with none', () async {
    final GitHubRepository repo = GitHubRepository(
      id: 42,
      ownerId: 1,
      ownerLogin: 'octo',
      name: 'notes',
      private: true,
      cloneUrl: 'http://127.0.0.1:${gh.port}/octo/notes.git',
    );
    expect(await api.vaultBranches(token, repo), isEmpty);
    gh.on('GET', '/api/repositories/42/branches', (_) {
      return const FakeReply(
        200,
        json: <Object?>[
          <String, Object?>{'name': 'main'},
          <String, Object?>{'name': 'vaults/abc'},
        ],
      );
    });
    expect(await api.vaultBranches(token, repo), <String>['vaults/abc']);
  });

  test('a file\'s raw bytes on a ref, or null when it is missing', () async {
    final GitHubRepository repo = GitHubRepository(
      id: 42,
      ownerId: 1,
      ownerLogin: 'octo',
      name: 'notes',
      private: true,
      cloneUrl: 'http://127.0.0.1:${gh.port}/octo/notes.git',
    );
    gh.on('GET', '/api/repositories/42/contents/.plumo/vault.json', (
      FakeRequest r,
    ) {
      expect(r.query['ref'], 'vaults/abc');
      expect(r.headers['accept'], 'application/vnd.github.raw+json');
      return const FakeReply(200, text: '{"vaultId":"abc"}\n');
    });
    expect(
      utf8.decode(
        (await api.fileBytes(
          token,
          repo,
          '.plumo/vault.json',
          ref: 'vaults/abc',
        ))!,
      ),
      '{"vaultId":"abc"}\n',
    );
    expect(
      await api.fileBytes(token, repo, 'missing.json', ref: 'vaults/abc'),
      isNull,
    );
  });

  test('a clone URL on another host, or with user info, is refused', () async {
    gh.on('GET', '/api/repositories/1', (_) {
      return FakeReply(
        200,
        json: <String, Object?>{
          ...gh.repositoryJson(id: 1, name: 'x'),
          'clone_url': 'http://evil.example/octo/x.git',
        },
      );
    });
    gh.on('GET', '/api/repositories/2', (_) {
      return FakeReply(
        200,
        json: <String, Object?>{
          ...gh.repositoryJson(id: 2, name: 'x'),
          'clone_url': 'http://user:pw@127.0.0.1/octo/x.git',
        },
      );
    });
    expect(
      (await failureOf(api.repository(token, 1))).kind,
      GitHubFailureKind.malformed,
    );
    expect(
      (await failureOf(api.repository(token, 2))).kind,
      GitHubFailureKind.malformed,
    );
  });

  test('a folder on this device as clone URL is refused, unless the '
      'endpoints are the end-to-end suite\'s', () async {
    gh.on('GET', '/api/repositories/3', (_) {
      return FakeReply(
        200,
        json: <String, Object?>{
          ...gh.repositoryJson(id: 3, name: 'x'),
          'clone_url': Platform.isWindows ? r'C:\repos\x.git' : '/repos/x.git',
        },
      );
    });
    expect(
      (await failureOf(api.repository(token, 3))).kind,
      GitHubFailureKind.malformed,
    );
    expect(GitHubEndpoints.github.gitOnThisDevice, isFalse);
    final GitHubApi suite = GitHubApi(
      http,
      endpoints: GitHubEndpoints(
        web: gh.endpoints.web,
        api: gh.endpoints.api,
        gitHost: gh.endpoints.gitHost,
        gitOnThisDevice: true,
      ),
    );
    expect((await suite.repository(token, 3)).id, 3);
  });

  group('failures', () {
    Future<GitHubFailure> replyWith(FakeReply reply) {
      gh.on('GET', '/api/user', (_) => reply);
      return failureOf(api.user(token));
    }

    test('401 is unauthorized', () async {
      expect(
        (await replyWith(const FakeReply(401))).kind,
        GitHubFailureKind.unauthorized,
      );
    });

    test('403 carries X-Accepted-GitHub-Permissions', () async {
      final GitHubFailure f = await replyWith(
        const FakeReply(
          403,
          json: <String, Object?>{
            'message': 'Resource not accessible by integration',
          },
          headers: <String, String>{
            'X-Accepted-GitHub-Permissions':
                'contents=read; administration=write',
          },
        ),
      );
      expect(f.kind, GitHubFailureKind.forbidden);
      expect(f.acceptedPermissions, <String>[
        'contents=read',
        'administration=write',
      ]);
      expect(f.message, contains('not accessible by integration'));
    });

    test('403 for single sign-on', () async {
      expect(
        (await replyWith(
          const FakeReply(
            403,
            headers: <String, String>{
              'X-GitHub-SSO': 'required; url=https://x',
            },
          ),
        )).kind,
        GitHubFailureKind.ssoRequired,
      );
    });

    test('rate limits, with when to retry', () async {
      final GitHubFailure primary = await replyWith(
        const FakeReply(
          403,
          headers: <String, String>{
            'X-RateLimit-Remaining': '0',
            'X-RateLimit-Reset': '1796040000',
          },
        ),
      );
      expect(primary.kind, GitHubFailureKind.rateLimited);
      expect(
        primary.retryAt,
        DateTime.fromMillisecondsSinceEpoch(1796040000 * 1000, isUtc: true),
      );
      final GitHubFailure secondary = await replyWith(
        const FakeReply(429, headers: <String, String>{'Retry-After': '60'}),
      );
      expect(secondary.kind, GitHubFailureKind.rateLimited);
      expect(secondary.retryAt, DateTime.utc(2026, 11, 29, 12, 1));
    });

    test('404, 5xx, and a redirect, which is never followed', () async {
      expect(
        (await replyWith(const FakeReply(404))).kind,
        GitHubFailureKind.notFound,
      );
      expect(
        (await replyWith(const FakeReply(502))).kind,
        GitHubFailureKind.server,
      );
      final GitHubFailure moved = await replyWith(
        const FakeReply(
          301,
          headers: <String, String>{'Location': 'http://elsewhere.example/'},
        ),
      );
      expect(moved.kind, GitHubFailureKind.server);
      expect(gh.requests, hasLength(3));
    });

    test('a body that is not JSON is malformed', () async {
      expect(
        (await replyWith(const FakeReply(200, text: '<html>'))).kind,
        GitHubFailureKind.malformed,
      );
    });

    test('no answer within the timeout is a connection failure', () async {
      expect(
        (await replyWith(const FakeReply(200, hang: true))).kind,
        GitHubFailureKind.connection,
      );
    });

    test('a refused connection is a connection failure', () async {
      final ServerSocket s = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final int port = s.port;
      await s.close();
      final GitHubApi closed = GitHubApi(
        http,
        endpoints: GitHubEndpoints(
          web: Uri.parse('http://127.0.0.1:$port'),
          api: Uri.parse('http://127.0.0.1:$port'),
          gitHost: '127.0.0.1',
        ),
      );
      expect(
        (await failureOf(closed.user(token))).kind,
        GitHubFailureKind.connection,
      );
    });

    test('a name that does not resolve is offline', () {
      // As dart:io reports it; a real lookup's timing depends on the
      // machine's resolver.
      expect(
        socketFailure(
          const SocketException(
            "Failed host lookup: 'plumo-test.invalid'",
            osError: OSError('No such host is known', 11001),
          ),
        ).kind,
        GitHubFailureKind.offline,
      );
      expect(
        socketFailure(const SocketException('Connection reset by peer')).kind,
        GitHubFailureKind.connection,
      );
    });

    test('no token in any failure message', () async {
      gh.on('GET', '/api/user', (_) {
        return const FakeReply(
          401,
          json: <String, Object?>{'message': 'Bad credentials $token'},
        );
      });
      final GitHubFailure f = await failureOf(api.user(token));
      expect('$f', isNot(contains(token)));
      expect(f.message, isNot(contains(token)));
    });
  });
}
