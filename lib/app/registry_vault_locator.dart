import '../features/sync/application/sync_safety.dart';
import '../features/vaults/application/vault_service.dart';
import '../features/vaults/domain/vault.dart';
import '../features/vaults/domain/vault_path.dart';
import '../features/vaults/domain/vault_registry.dart';
import '../features/vaults/domain/vault_storage.dart';

/// Sync's view of the registered vaults (ADR-015), over the vault service,
/// so that sync reads and writes a vault through the one serialized
/// storage its notes use. Raw folder paths stay here and in the adapters.
final class RegistryVaultLocator implements VaultLocator {
  RegistryVaultLocator(this._registry, this._service);

  final VaultRegistry _registry;
  final VaultService _service;

  /// The registry as last read; every [vaults] call reads it again.
  Map<VaultId, Vault> _known = <VaultId, Vault>{};

  @override
  Future<List<VaultId>> vaults() async {
    try {
      _known = <VaultId, Vault>{
        for (final Vault v in await _registry.load()) v.id: v,
      };
    } on RegistryUnreadable {
      _known = <VaultId, Vault>{};
    }
    return _known.keys.toList();
  }

  @override
  VaultStorage? storageOf(VaultId vault) => switch (_known[vault]) {
    final Vault v => _service.storageOf(v),
    null => null,
  };

  /// The folder of [vault] on this device, for the Git adapter only.
  String folderOf(VaultId vault) =>
      _service.describeEntry(_known[vault]!, VaultPath.root);
}
