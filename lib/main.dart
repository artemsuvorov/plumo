import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app/plumo_app.dart';
import 'design/font_licenses.dart';
import 'features/markdown/data/url_launcher_link_opener.dart';
import 'features/settings/data/json_app_settings_store.dart';
import 'features/workspace/data/json_workspace_layout_store.dart';
import 'features/vaults/application/vault_service.dart';
import 'features/vaults/data/json_vault_registry.dart';
import 'features/vaults/data/local_vault_locations.dart';
import 'features/vaults/data/windows_explorer.dart';

/// Composition root. The only place that knows platform directories
/// (ADR-007): vaults under app documents, app metadata under app support.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerFontLicenses();
  final Directory documents = await getApplicationDocumentsDirectory();
  final Directory support = await getApplicationSupportDirectory();

  final VaultService vaultService = VaultService(
    registry: JsonVaultRegistry(
      File(p.join(support.path, 'vault_registry.json')),
    ),
    locations: LocalVaultLocations(
      p.join(documents.path, 'Plumo'),
      fileManager: Platform.isWindows ? showInExplorer : null,
    ),
  );

  runApp(
    PlumoApp(
      vaultService: vaultService,
      pickDirectory: Platform.isWindows ? getDirectoryPath : null,
      openExternalLink: openInPlatformApp,
      settingsStore: JsonAppSettingsStore(
        File(p.join(support.path, 'settings.json')),
      ),
      layoutStore: JsonWorkspaceLayoutStore(
        Directory(p.join(support.path, 'workspace')),
      ),
      storageNotice: Platform.isAndroid
          ? 'Notes are stored only inside this app on this device. '
                'Uninstalling the app or clearing its storage deletes them, '
                'and there is no backup or export yet.'
          : null,
    ),
  );
}
