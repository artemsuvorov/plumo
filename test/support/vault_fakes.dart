import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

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

/// A vault folder held in memory, for widget tests where real file I/O
/// cannot run. It follows the main rules of the real adapter (missing
/// parents, existing targets, non-empty folders) but not filesystem details
/// such as case-insensitivity or links; those are covered by the storage
/// contract and by service tests on real folders.
class FakeVaultStorage implements VaultStorage {
  final Map<VaultPath, Uint8List> files = <VaultPath, Uint8List>{};
  final Set<VaultPath> folders = <VaultPath>{};
  bool available = true;

  /// When set, every write, move, and delete fails with this.
  StorageFailure? failMutations;

  /// When set, each file write waits for this before it does anything, so
  /// a test can act while a save is running.
  Completer<void>? writeGate;

  /// Number of file writes that succeeded.
  int writeCount = 0;

  /// When each file was last written. A move keeps it, as a rename does on
  /// a real filesystem. Every write gets a later time than the one before.
  final Map<VaultPath, DateTime> modifiedTimes = <VaultPath, DateTime>{};
  int _clock = 0;

  DateTime _tick() => DateTime(2026).add(Duration(seconds: ++_clock));

  /// Adds a file and any missing parent folders.
  void addFile(String path, [String text = '']) {
    final VaultPath file = VaultPath.parse(path);
    _addParents(file);
    files[file] = Uint8List.fromList(utf8.encode(text));
    modifiedTimes[file] = _tick();
  }

  /// Adds a folder and any missing parent folders.
  void addFolder(String path) {
    final VaultPath folder = VaultPath.parse(path);
    _addParents(folder);
    folders.add(folder);
  }

  /// The text of a file, or null when it does not exist.
  String? textOf(String path) {
    final Uint8List? bytes = files[VaultPath.parse(path)];
    return bytes == null ? null : utf8.decode(bytes);
  }

  void _addParents(VaultPath path) {
    for (VaultPath p = path.parent; !p.isRoot; p = p.parent) {
      folders.add(p);
    }
  }

  bool _isFolder(VaultPath path) => path.isRoot || folders.contains(path);

  bool _exists(VaultPath path) => _isFolder(path) || files.containsKey(path);

  void _requireFolder(VaultPath path) {
    if (!_isFolder(path)) {
      throw files.containsKey(path)
          ? WrongEntryKind(path, VaultEntryKind.directory)
          : EntryNotFound(path);
    }
  }

  void _beforeMutation() {
    if (!available) {
      throw const VaultUnavailable();
    }
    final StorageFailure? failure = failMutations;
    if (failure != null) {
      throw failure;
    }
  }

