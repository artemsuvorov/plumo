import 'dart:convert';
import 'dart:io';

import '../../../core/atomic_file.dart';
import '../../../core/write_gate.dart';
import '../domain/vault.dart';
import '../domain/vault_registry.dart';

/// [VaultRegistry] stored as one JSON file, replaced atomically on save.
class JsonVaultRegistry implements VaultRegistry {
  JsonVaultRegistry(this._file);

  static const int formatVersion = 1;

  final File _file;
  final WriteGate _gate = WriteGate();

  /// Stops new saves and waits for one in flight, for a data-root move
  /// (ADR-016). A save after it throws [StoreClosedForMove].
  Future<void> closeForMove() => _gate.close();

  @override
  Future<List<Vault>> load() async {
    final String text;
    try {
      if (!await _file.exists()) {
        return <Vault>[];
      }
      text = await _file.readAsString();
    } on FileSystemException catch (error) {
      throw RegistryUnreadable('cannot read ${_file.path}: ${error.message}');
    }
    try {
      return _decode(jsonDecode(text));
    } on RegistryUnreadable {
      rethrow;
    } on Object catch (error) {
      // FormatException, TypeError from unexpected shapes, and so on.
      throw RegistryUnreadable('invalid data in ${_file.path}: $error');
    }
  }

  @override
  Future<void> save(List<Vault> vaults) => _gate.run(() => _save(vaults));

  Future<void> _save(List<Vault> vaults) async {
    await _file.parent.create(recursive: true);
    final String text = const JsonEncoder.withIndent('  ')
        .convert(<String, Object>{
          'version': formatVersion,
          'vaults': <Object>[for (final Vault vault in vaults) _encode(vault)],
        });
    await writeFileAtomically(_file, utf8.encode('$text\n'));
  }

  static Map<String, Object> _encode(Vault vault) {
    final DateTime? lastOpened = vault.lastOpened;
    return <String, Object>{
      'id': vault.id.value,
      'name': vault.name,
      // Optional, added in M2. Older files simply lack it, so the format
      // version did not change.
      if (lastOpened != null)
        'lastOpened': lastOpened.toUtc().toIso8601String(),
      'location': switch (vault.location) {
        AppVaultLocation(:final String folderName) => <String, String>{
          'type': 'app',
          'folder': folderName,
        },
        ExternalVaultLocation(:final String rootPath) => <String, String>{
          'type': 'external',
          'path': rootPath,
        },
      },
    };
  }

  static List<Vault> _decode(Object? json) {
    final Map<String, Object?> root = json! as Map<String, Object?>;
    final int version = root['version']! as int;
    if (version > formatVersion) {
      throw RegistryUnreadable(
        'saved by a newer app version (format $version)',
      );
    }
    final List<Object?> items = root['vaults']! as List<Object?>;
    return <Vault>[
      for (final Object? item in items)
        _decodeVault(item! as Map<String, Object?>),
    ];
  }

  static Vault _decodeVault(Map<String, Object?> json) {
    final Map<String, Object?> location =
        json['location']! as Map<String, Object?>;
    final String? lastOpened = json['lastOpened'] as String?;
    return Vault(
      id: VaultId(json['id']! as String),
      name: json['name']! as String,
      lastOpened: lastOpened == null ? null : DateTime.parse(lastOpened),
      location: switch (location['type']) {
        'app' => AppVaultLocation(location['folder']! as String),
        'external' => ExternalVaultLocation(location['path']! as String),
        final Object? other => throw RegistryUnreadable(
          'unknown vault location type "$other"',
        ),
      },
    );
  }
}
