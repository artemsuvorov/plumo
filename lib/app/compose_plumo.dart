/// The app over a data root startup found ready: every store, service, and
/// adapter, wired as the app runs. `main` passes the platform's pieces;
/// the end-to-end suite (M7, 2026-11-30) passes temporary folders, a
/// secure store in memory, and a fake GitHub, and gets the same app.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../features/github/application/github_accounts.dart';
import '../features/github/application/github_remote_access.dart';
import '../features/github/application/github_remote_directory.dart';
import '../features/github/data/github_http.dart';
import '../features/github/domain/credential_store.dart';
import '../features/github/domain/github_models.dart';
import '../features/links/data/isolate_vault_scanner.dart';
import '../features/markdown/domain/link_target.dart';
import '../features/sync/application/sync_services.dart';
import '../features/sync/data/git/git_sync_backends.dart';
import '../features/sync/domain/hosted_transport.dart';
import '../features/vaults/application/vault_service.dart';
import '../features/vaults/data/local_vault_locations.dart';
import '../features/vaults/domain/vault.dart';
import '../features/vaults/domain/vault_registry.dart';
import '../features/vaults/presentation/vault_list_page.dart';
import 'app_stores.dart';
import 'data_location.dart';
import 'plumo_app.dart';
import 'registry_vault_locator.dart';

/// What differs between the app on a device and the app under test.
final class PlumoComposition {
  const PlumoComposition({
    required this.stores,
    required this.appVaults,
    required this.secureStore,
    required this.hosted,
    this.caBundle,
    this.githubApp,
    this.endpoints,
    this.githubHttp,
    this.fileManager,
    this.pickDirectory,
    this.openExternalLink,
    this.dataLocation,
    this.storageNotice,
    this.layout,
  });

  final AppStores stores;

  /// Where app vaults live: `<app documents>/Plumo` (ADR-007).
  final String appVaults;

  /// The platform's secure storage (ADR-017, section 6).
  final SecureStore secureStore;

  /// Whether hosted remotes may be reached (ADR-014, section 8).
  final HostedTransport hosted;

  /// Android's TLS roots for libgit2 (ADR-014, section 7).
  final String? caBundle;

  /// The build's GitHub App; by default from `--dart-define`.
  final GitHubAppConfig? githubApp;

  /// Where GitHub is; github.com by default.
  final GitHubEndpoints? endpoints;
  final GitHubHttp? githubHttp;

  final Future<void> Function(String path)? fileManager;
  final DirectoryPicker? pickDirectory;
  final ExternalLinkOpener? openExternalLink;
  final DataLocation? dataLocation;
  final String? storageNotice;
  final AppLayout? layout;
}

/// The app, composed (ADR-007, ADR-016, ADR-017).
Widget composePlumo(PlumoComposition c) {
  final AppStores stores = c.stores;
  final VaultService vaultService = VaultService(
    registry: stores.registry,
    locations: LocalVaultLocations(c.appVaults, fileManager: c.fileManager),
    removalBlocker: (VaultId vault) async =>
        stores.linkJournals.removalBlockReason(vault.value),
    forgetAppData: (VaultId vault) async {
      await stores.indexes.forget(vault);
      await stores.layouts.forget(vault);
      stores.linkOffers.forget(vault);
    },
  );

  // GitHub (M7, ADR-017): the build's non-secret app configuration, the
  // platform's secure storage only, and account references in the sync
  // area. No client secret exists anywhere.
  final GitHubAccounts accounts = GitHubAccounts(
    app: c.githubApp ?? GitHubAppConfig.fromEnvironment(),
    store: stores.syncAccounts,
    credentials: GitHubCredentials(c.secureStore),
    http: c.githubHttp ?? GitHubHttp(),
    endpoints: c.endpoints,
  );

  // Sync of the vaults bound on this device: remotes on this device as in
  // M6, and GitHub repositories through the account's credentials and the
  // hosted-transport gate. TLS is set up as ADR-014 says.
  final GitHubRemoteAccess access = GitHubRemoteAccess(
    accounts: accounts,
    hosted: c.hosted,
  );
  final RegistryVaultLocator located = RegistryVaultLocator(
    stores.registry,
    vaultService,
  );
  final SyncServices sync = SyncServices(
    bindings: stores.syncBindings,
    records: stores.syncRecords,
    backends: GitSyncBackends(
      stores.syncBindings,
      folderOf: located.folderOf,
      caBundle: c.caBundle,
    ),
    vaults: located,
    access: access,
  );
  stores.stopSync = sync.stopAll;

  // Data of vaults removed while the app could not delete it.
  unawaited(() async {
    try {
      final Set<VaultId> known = <VaultId>{
        for (final Vault vault in await stores.registry.load()) vault.id,
      };
      stores.indexes.sweep(known);
      stores.layouts.sweep(known);
      stores.linkOffers.sweep(known);
    } on RegistryUnreadable {
      // Without a readable list nothing is known to be orphaned.
    }
  }());

  return WhileShown(
    // Changes made while the app was in the background are found by size
    // and time when it returns, for as long as this app is shown: after a
    // change of data location the app over the old stores is gone, and so
    // is its listener.
    onResume: () {
      unawaited(stores.indexes.reconcileAll());
      // Edits made in other apps meanwhile show as not synced (F3).
      unawaited(sync.checkLocalChanges());
    },
    child: PlumoApp(
      vaultService: vaultService,
      pickDirectory: c.pickDirectory,
      openExternalLink: c.openExternalLink,
      settingsStore: stores.settings,
      layoutStore: stores.layouts,
      layout: c.layout,
      openCatalog: (Vault vault, String rootPath, storage) =>
          stores.indexes.open(vault.id, rootPath, storage),
      linkJournals: stores.linkJournals,
      linkOffers: stores.linkOffers,
      // Renames and moves read the whole vault, off the UI isolate.
      linkScanner: IsolateVaultScanner.new,
      dataLocation: c.dataLocation,
      sync: sync,
      github: (
        accounts: accounts,
        directory: GitHubRemoteDirectory(accounts: accounts, access: access),
      ),
      storageNotice: c.storageNotice,
    ),
  );
}

/// [child], with a lifecycle listener that lives exactly as long as it.
class WhileShown extends StatefulWidget {
  const WhileShown({super.key, required this.onResume, required this.child});

  final VoidCallback onResume;
  final Widget child;

  @override
  State<WhileShown> createState() => _WhileShownState();
}

class _WhileShownState extends State<WhileShown> {
  late final AppLifecycleListener _listener = AppLifecycleListener(
    onResume: () => widget.onResume(),
  );

  @override
  void initState() {
    super.initState();
    _listener;
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
