import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/github/application/device_authorization.dart';
import 'package:plumo/features/github/application/github_accounts.dart';
import 'package:plumo/features/github/application/github_remote_access.dart';
import 'package:plumo/features/github/application/github_remote_directory.dart';
import 'package:plumo/features/github/data/account_lock.dart';
import 'package:plumo/features/github/data/github_http.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';
import 'package:plumo/features/github/presentation/github_scope.dart';
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_setup.dart';
import 'package:plumo/features/sync/data/json_sync_accounts.dart';
import 'package:plumo/features/sync/domain/hosted_transport.dart';
import 'package:plumo/features/sync/presentation/sync_panel.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../../../support/plumo_test_theme.dart';
import '../../sync/support/fake_remote_directory.dart';
import '../../sync/support/git_fixtures.dart';
import '../../sync/support/sync_fixture.dart';
import 'fake_github.dart';

/// A connected GitHub over the fake server, for widget tests of the GitHub
/// journeys (M7, 2026-11-29). Real HTTP to the fake needs a real client,
/// and real I/O needs [settle] between pumps.
final class GitHubUiHarness {
  GitHubUiHarness._(this.gh, this.http, this.accounts, this.device);

  static Future<GitHubUiHarness> start(WidgetTester tester) async {
    late GitHubUiHarness h;
    await tester.runAsync(() async {
      final FakeGitHub gh = await FakeGitHub.start();
      final GitHubHttp http = GitHubHttp(
        // Widget tests stub HttpClient; the fake server needs a real one.
        client: HttpOverrides.runWithHttpOverrides(HttpClient.new, _Real()),
        timeout: const Duration(seconds: 2),
      );
      final Directory dir = tempFolder('github_ui');
      final SyncDevice device = SyncFixture(dir.path).device('a');
      final GitHubAccounts accounts = GitHubAccounts(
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
      h = GitHubUiHarness._(gh, http, accounts, device);
    });
    return h;
  }

  final FakeGitHub gh;
  final GitHubHttp http;
  final GitHubAccounts accounts;
  final SyncDevice device;

  /// What SyncSetup sees in a location; GitHub's own reads stay real.
  final FakeRemoteDirectory contents = FakeRemoteDirectory();

  late final SyncServices services = SyncServices(
    bindings: device.bindings,
    records: device.records,
    backends: device.backends,
    vaults: device,
  );

  late final GitHubRemoteDirectory directory = GitHubRemoteDirectory(
    accounts: accounts,
    access: GitHubRemoteAccess(
      accounts: accounts,
      hosted: const HostedTransportAllowed(),
    ),
  );

  final List<Uri> opened = <Uri>[];
  final List<VaultId> openedVaults = <VaultId>[];

  /// One installation on the user, holding [repositories].
  void installed({List<Map<String, Object?>> repositories = const []}) {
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
      (_) =>
          FakeReply(200, json: <String, Object?>{'repositories': repositories}),
    );
  }

  /// No installation yet.
  void notInstalled() => gh.on(
    'GET',
    '/api/user/installations',
    (_) => const FakeReply(
      200,
      json: <String, Object?>{'installations': <Object?>[]},
    ),
  );

  Widget app(Widget child) => MaterialApp(
    theme: plumoTestTheme,
    home: SyncScope(
      services: services,
      providerName: 'GitHub',
      openVault: openedVaults.add,
      child: GitHubScope(
        accounts: accounts,
        directory: directory,
        setup: SyncSetup(sync: services, directory: contents),
        openUrl: (Uri u) async {
          opened.add(u);
          return true;
        },
        vaultOf: (_) async => null,
        child: Scaffold(body: child),
      ),
    ),
  );

  /// Lets real I/O finish until [finder] is shown.
  Future<void> settle(WidgetTester tester, Finder finder) async {
    for (int i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(finder, findsWidgets);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.runAsync(() async {
      await services.stopAll();
      accounts.dispose();
      http.close();
      await gh.close();
    });
    await tester.pump(const Duration(seconds: 16)); // HTTP idle timers.
  }
}

final class _Real extends HttpOverrides {}
