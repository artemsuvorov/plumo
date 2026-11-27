/// The Windows known folders the data root is found from (ADR-016,
/// sections 2, 3, and 8), behind an interface: the app asks Windows
/// (`win32_known_folders.dart`), tests answer with temporary folders, so
/// no test ever reads or writes the real user profile.
library;

import 'package:path/path.dart' as p;

import 'data_root_records.dart';

/// The known folders Plumo needs.
enum KnownFolder {
  /// `FOLDERID_LocalAppData`: holds the bootstrap, the instance lock, and
  /// the default data root.
  localAppData,

  /// `FOLDERID_RoamingAppData`: where installations before ADR-016 kept
  /// their data, found only to move it.
  roamingAppData,
}

/// What looking up a known folder gave.
sealed class KnownFolderLookup {
  const KnownFolderLookup(this.folder);

  final KnownFolder folder;
}

/// The folder's path, as Windows reports it. Looking it up created
/// nothing; the folder may or may not exist.
final class KnownFolderFound extends KnownFolderLookup {
  const KnownFolderFound(super.folder, this.path);

  final String path;

  @override
  String toString() => 'KnownFolderFound(${folder.name}: $path)';
}

/// Windows did not give the folder's path. There is no fallback to a
/// guessed or environment-variable path: the caller stops with this.
final class KnownFolderUnavailable extends KnownFolderLookup {
  const KnownFolderUnavailable(super.folder, this.reason);

  /// For diagnostics, not for the user, such as the failing HRESULT.
  final String reason;

  @override
  String toString() => 'KnownFolderUnavailable(${folder.name}: $reason)';
}

/// Looks up known folders without creating or changing anything.
abstract interface class KnownFolders {
  KnownFolderLookup lookup(KnownFolder folder);
}

/// Plumo's fixed places on a Windows standard installation, derived from
/// the known folders (ADR-016, sections 2, 3, and 8). Pure: naming a
/// place creates nothing, and a custom root comes from the bootstrap,
/// not from here.
final class WindowsDataRootLocations {
  WindowsDataRootLocations({
    required this.localAppData,
    required this.roamingAppData,
  });

  /// From the lookups of both folders, or the first lookup that failed.
  static ({WindowsDataRootLocations? locations, KnownFolderUnavailable? failed})
  resolve(KnownFolders folders) {
    final KnownFolderLookup local = folders.lookup(KnownFolder.localAppData);
    final KnownFolderLookup roaming = folders.lookup(
      KnownFolder.roamingAppData,
    );
    return switch ((local, roaming)) {
      (KnownFolderUnavailable failed, _) ||
      (_, KnownFolderUnavailable failed) => (locations: null, failed: failed),
      (
        KnownFolderFound(path: final String localPath),
        KnownFolderFound(path: final String roamingPath),
      ) =>
        (
          locations: WindowsDataRootLocations(
            localAppData: localPath,
            roamingAppData: roamingPath,
          ),
          failed: null,
        ),
    };
  }

  /// The folder names Windows' executable resources give
  /// (`windows/runner/Runner.rc`), which `path_provider` used for the
  /// legacy folder.
  static const String companyName = 'io.github.artemsuvorov';
  static const String productName = 'Plumo';

  final String localAppData;
  final String roamingAppData;

  static final p.Context _windows = p.Context(style: p.Style.windows);

  /// `%LOCALAPPDATA%\Plumo`: the bootstrap and the instance lock, never
  /// part of a data root.
  String get bootstrapFolder => _windows.join(localAppData, productName);

  String get bootstrapFile =>
      _windows.join(bootstrapFolder, DataRootFileNames.bootstrap);

  String get instanceLockFile =>
      _windows.join(bootstrapFolder, DataRootFileNames.instanceLock);

  /// `%LOCALAPPDATA%\Plumo\Data`: the default data root.
  String get defaultRoot => _windows.join(bootstrapFolder, 'Data');

  /// `%APPDATA%\io.github.artemsuvorov\Plumo`: where Plumo kept its data
  /// before ADR-016, found only to move it (section 8).
  String get legacyRoot =>
      _windows.join(roamingAppData, companyName, productName);
}
