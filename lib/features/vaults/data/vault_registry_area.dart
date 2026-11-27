import 'dart:io';

import '../../data_root/domain/data_area.dart';
import '../domain/vault_registry.dart';
import 'json_vault_registry.dart';

/// The vault registry's area of the data root (ADR-016, section 1).
final class VaultRegistryArea implements DataArea {
  VaultRegistryArea(this._store, {required this.path});

  final JsonVaultRegistry _store;

  /// The registry file, relative to the root.
  final String path;

  @override
  String get name => 'vaults';

  @override
  AreaGroup get group => AreaGroup.durable;

  @override
  List<String> get paths => <String>[path];

  @override
  Future<void> prepare() => _store.closeForMove();

  /// A missing registry is valid: no vaults yet. Loading only reads.
  @override
  Future<AreaValidation> validate(String root) async {
    try {
      await JsonVaultRegistry(File(resolveAreaPath(root, path))).load();
      return const AreaValid();
    } on RegistryUnreadable catch (error) {
      return AreaInvalid(error.detail);
    }
  }
}
