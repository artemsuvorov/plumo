import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/vault.dart';
import '../domain/vault_locations.dart';
import '../domain/vault_storage.dart';
import 'local_vault_storage.dart';

/// [VaultLocations] for local folders. App vaults live under [vaultsHome],
/// which is `<app documents>/Plumo` (ADR-007).
class LocalVaultLocations implements VaultLocations {
  LocalVaultLocations(this.vaultsHome);

  final String vaultsHome;

  String _rootPath(VaultLocation location) => switch (location) {
    AppVaultLocation(:final String folderName) => p.join(
      vaultsHome,
      folderName,
    ),
    ExternalVaultLocation(:final String rootPath) => rootPath,
  };

  @override
  Future<AppVaultLocation> createAppFolder(String folderName) async {
    await Directory(vaultsHome).create(recursive: true);
    final Directory folder = Directory(p.join(vaultsHome, folderName));
    // Folder names are compared the way the filesystem does, so on Windows
    // "notes" and "Notes" collide here rather than later.
    if (await FileSystemEntity.type(folder.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw VaultFolderTaken(folderName);
    }
    await folder.create();
    return AppVaultLocation(folderName);
  }

  @override
  VaultStorage storageFor(VaultLocation location) =>
      LocalVaultStorage(_rootPath(location));

  @override
  bool overlaps(VaultLocation a, VaultLocation b) {
    final String first = p.canonicalize(_rootPath(a));
    final String second = p.canonicalize(_rootPath(b));
    return first == second ||
        p.isWithin(first, second) ||
        p.isWithin(second, first);
  }

  @override
  String describe(VaultLocation location) => _rootPath(location);

  @override
  String defaultName(ExternalVaultLocation location) {
    final String name = p.basename(p.normalize(location.rootPath));
    return name.isEmpty ? location.rootPath : name;
  }
}
