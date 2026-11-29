// ADR-017, section 9, against GitHub itself (M7, slice 10). Test-only and
// skipped unless dedicated, disposable test credentials are supplied
// (owner, 2026-11-29): never in lib/, Git, logs, URLs, or fixtures.
//
// Supply them in a git-ignored file named by PLUMO_TEST_GITHUB_SECRETS
// (`*.secrets` is ignored), JSON:
//
//   {"clientId": "Iv1...", "refreshToken": "ghr_...",
//    "organization": "<optional org with Plumo installed>"}
//
// The refresh token comes from one device flow of the test account with
// the registered app (Plumo's own Connect, or any device-flow client with
// the app's client ID). Each run rotates it and writes the new one back to
// the file before anything else, so the file stays usable.
//
// The run creates private repositories named plumo-m7-test-<random>.
// Plumo has no permission to delete them; remove them by hand.
//
//   PLUMO_TEST_GITHUB_SECRETS=C:\path\github_test.secrets flutter test test/hosted
@Tags(<String>['hosted'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/core/redaction.dart';
import 'package:plumo/features/github/data/github_api.dart';
import 'package:plumo/features/github/data/github_http.dart';
import 'package:plumo/features/github/data/github_oauth.dart';
import 'package:plumo/features/github/domain/github_failure.dart';
import 'package:plumo/features/github/domain/github_models.dart';
import 'package:plumo/features/sync/data/git/git_worker.dart';
import 'package:plumo/features/sync/domain/commit_messages.dart';
import 'package:plumo/features/sync/domain/history.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';

void main() {
  final String? secretsPath = Platform.environment['PLUMO_TEST_GITHUB_SECRETS'];
  final bool supplied = secretsPath != null && File(secretsPath).existsSync();
  final String? skip = supplied
      ? null
      : 'set PLUMO_TEST_GITHUB_SECRETS to a git-ignored file of test '
            'credentials to run the hosted checks';

  late Map<String, Object?> secrets;
  late GitHubHttp http;
  late GitHubOAuth oauth;
  late GitHubApi api;
  late GitHubTokenPair tokens;
  late Directory root;
  final List<String> logged = <String>[];
  final String suffix = Random.secure().nextInt(1 << 30).toRadixString(36);

  setUpAll(() async {
    if (!supplied) {
      return;
    }
    secrets = jsonDecode(
      File(secretsPath).readAsStringSync(),
    ) as Map<String, Object?>;
    http = GitHubHttp();
    final GitHubAppConfig app = GitHubAppConfig(
      clientId: secrets['clientId']! as String,
      slug: 'unused',
    );
    oauth = GitHubOAuth(http, app: app);
    api = GitHubApi(http);
    // Rotation first, and the new refresh token kept at once.
    final String old = secrets['refreshToken']! as String;
    tokens = await oauth.refresh(old);
    File(secretsPath).writeAsStringSync(
      jsonEncode(<String, Object?>{
        ...secrets,
        'refreshToken': tokens.refreshToken,
      }),
    );
    secrets['oldRefreshToken'] = old;
    root = Directory.systemTemp.createTempSync('plumo_hosted_');
  });

  tearDownAll(() {
    if (!supplied) {
      return;
    }
    http.close();
    root.deleteSync(recursive: true);
    // Nothing logged may carry a token.
    for (final String line in logged) {
      expect(line, isNot(contains(tokens.accessToken)));
      expect(line, isNot(contains(tokens.refreshToken)));
      expect(redactSecrets(line), line);
    }
  });

  void log(String line) {
    logged.add(line);
    // ignore: avoid_print
    print('PLUMO_HOSTED $line');
  }

  test(
    'refresh rotates: the old refresh token is refused afterwards',
    () async {
      expect(tokens.accessToken, startsWith('ghu_'));
      expect(tokens.refreshToken, startsWith('ghr_'));
      await expectLater(
        oauth.refresh(secrets['oldRefreshToken']! as String),
        throwsA(isA<RefreshRejected>()),
      );
      log('rotation: the old refresh token is refused');
    },
    skip: skip,
  );

  test(
    'the user, the installations, and a private empty repository that '
    'joins the installation',
    () async {
      final GitHubUser user = await api.user(tokens.accessToken);
      log('user ${user.id}');
      final List<GitHubInstallation> installs = await api.installations(
        tokens.accessToken,
      );
      final GitHubInstallation personal = installs.firstWhere(
        (GitHubInstallation i) => i.accountId == user.id,
      );
      final GitHubRepository repo = await api.createRepository(
        tokens.accessToken,
        name: 'plumo-m7-test-$suffix',
      );
      expect(repo.private, isTrue);
      expect(repo.defaultBranch, anyOf(isNull, isEmpty, isA<String>()));
      final List<GitHubRepository> visible = await api.installationRepositories(
        tokens.accessToken,
        personal.id,
      );
      expect(visible.map((GitHubRepository r) => r.id), contains(repo.id));
      log('created ${repo.fullName} (${repo.id}), visible in the installation');

      // Git over HTTPS with the user token, only through the callback; the
      // first push of vaults/<id> becomes the default branch (section 5).
      const String target = 'vaults/m7hostedtest00000000000000000';
      final _Token creds = _Token(tokens.accessToken);
      Future<GitWorker> device(String name) async {
        final String vault = p.join(root.path, name);
        Directory(vault).createSync();
        final GitWorker w = await GitWorker.open(
          GitRepositoryLocation(
            gitDir: p.join(root.path, 'sync', '$name.git'),
            vaultRoot: vault,
            target: target,
          ),
          create: true,
        );
        await w.setRemote(repo.cloneUrl);
        return w;
      }

      final GitWorker a = await device('a');
      File(p.join(root.path, 'a', 'Plan.md')).writeAsStringSync('hosted\n');
      final Revision r = await a.prepareResult(
        paths: <String>{'Plan.md'},
        parents: <Revision>[],
        anchor: 'step',
        message: CommitMessages.enableSync,
      );
      expect(await a.advance(target, expected: null, next: r), isTrue);
      final PushOutcome pushed = await a.push(target, credentials: creds);
      log('push: $pushed');
      expect(pushed, isA<PushSucceeded>());
      await a.close();

      // GitHub sets the default branch a few seconds after the first push
      // (found 2026-11-29): poll, bounded, for the branch to exist and to
      // become the default.
      final Stopwatch waited = Stopwatch()..start();
      const Duration limit = Duration(seconds: 60);
      int polls = 0;
      String? defaultBranch;
      List<String> branches = <String>[];
      while (true) {
        polls++;
        branches = await api.vaultBranches(tokens.accessToken, repo);
        defaultBranch = (await api.repository(
          tokens.accessToken,
          repo.id,
        )).defaultBranch;
        if (branches.contains(target) && defaultBranch == target) {
          break;
        }
        if (waited.elapsed >= limit) {
          fail(
            'after ${waited.elapsed.inSeconds} s and $polls polls, '
            'default_branch is "$defaultBranch" and the vault branches are '
            '$branches; expected "$target" to exist and be the default',
          );
        }
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      log(
        'default branch: $defaultBranch after '
        '${waited.elapsed.inMilliseconds} ms, $polls polls; branches $branches',
      );

      final GitWorker b = await device('b');
      final FetchOutcome fetched = await b.fetch(target, credentials: creds);
      log('fetch: $fetched');
      expect((fetched as Fetched).remote, r);
      await b.close();

      // A wrong token is refused as authentication, with no token in it.
      final GitWorker c = await device('c');
      final FetchOutcome refused = await c.fetch(
        target,
        credentials: const _Token('ghu_notavalidtoken000000000000000000000'),
      );
      // Not "token:": the redaction check below treats "token: <value>" as a
      // secret field, as redactSecrets does.
      log('wrong credential refused: $refused');
      expect(
        (refused as FetchFailed).failure.kind,
        TransportFailureKind.authentication,
      );
      await c.close();

      // A user-token 403 names what was missing.
      try {
        await http
            .send(
              'GET',
              Uri.parse('https://api.github.com/repos/${repo.fullName}/hooks'),
              token: tokens.accessToken,
            )
            .then((GitHubReply reply) {
              if (!reply.ok) {
                throw http.failureOf(reply);
              }
            });
        fail('listing hooks needs a permission Plumo does not have');
      } on GitHubFailure catch (f) {
        log('403: ${f.kind.name} ${f.acceptedPermissions}');
        expect(f.kind, GitHubFailureKind.forbidden);
        expect(f.acceptedPermissions, isNotEmpty);
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'an organization repository with Repository creation: write only',
    () async {
      final String? org = secrets['organization'] as String?;
      if (org == null) {
        markTestSkipped('no organization in the secrets file');
        return;
      }
      try {
        final GitHubRepository repo = await api.createRepository(
          tokens.accessToken,
          name: 'plumo-m7-test-$suffix',
          organization: org,
        );
        expect(repo.private, isTrue);
        log('organization repository ${repo.fullName} created');
      } on GitHubFailure catch (f) {
        // Recorded, never worked around (owner, 2026-11-29).
        log('organization refused: ${f.kind.name} ${f.acceptedPermissions}');
        rethrow;
      }
    },
    skip: skip,
  );
}

final class _Token implements CredentialProvider {
  const _Token(this.token);

  final String token;

  @override
  Credential? credentialsFor(String remoteUrl) =>
      Credential(user: 'x-access-token', secret: token);
}
