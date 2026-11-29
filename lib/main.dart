import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app/app_stores.dart';
import 'app/compose_plumo.dart';
import 'app/data_location.dart';
import 'app/native_library_licenses.dart';
import 'app/startup_gate.dart';
import 'core/directory_sync.dart';
import 'design/font_licenses.dart';
import 'features/data_root/application/data_root_startup.dart';
import 'features/data_root/data/win32_known_folders.dart';
import 'features/data_root/domain/data_area.dart';
import 'features/markdown/data/url_launcher_link_opener.dart';
import 'features/github/data/android_secure_store.dart';
import 'features/github/data/windows_credential_manager.dart';
import 'features/sync/data/git/android_ca_bundle.dart';
import 'features/sync/data/git/loaded_libgit2.dart';
import 'features/sync/domain/hosted_transport.dart';
import 'features/vaults/data/windows_explorer.dart';
import 'features/vaults/domain/vault.dart';
import 'features/vaults/domain/vault_registry.dart';

/// Composition root. The only place that knows platform directories
/// (ADR-007, ADR-016): vaults under app documents; app data in the data
/// root that startup resolves and checks first, before any store exists.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerFontLicenses();
  registerNativeLibraryLicenses();
  final Directory documents = await getApplicationDocumentsDirectory();

  final DataRootStartup startup = Platform.isWindows
      // The bootstrap and data root under LocalAppData, found without
      // creating anything; path_provider's support directory would
      // create the Roaming folder silently.
      ? DataRootStartup.windows(
          knownFolders: Win32KnownFolders.system(),
          syncDirectory: platformDirectorySync(),
          // Stores over a root only to prepare or validate its areas,
          // for the move from the Roaming folder.
          areasOver: (String root, AreaLayout layout) =>
              AppStores.over(root, layout).manager,
        )
      // Android keeps its support directory and paths as they are.
      : DataRootStartup.android(
          supportDirectory: () async =>
              (await getApplicationSupportDirectory()).path,
        );
  // The locks stay held for the whole process: the operating system
  // releases them when it ends, after the workspace's own exit handling
  // has flushed its last saves, which an earlier release would race.

  // Android's TLS roots for libgit2 (ADR-014, section 7). Without them
  // every certificate is refused, which fails closed; the app still opens.
  String? caBundle;
  try {
    caBundle = await androidCaBundle();
  } on Object catch (error) {
    debugPrint('The CA bundle for sync could not be prepared: $error');
  }

  // Whether hosted remotes may be reached: on Windows only through the
  // libgit2 build whose timeouts were validated (ADR-014, section 8). A
  // compatibility check, not a security boundary.
  final HostedTransport hosted = await checkHostedTransport();
  if (hosted case HostedTransportRefused(:final String reason)) {
    debugPrint('Hosted sync is off: $reason');
  }

  runApp(
    StartupGate(
      startup: startup,
      appFor: (StartupReady ready, DataLocationHost host) =>
          _appOver(ready, host, documents, caBundle, hosted),
      pickFolder: Platform.isWindows ? getDirectoryPath : null,
    ),
  );
}

/// The app over a root startup found ready: only now are stores built.
Widget _appOver(
  StartupReady ready,
  DataLocationHost host,
  Directory documents,
  String? caBundle,
  HostedTransport hosted,
) {
  final AppStores stores = AppStores.over(
    ready.root,
    ready.layout,
    syncDirectory: platformDirectorySync(),
  );
  final String appVaults = p.join(documents.path, 'Plumo');

  // The folders a data root must stay out of: every vault's.
  Future<List<String>> vaultFolders() async {
    try {
      return <String>{
        appVaults,
        for (final Vault vault in await stores.registry.load())
          switch (vault.location) {
            ExternalVaultLocation(:final String rootPath) => rootPath,
            AppVaultLocation() => appVaults,
          },
      }.toList();
    } on RegistryUnreadable {
      return <String>[appVaults];
    }
  }

  // Settings can show and change where the data is, for a data root on
  // Windows (ADR-016); not on Android, nor for the earlier version's
  // data used as it is.
  final DataLocation? location = Platform.isWindows && !ready.legacy
      ? DataLocation(
          path: ready.root,
          pickFolder: getDirectoryPath,
          check: (String folder) async =>
              host.check(folder, vaultFolders: await vaultFolders()),
          change: (String folder) async => host.change(
            folder,
            areas: stores.manager,
            vaultFolders: await vaultFolders(),
          ),
          cleanupPending: host.cleanupPending,
          cleanupResult: host.cleanupResult,
        )
      : null;
  return composePlumo(
    PlumoComposition(
      stores: stores,
      appVaults: appVaults,
      secureStore: Platform.isWindows
          ? WindowsCredentialManager()
          : AndroidSecureStore(),
      hosted: hosted,
      caBundle: caBundle,
      fileManager: Platform.isWindows ? showInExplorer : null,
      pickDirectory: Platform.isWindows ? getDirectoryPath : null,
      openExternalLink: openInPlatformApp,
      dataLocation: location,
      storageNotice: Platform.isAndroid
          ? 'Notes are stored only inside this app on this device. '
                'Uninstalling the app or clearing its storage deletes them, '
                'and there is no backup or export yet.'
          : null,
    ),
  );
}
