import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/github/application/github_accounts.dart';
import 'package:plumo/features/github/application/github_remote_access.dart';
import 'package:plumo/features/github/application/github_remote_directory.dart';
import 'package:plumo/features/sync/application/sync_setup.dart';
import 'package:plumo/features/sync/domain/hosted_transport.dart';
import 'package:plumo/features/github/data/github_http.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';
import 'package:plumo/features/github/presentation/github_scope.dart';
import 'package:plumo/features/github/presentation/set_up_sync.dart';
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/data/json_sync_accounts.dart';
import 'package:plumo/features/sync/presentation/sync_panel.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../../../support/plumo_test_theme.dart';
import '../../sync/support/git_fixtures.dart';
import '../../sync/support/sync_fixture.dart';

/// Finding sync (M7, the owner's manual test, 2026-11-29): a vault that is
/// not synced says so with a button, and a new vault offers it at once.
void main() {
  const Vault created = Vault(
    id: VaultId('00000000000000000000000000000009'),
    name: 'Journal',
    location: ExternalVaultLocation('unused'),
  );

  late SyncDevice none;
  setUp(
    () => none = SyncFixture(tempFolder('discovery_none').path).device('none'),
  );

  SyncServices noSync() => SyncServices(
    bindings: none.bindings,
    records: none.records,
    backends: none.backends,
    vaults: none,
  );

  Widget app({
    required Widget child,
    Future<void> Function(BuildContext, VaultId)? offer,
    SyncServices? services,
  }) => MaterialApp(
    theme: plumoTestTheme,
    home: SyncScope(
      services: services ?? noSync(),
      offerSetUp: offer,
      providerName: 'GitHub',
      child: Scaffold(body: child),
    ),
  );

  testWidgets('a new vault offers sync when a provider is configured', (
    WidgetTester tester,
  ) async {
    final List<VaultId> offered = <VaultId>[];
    await tester.pumpWidget(
      app(
        offer: (BuildContext c, VaultId v) async => offered.add(v),
        child: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => offerSyncForNewVault(context, created),
            child: const Text('create'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('create'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1)); // The bar slides in.
    expect(find.textContaining('Vault "Journal" created'), findsOneWidget);
    await tester.tap(find.text('Sync with GitHub'));
    await tester.pump();
    expect(offered, <VaultId>[created.id]);
  });

  testWidgets('without a provider, creating a vault says nothing new', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      app(
        child: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => offerSyncForNewVault(context, created),
            child: const Text('create'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('create'));
    await tester.pump();
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('the offer says the vault is not synced, with a button', (
    WidgetTester tester,
  ) async {
    final Directory dir = Directory.systemTemp.createTempSync('plumo_offer_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final GitHubHttp http = GitHubHttp();
    addTearDown(http.close);
    final GitHubAccounts accounts = GitHubAccounts(
      app: const GitHubAppConfig(clientId: 'Iv1.test', slug: 'plumo-test'),
      store: JsonSyncAccounts(dir),
      credentials: GitHubCredentials(MemorySecureStore()),
      http: http,
    );
    final SyncServices services = noSync();
    await tester.pumpWidget(
      app(
        services: services,
        child: GitHubScope(
          accounts: accounts,
          directory: _directoryOf(accounts),
          setup: SyncSetup(sync: services, directory: _directoryOf(accounts)),
          openUrl: (Uri u) async => true,
          vaultOf: (VaultId id) async => created,
          child: SetUpSyncOffer(vault: created.id, onDone: () {}),
        ),
      ),
    );
    expect(find.text('Only on this device'), findsOneWidget);
    expect(find.textContaining('your other devices'), findsOneWidget);
    expect(find.text('Sync with GitHub'), findsOneWidget);
  });
}

GitHubRemoteDirectory _directoryOf(GitHubAccounts accounts) =>
    GitHubRemoteDirectory(
      accounts: accounts,
      access: GitHubRemoteAccess(
        accounts: accounts,
        hosted: const HostedTransportAllowed(),
      ),
    );
