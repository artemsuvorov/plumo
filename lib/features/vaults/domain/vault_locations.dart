import 'vault.dart';
import 'vault_storage.dart';

/// Turns [VaultLocation]s into storage. The only place that knows where the
/// vaults home is and how platform paths work.
abstract interface class VaultLocations {
  /// Creates the folder for a new app vault under the vaults home.
  ///
  /// Throws [VaultFolderTaken] if something with that name already exists.
  Future<AppVaultLocation> createAppFolder(String folderName);

  /// A storage for the vault's folder. Does not check that it exists.
  VaultStorage storageFor(VaultLocation location);

  /// Whether one location is the same folder as, or inside, the other.
  bool overlaps(VaultLocation a, VaultLocation b);

  /// A human-readable location for display.
  String describe(VaultLocation location);

  /// The default display name for a vault at [location].
  String defaultName(ExternalVaultLocation location);
}

final class VaultFolderTaken implements Exception {
  const VaultFolderTaken(this.folderName);

  final String folderName;

  @override
  String toString() => 'VaultFolderTaken: $folderName';
}
