import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/vault.dart';
import '../domain/vault_locations.dart';
import '../domain/vault_path.dart';
import '../domain/vault_storage.dart';
import 'local_vault_storage.dart';

/// [VaultLocations] for local folders. App vaults live under [vaultsHome],
/// which is `<app documents>/Plumo` (ADR-007).
///
/// [fileManager] shows a path selected in the system's file manager; the
/// composition root passes one only where the platform has one (Windows
/// Explorer).
class LocalVaultLocations implements VaultLocations {
  LocalVaultLocations(this.vaultsHome, {this.fileManager});

  final String vaultsHome;
  final Future<void> Function(String path)? fileManager;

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
  Future<bool> appFolderExists(String folderName) async =>
      await FileSystemEntity.type(
        p.join(vaultsHome, folderName),
        followLinks: false,
      ) ==
      FileSystemEntityType.directory;

  @override
  Future<List<String>> appFolderNames() async {
    final Directory home = Directory(vaultsHome);
    if (!await home.exists()) {
      return const <String>[];
    }
    return <String>[
      await for (final FileSystemEntity e in home.list(followLinks: false))
        if (e is Directory) p.basename(e.path),
    ]..sort();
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
  String describeEntry(VaultLocation location, VaultPath path) => path.isRoot
      ? _rootPath(location)
      : p.joinAll(<String>[_rootPath(location), ...path.segments]);

  @override
  bool get canReveal => fileManager != null;

  @override
  Future<void> reveal(VaultLocation location, VaultPath path) async {
    final Future<void> Function(String path)? show = fileManager;
    if (show == null) {
      throw const RevealFailed('There is no file manager to show it in.');
    }
    final String target = describeEntry(location, path);
    if (await FileSystemEntity.type(target, followLinks: false) ==
        FileSystemEntityType.notFound) {
      throw const RevealFailed('It is no longer there.');
    }
    try {
      await show(target);
    } on ProcessException catch (error) {
      throw RevealFailed('The file manager could not be started. ($error)');
    }
  }

  @override
  String defaultName(ExternalVaultLocation location) {
    final String name = p.basename(p.normalize(location.rootPath));
    return name.isEmpty ? location.rootPath : name;
  }
}