  VaultEntry _entry(VaultPath path) {
    final Uint8List? bytes = files[path];
    return VaultEntry(
      path: path,
      kind: bytes == null ? VaultEntryKind.directory : VaultEntryKind.file,
      size: bytes?.length ?? 0,
      modified: modifiedTimes[path] ?? DateTime(2026),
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
    _requireFolder(directory);
    return <VaultEntry>[
      for (final VaultPath path in <VaultPath>[...folders, ...files.keys])
        if (path.parent == directory) _entry(path),
    ];
  }

  @override
  Future<VaultEntry?> stat(VaultPath path) async {
    await checkAccess();
    return _exists(path) ? _entry(path) : null;
  }

  @override
  Future<Uint8List> readBytes(VaultPath file) async {
    await checkAccess();
    final Uint8List? bytes = files[file];
    if (bytes == null) {
      throw _isFolder(file)
          ? WrongEntryKind(file, VaultEntryKind.file)
          : EntryNotFound(file);
    }
    return bytes;
  }

  @override
  Future<String> readText(VaultPath file) async {
    try {
      return utf8.decode(await readBytes(file));
    } on FormatException {
      throw InvalidTextEncoding(file);
    }
  }

  @override
  Future<void> writeBytes(
    VaultPath file,
    List<int> bytes, {
    bool overwrite = true,
  }) async {
    await writeGate?.future;
    _beforeMutation();
    _requireFolder(file.parent);
    if (_isFolder(file)) {
      throw WrongEntryKind(file, VaultEntryKind.file);
    }
    if (!overwrite && files.containsKey(file)) {
      throw EntryAlreadyExists(file);
    }
    files[file] = Uint8List.fromList(bytes);
    modifiedTimes[file] = _tick();
    writeCount++;
  }

  @override
  Future<void> writeText(VaultPath file, String text, {bool overwrite = true}) {
    return writeBytes(file, utf8.encode(text), overwrite: overwrite);
  }

  @override
  Future<void> createDirectory(VaultPath directory) async {
    _beforeMutation();
    _requireFolder(directory.parent);
    if (_exists(directory)) {
      throw EntryAlreadyExists(directory);
    }
    folders.add(directory);
  }

  @override
  Future<void> move(VaultPath from, VaultPath to) async {
    _beforeMutation();
    if (!_exists(from) || from.isRoot) {
      throw EntryNotFound(from);
    }
    _requireFolder(to.parent);
    if (to.isWithin(from) && to != from) {
      throw InvalidOperation(from, 'a folder cannot move into itself');
    }
    if (_exists(to) && to != from) {
      throw EntryAlreadyExists(to);
    }
    VaultPath moved(VaultPath path) => VaultPath.parse(
      <String>[
        ...to.segments,
        ...path.segments.sublist(from.segments.length),
      ].join('/'),
    );
    final Map<VaultPath, Uint8List> movedFiles = <VaultPath, Uint8List>{
      for (final MapEntry<VaultPath, Uint8List> file in files.entries)
        if (file.key.isWithin(from)) moved(file.key): file.value,
    };
    final Set<VaultPath> movedFolders = <VaultPath>{
      for (final VaultPath folder in folders)
        if (folder.isWithin(from)) moved(folder),
    };
    final Map<VaultPath, DateTime> movedTimes = <VaultPath, DateTime>{
      for (final MapEntry<VaultPath, DateTime> time in modifiedTimes.entries)
        if (time.key.isWithin(from)) moved(time.key): time.value,
    };
    modifiedTimes
      ..removeWhere((VaultPath path, _) => path.isWithin(from))
      ..addAll(movedTimes);
    files.removeWhere((VaultPath path, _) => path.isWithin(from));
    folders.removeWhere((VaultPath path) => path.isWithin(from));
    files.addAll(movedFiles);
    folders.addAll(movedFolders);
  }

  @override
  Future<void> delete(VaultPath path, {bool recursive = false}) async {
    _beforeMutation();
    if (!_exists(path) || path.isRoot) {
      throw EntryNotFound(path);
    }
    final bool hasChildren = <VaultPath>[
      ...folders,
      ...files.keys,
    ].any((VaultPath other) => other != path && other.isWithin(path));
    if (hasChildren && !recursive) {
      throw DirectoryNotEmpty(path);
    }
    files.removeWhere((VaultPath other, _) => other.isWithin(path));
    folders.removeWhere((VaultPath other) => other.isWithin(path));
    modifiedTimes.removeWhere((VaultPath other, _) => other.isWithin(path));
  }
}

/// Locations backed by [FakeVaultStorage]s, keyed by folder name or path.
class FakeVaultLocations implements VaultLocations {
  final Map<String, FakeVaultStorage> folders = <String, FakeVaultStorage>{};

  /// Whether a file manager is there; what it was asked to show.
  bool fileManager = true;
  final List<String> revealed = <String>[];
  RevealFailed? revealFailure;

  @override
  String describeEntry(VaultLocation location, VaultPath path) =>
      path.isRoot ? describe(location) : '${describe(location)}/$path';

  @override
  bool get canReveal => fileManager;

  @override
  Future<void> reveal(VaultLocation location, VaultPath path) async {
    if (revealFailure case final RevealFailed failure) {
      throw failure;
    }
    revealed.add(describeEntry(location, path));
  }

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
  Future<bool> appFolderExists(String folderName) async =>
      folders.containsKey(_key(AppVaultLocation(folderName)));

  @override
  Future<List<String>> appFolderNames() async => <String>[
    for (final String key in folders.keys)
      if (key.startsWith('app:')) key.substring('app:'.length),
  ]..sort();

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
