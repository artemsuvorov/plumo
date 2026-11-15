import 'vault.dart';

/// The persisted list of registered vaults. App-managed state: it lives in
/// the app support directory, never inside a vault (ADR-007).
abstract interface class VaultRegistry {
  /// All registered vaults; empty when nothing was saved yet.
  ///
  /// Throws [RegistryUnreadable] when saved data exists but cannot be used.
  /// Callers must not save over it in that case.
  Future<List<Vault>> load();

  /// Replaces the saved list atomically.
  Future<void> save(List<Vault> vaults);
}

/// The registry exists but is corrupt, from a newer app version, or cannot be
/// read. Vault folders are untouched; only the list of them is affected.
final class RegistryUnreadable implements Exception {
  const RegistryUnreadable(this.detail);

  final String detail;

  @override
  String toString() => 'RegistryUnreadable: $detail';
}
