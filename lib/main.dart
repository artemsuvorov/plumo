import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app/plumo_app.dart';
import 'design/font_licenses.dart';
import 'core/directory_sync.dart';
import 'features/index/data/vault_indexes.dart';
import 'features/links/data/file_link_offer_store.dart';
import 'features/links/data/file_link_update_journals.dart';
import 'features/links/data/isolate_vault_scanner.dart';
import 'features/markdown/data/url_launcher_link_opener.dart';
import 'features/settings/data/json_app_settings_store.dart';
import 'features/workspace/data/json_workspace_layout_store.dart';
import 'features/vaults/application/vault_service.dart';
import 'features/vaults/data/json_vault_registry.dart';
import 'features/vaults/data/local_vault_locations.dart';
import 'features/vaults/data/windows_explorer.dart';
import 'features/vaults/domain/vault.dart';
import 'features/vaults/domain/vault_registry.dart';

/// Composition root. The only place that knows platform directories
/// (ADR-007): vaults under app documents, app metadata under app support.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerFontLicenses();
  final Directory documents = await getApplicationDocumentsDirectory();
  final Directory support = await getApplicationSupportDirectory();

  final JsonVaultRegistry registry = JsonVaultRegistry(
    File(p.join(support.path, 'vault_registry.json')),
  );
  final JsonWorkspaceLayoutStore layouts = JsonWorkspaceLayoutStore(
    Directory(p.join(support.path, 'workspace')),
  );
  // One index per vault, never inside a vault (ADR-012).
  final VaultIndexes indexes = VaultIndexes(
    Directory(p.join(support.path, 'indexes')),
  );
  // Link updates keep the original contents of the notes they change
  // until the user dismisses them (ADR-013).
  final FileLinkUpdateJournals linkJournals = FileLinkUpdateJournals(
    Directory(p.join(support.path, 'link_updates')),
    // Durable against power loss on Android; Windows is scoped to crashes
    // and termination (ADR-013, section 10).
    syncDirectory: platformDirectorySync(),
  );
  // Renames and moves whose links wait for the user, across restarts.
  final FileLinkOfferStore linkOffers = FileLinkOfferStore(
    Directory(p.join(support.path, 'link_offers')),
    syncDirectory: platformDirectorySync(),
  );
  final VaultService vaultService = VaultService(
    registry: registry,
    locations: LocalVaultLocations(
      p.join(documents.path, 'Plumo'),
      fileManager: Platform.isWindows ? showInExplorer : null,
    ),
    removalBlocker: (VaultId vault) async =>
        linkJournals.removalBlockReason(vault.value),
    forgetAppData: (VaultId vault) async {
      await indexes.forget(vault);
      await layouts.forget(vault);
      linkOffers.forget(vault);
    },
  );

  // Data of vaults removed while the app could not delete it.
  try {
    final Set<VaultId> known = <VaultId>{
      for (final Vault vault in await registry.load()) vault.id,
    };
    indexes.sweep(known);
    layouts.sweep(known);
    linkOffers.sweep(known);
  } on RegistryUnreadable {
    // Without a readable list nothing is known to be orphaned.
  }

  // Changes made while the app was in the background are found by size
  // and time when it returns.
  AppLifecycleListener(onResume: () => unawaited(indexes.reconcileAll()));

  runApp(
    PlumoApp(
      vaultService: vaultService,
      pickDirectory: Platform.isWindows ? getDirectoryPath : null,
      openExternalLink: openInPlatformApp,
      settingsStore: JsonAppSettingsStore(
        File(p.join(support.path, 'settings.json')),
      ),
      layoutStore: layouts,
      openCatalog: (Vault vault, String rootPath, storage) =>
          indexes.open(vault.id, rootPath, storage),
      linkJournals: linkJournals,
      linkOffers: linkOffers,
      // Renames and moves read the whole vault, off the UI isolate.
      linkScanner: IsolateVaultScanner.new,
      storageNotice: Platform.isAndroid
          ? 'Notes are stored only inside this app on this device. '
                'Uninstalling the app or clearing its storage deletes them, '
                'and there is no backup or export yet.'
          : null,
    ),
  );
}
