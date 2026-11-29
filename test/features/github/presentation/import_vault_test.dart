import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/github/application/device_authorization.dart';
import 'package:plumo/features/github/application/github_accounts.dart';
import 'package:plumo/features/github/application/github_remote_access.dart';
import 'package:plumo/features/github/application/github_remote_directory.dart';
import 'package:plumo/features/github/data/github_http.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';
import 'package:plumo/features/github/presentation/github_scope.dart';
import 'package:plumo/features/github/presentation/import_vault.dart';
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_setup.dart';
import 'package:plumo/features/sync/application/vault_import.dart';
import 'package:plumo/features/sync/data/json_sync_accounts.dart';
import 'package:plumo/features/sync/domain/hosted_transport.dart';
import 'package:plumo/features/sync/domain/remote_directory.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';

import '../../../support/plumo_test_theme.dart';
import '../../sync/support/fake_remote_directory.dart';
import '../../sync/support/git_fixtures.dart';
import '../../sync/support/sync_fixture.dart';

/// "Get a vault from GitHub" (F4, owner, 2026-11-29): the vaults found are
/// listed by name, and a name already used on this device is said so,
/// with another offered, never taken silently.
void main() {
  testWidgets('a taken name is refused explicitly, and the offered name is '
      'used only when chosen', (WidgetTester tester) async {
    final Directory dir = tempFolder('import_ui');
    final SyncDevice device = SyncFixture(dir.path).device('a');
    final GitHubHttp http = GitHubHttp();
    addTearDown(http.close);
    final GitHubAccounts accounts = GitHubAccounts(
      app: const GitHubAppConfig(clientId: 'Iv1.test', slug: 'plumo-test'),
      store: JsonSyncAccounts(dir),
      credentials: GitHubCredentials(MemorySecureStore()),
      http: http,
    );
    final DateTime now = DateTime.now().toUtc();
    await tester.runAsync(
      () => accounts.confirm(
        DeviceAuthorized(
          GitHubTokenPair(
            accessToken: 'ghu_a',
            accessExpiresAt: now.add(const Duration(hours: 8)),
            refreshToken: 'ghr_a',
            refreshExpiresAt: now.add(const Duration(days: 180)),
          ),
          const GitHubUser(id: 583231, login: 'octocat'),
        ),
      ),
    );
    final SyncServices services = SyncServices(
      bindings: device.bindings,
      records: device.records,
      backends: device.backends,
      vaults: device,
    );
    final RemoteLocation location = RemoteLocation(
      hosted: const HostedRemote(
        provider: 'github',
        accountId: 583231,
        repositoryId: 42,
        displayName: 'octocat/Journal',
      ),
      url: 'unused',
      name: 'Journal',
    );
    final FakeRemoteDirectory found = FakeRemoteDirectory()
      ..listed.add(location)
      ..contents[location] = RemoteHoldsVault(StableVaultId.generate());
    final List<String> created = <String>[];
    final VaultImport importer = VaultImport(
      setup: SyncSetup(sync: services, directory: found),
      bindings: device.bindings,
      vaultNames: () async => <String>['journal'],
      create: (String name) async {
        created.add(name);
        throw const VaultImportRejected('Stopped here by the test.');
      },
      open: (_) async {},
    );
    final GitHubRemoteDirectory directory = GitHubRemoteDirectory(
      accounts: accounts,
      access: GitHubRemoteAccess(
        accounts: accounts,
        hosted: const HostedTransportAllowed(),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: GitHubScope(
          accounts: accounts,
          directory: directory,
          setup: SyncSetup(sync: services, directory: directory),
          openUrl: (Uri u) async => true,
          vaultOf: (_) async => null,
          child: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () => importVaultFromGitHub(context, importer),
                child: const Text('import'),
              ),
            ),
          ),
        ),
      ),
    );

    Future<void> until(Finder f) async {
      for (int i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(f, findsWidgets);
    }

    await tester.tap(find.text('import'));
    await until(find.text('octocat/Journal'));
    await tester.tap(find.text('octocat/Journal'));
    await until(find.text('Get vault'));
    await tester.tap(find.text('Get vault'));
    await until(find.textContaining('already on this device'));
    expect(created, isEmpty, reason: 'nothing is created under a taken name');

    await tester.tap(find.text('Use "Journal 2"'));
    await tester.pump();
    await tester.tap(find.text('Get vault'));
    await until(find.text('Stopped here by the test.'));
    expect(created, <String>['Journal 2']);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });
}
