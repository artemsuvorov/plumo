import 'vault.dart';
import 'vault_path.dart';
import 'vault_storage.dart';

/// Turns [VaultLocation]s into storage. The only place that knows where the
/// vaults home is and how platform paths work.
abstract interface class VaultLocations {
  /// Creates the folder for a new app vault under the vaults home.
  ///
  /// Throws [VaultFolderTaken] if something with that name already exists.
  Future<AppVaultLocation> createAppFolder(String folderName);

  /// Whether a folder called [folderName] exists under the vaults home,
  /// compared as the filesystem does.
  Future<bool> appFolderExists(String folderName);

  /// The names of the folders under the vaults home.
  Future<List<String>> appFolderNames();

  /// A storage for the vault's folder. Does not check that it exists.
  VaultStorage storageFor(VaultLocation location);

  /// Whether one location is the same folder as, or inside, the other.
  bool overlaps(VaultLocation a, VaultLocation b);

  /// A human-readable location for display.
  String describe(VaultLocation location);

  /// The default display name for a vault at [location].
  String defaultName(ExternalVaultLocation location);

  /// The full location of [path] in the vault at [location], as the
  /// system names it, for showing and copying ("Copy path").
  String describeEntry(VaultLocation location, VaultPath path);

  /// Whether [reveal] can show entries in the system's file manager.
  /// Android has none the app could open on its private folders.
  bool get canReveal;

  /// Shows [path] selected in the system's file manager.
  ///
  /// Throws [RevealFailed] if the entry is gone or the file manager could
  /// not be started.
  Future<void> reveal(VaultLocation location, VaultPath path);
}

/// The file manager could not show an entry.
final class RevealFailed implements Exception {
  const RevealFailed(this.message);

  final String message;

  @override
  String toString() => 'RevealFailed: $message';
}

final class VaultFolderTaken implements Exception {
  const VaultFolderTaken(this.folderName);

  final String folderName;

  @override
  String toString() => 'VaultFolderTaken: $folderName';
}
