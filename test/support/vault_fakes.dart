import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_locations.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_registry.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

/// In-memory registry. Set [unreadable] to simulate a corrupt file.
class InMemoryVaultRegistry implements VaultRegistry {
  List<Vault> saved = <Vault>[];
  bool unreadable = false;

  @override
  Future<List<Vault>> load() async {
    if (unreadable) {
      throw const RegistryUnreadable('corrupt for test');
    }
    return List<Vault>.of(saved);
  }

  @override
  Future<void> save(List<Vault> vaults) async {
    saved = List<Vault>.of(vaults);
  }
}

/// A vault folder held in memory: just enough for listing in widget tests.
class FakeVaultStorage implements VaultStorage {
  final List<VaultEntry> entries = <VaultEntry>[];
  bool available = true;

  void addFile(String path) => _add(path, VaultEntryKind.file);
  void addFolder(String path) => _add(path, VaultEntryKind.directory);

  void _add(String path, VaultEntryKind kind) {
    entries.add(
      VaultEntry(
        path: VaultPath.parse(path),
        kind: kind,
        size: 0,
        modified: DateTime(2026),
      ),
    );
  }

  @override
  Future<void> checkAccess() async {
    if (!available) {
      throw const VaultUnavailable();
    }
  }

  @override
  Future<List<VaultEntry>> list(VaultPath directory) async {
    await checkAccess();
    return entries.where((VaultEntry e) => e.path.parent == directory).toList();
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Locations backed by [FakeVaultStorage]s, keyed by folder name or path.
class FakeVaultLocations implements VaultLocations {
  final Map<String, FakeVaultStorage> folders = <String, FakeVaultStorage>{};

  static String _key(VaultLocation location) => switch (location) {
    AppVaultLocation(:final String folderName) => 'app:$folderName',
    ExternalVaultLocation(:final String rootPath) => 'ext:$rootPath',
  };

  FakeVaultStorage folder(VaultLocation location) =>
      folders.putIfAbsent(_key(location), FakeVaultStorage.new);

  @override
  Future<AppVaultLocation> createAppFolder(String folderName) async {
    final AppVaultLocation location = AppVaultLocation(folderName);
    if (folders.containsKey(_key(location))) {
      throw VaultFolderTaken(folderName);
    }
    folder(location);
    return location;
  }

  @override
  VaultStorage storageFor(VaultLocation location) => folder(location);

  @override
  bool overlaps(VaultLocation a, VaultLocation b) => _key(a) == _key(b);

  @override
  String describe(VaultLocation location) => switch (location) {
    AppVaultLocation(:final String folderName) => 'Plumo/$folderName',
    ExternalVaultLocation(:final String rootPath) => rootPath,
  };

  @override
  String defaultName(ExternalVaultLocation location) =>
      location.rootPath.split('/').last;
}

/// A [VaultService] over the fakes above.
({
  VaultService service,
  InMemoryVaultRegistry registry,
  FakeVaultLocations locations,
})
fakeVaultService() {
  final InMemoryVaultRegistry registry = InMemoryVaultRegistry();
  final FakeVaultLocations locations = FakeVaultLocations();
  return (
    service: VaultService(registry: registry, locations: locations),
    registry: registry,
    locations: locations,
  );
}
