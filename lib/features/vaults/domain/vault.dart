import 'dart:math';

/// App-generated identity of a vault. It never changes, even when the vault
/// is renamed or its folder moves, and keys all app-managed vault metadata.
final class VaultId {
  const VaultId(this.value);

  /// A new random 128-bit identifier.
  factory VaultId.generate([Random? random]) {
    final Random source = random ?? Random.secure();
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < 16; i++) {
      buffer.write(source.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return VaultId(buffer.toString());
  }

  final String value;

  @override
  bool operator ==(Object other) => other is VaultId && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => value;
}

/// Where a vault's folder is. Only the storage adapter turns this into a real
/// filesystem location.
sealed class VaultLocation {
  const VaultLocation();
}

/// A folder the app created under its vaults home
/// (`<app documents>/Plumo/<folderName>`). Stored by name, so the vault is
/// found again even if the platform's documents path changes.
final class AppVaultLocation extends VaultLocation {
  const AppVaultLocation(this.folderName);

  final String folderName;

  @override
  bool operator ==(Object other) =>
      other is AppVaultLocation && other.folderName == folderName;

  @override
  int get hashCode => folderName.hashCode;
}

/// An existing folder the user registered (Windows only in the MVP).
final class ExternalVaultLocation extends VaultLocation {
  const ExternalVaultLocation(this.rootPath);

  /// Absolute platform path. Opaque to everything except the storage layer
  /// and for display.
  final String rootPath;

  @override
  bool operator ==(Object other) =>
      other is ExternalVaultLocation && other.rootPath == rootPath;

  @override
  int get hashCode => rootPath.hashCode;
}

/// A registered vault.
final class Vault {
  const Vault({
    required this.id,
    required this.name,
    required this.location,
    this.lastOpened,
  });

  final VaultId id;

  /// Display name. Independent of the folder name.
  final String name;
  final VaultLocation location;

  /// When the vault was last opened in the app (UTC), or null if never.
  /// Only used to list recent vaults first.
  final DateTime? lastOpened;

  /// This vault, opened at [time].
  Vault openedAt(DateTime time) =>
      Vault(id: id, name: name, location: location, lastOpened: time.toUtc());

  @override
  bool operator ==(Object other) =>
      other is Vault &&
      other.id == id &&
      other.name == name &&
      other.location == location &&
      other.lastOpened == lastOpened;

  @override
  int get hashCode => Object.hash(id, name, location, lastOpened);

  @override
  String toString() => 'Vault($name, $id)';
}
