import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/github/application/device_authorization.dart';
import 'package:plumo/features/github/application/github_accounts.dart';
import 'package:plumo/features/github/application/github_remote_access.dart';
import 'package:plumo/features/github/application/github_remote_directory.dart';
import 'package:plumo/features/sync/application/sync_setup.dart';
import 'package:plumo/features/sync/domain/hosted_transport.dart';
import 'package:plumo/features/github/data/account_lock.dart';
import 'package:plumo/features/github/data/github_http.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';
import 'package:plumo/features/github/presentation/github_scope.dart';
import 'package:plumo/features/github/presentation/repository_picker.dart';
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/data/json_sync_accounts.dart';

import '../../../support/plumo_test_theme.dart';
import '../../sync/support/git_fixtures.dart';
import '../../sync/support/sync_fixture.dart';
import '../support/fake_github.dart';

/// Creating a repository from the picker (M7 manual test, 2026-11-29): a
/// name GitHub refuses must say why, never leave the dialog as it was.
void main() {
  late FakeGitHub gh;
  late GitHubHttp http;
  late GitHubAccounts accounts;
  late SyncServices services;

  setUp(() async {
    gh = await FakeGitHub.start();
    http = GitHubHttp(
      // Widget tests stub HttpClient; the fake server needs a real one.
      client: HttpOverrides.runWithHttpOverrides(HttpClient.new, _Real()),
      timeout: const Duration(seconds: 2),
    );
    final Directory dir = tempFolder('picker');
    final SyncDevice device = SyncFixture(dir.path).device('a');
    accounts = GitHubAccounts(
      app: const GitHubAppConfig(clientId: 'Iv1.test', slug: 'plumo-test'),
      store: JsonSyncAccounts(device.bindings.folder),
      credentials: GitHubCredentials(MemorySecureStore()),
      http: http,
      lock: FileAccountLock(folder: Directory('${dir.path}/locks')),
      endpoints: gh.endpoints,
    );
    final DateTime now = DateTime.now().toUtc();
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
    gh.on(
      'GET',
      '/api/user/installations',
      (_) => const FakeReply(
        200,
        json: <String, Object?>{
          'installations': <Object?>[
            <String, Object?>{
              'id': 7,
              'account': <String, Object?>{
                'id': 583231,
                'login': 'octocat',
                'type': 'User',
              },
              'repository_selection': 'selected',
            },
          ],
        },
      ),
    );
    gh.on(
      'GET',
      '/api/user/installations/7/repositories',
      (_) => const FakeReply(
        200,
        json: <String, Object?>{'repositories': <Object?>[]},
      ),
    );
  });

  tearDown(() async {
    await services.stopAll();
    accounts.dispose();
    http.close();
    await gh.close();
  });

  Future<void> openAndCreate(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: GitHubScope(
          accounts: accounts,
          directory: _directoryOf(accounts),
          setup: SyncSetup(sync: services, directory: _directoryOf(accounts)),
          openUrl: (Uri u) async => true,
          vaultOf: (_) async => null,
          child: const Scaffold(
            body: RepositoryPickerDialog(vaultName: 'Journal'),
          ),
        ),
      ),
    );
    await settle(tester, find.text('New repository'));
    await tester.tap(find.text('New repository'));
    await tester.pump();
    await tester.tap(find.text('Create'));
    await settle(tester, find.byType(LinearProgressIndicator), gone: true);
  }

  testWidgets('a name already taken says so', (WidgetTester tester) async {
    gh.on(
      'POST',
      '/api/user/repos',
      (_) => const FakeReply(
        422,
        json: <String, Object?>{
          'message': 'Repository creation failed.',
          'errors': <Object?>[
            <String, Object?>{
              'resource': 'Repository',
              'code': 'custom',
              'field': 'name',
              'message': 'name already exists on this account',
            },
          ],
        },
      ),
    );
    await openAndCreate(tester);
    expect(gh.to('POST', '/api/user/repos'), hasLength(1));
    expect(find.textContaining('already exists'), findsOneWidget);
    http.close();
    await tester.pump(const Duration(seconds: 16)); // The idle timer.
  });
}

/// Lets the real HTTP calls finish until [finder] is (or, [gone], is no
/// longer) shown, for up to a few seconds.
Future<void> settle(
  WidgetTester tester,
  Finder finder, {
  bool gone = false,
}) async {
  for (int i = 0; i < 40; i++) {
    await tester.runAsync(() => Future<void>.delayed(_settle));
    await tester.pump();
    if (finder.evaluate().isEmpty == gone) {
      return;
    }
  }
}

final class _Real extends HttpOverrides {}

const Duration _settle = Duration(milliseconds: 50);

GitHubRemoteDirectory _directoryOf(GitHubAccounts accounts) =>
    GitHubRemoteDirectory(
      accounts: accounts,
      access: GitHubRemoteAccess(
        accounts: accounts,
        hosted: const HostedTransportAllowed(),
      ),
    );
