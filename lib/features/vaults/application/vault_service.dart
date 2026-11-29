import 'dart:math';

import '../../../core/serial_task_queue.dart';
import '../domain/vault.dart';
import '../domain/vault_locations.dart';
import '../domain/vault_path.dart';
import '../domain/vault_registry.dart';
import '../domain/vault_storage.dart';
import 'serialized_vault_storage.dart';

/// A registered vault and whether its folder can be reached right now.
final class VaultSummary {
  const VaultSummary({
    required this.vault,
    required this.available,
    required this.locationLabel,
  });

  final Vault vault;
  final bool available;
  final String locationLabel;
}

/// A vault action the user asked for that cannot be done as requested.
final class VaultActionRejected implements Exception {
  const VaultActionRejected(this.message);

  final String message;

  @override
  String toString() => 'VaultActionRejected: $message';
}

/// Registers, lists, and opens vaults.
///
/// Registry changes are serialized. Each vault gets exactly one
/// [SerializedVaultStorage], so all writes to a vault share one queue.
class VaultService {
  VaultService({
    required this._registry,
    required this._locations,
    this._random,
    this._forgetAppData,
    this._removalBlocker,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// Deletes what the app keeps about a vault outside it (its index and
  /// saved layout) when the vault is removed.
  final Future<void> Function(VaultId vault)? _forgetAppData;

  /// Why a vault cannot be removed now, or null when it can: the app may
  /// keep the only copy of some of its notes' contents (ADR-013).
  final Future<String?> Function(VaultId vault)? _removalBlocker;

  final VaultRegistry _registry;
  final VaultLocations _locations;
  final Random? _random;
  final DateTime Function() _now;
  final SerialTaskQueue _registryChanges = SerialTaskQueue();
  final Map<VaultId, SerializedVaultStorage> _opened =
      <VaultId, SerializedVaultStorage>{};

  /// All registered vaults with their availability: recently opened ones
  /// first (latest at the top), then never-opened ones in registration
  /// order.
  ///
  /// Throws [RegistryUnreadable].
  Future<List<VaultSummary>> listVaults() async {
    final List<Vault> vaults = _recentFirst(await _registry.load());
    return <VaultSummary>[
      for (final Vault vault in vaults)
        VaultSummary(
          vault: vault,
          available: await _isAvailable(vault),
          locationLabel: _locations.describe(vault.location),
        ),
    ];
  }

  /// The full system location of [path] in [vault], for "Copy path".
  String describeEntry(Vault vault, VaultPath path) =>
      _locations.describeEntry(vault.location, path);

  /// Whether entries can be shown in the system's file manager.
  bool get canReveal => _locations.canReveal;

  /// Shows [path] of [vault] selected in the system's file manager.
  ///
  /// Throws [VaultActionRejected] with what went wrong.
  Future<void> reveal(Vault vault, VaultPath path) async {
    try {
      await _locations.reveal(vault.location, path);
    } on RevealFailed catch (error) {
      throw VaultActionRejected(
        'Could not show "${path.isRoot ? vault.name : path.name}" in the '
        'file manager. ${error.message}',
      );
    }
  }

  /// Creates a new, empty vault folder named [name] under the vaults home and
  /// registers it.
  Future<Vault> createVault(String name) {
    return _registryChanges.run(() async {
      final String trimmed = name.trim();
      final String? problem = VaultPath.segmentProblem(trimmed);
      if (problem != null) {
        throw VaultActionRejected('The name $problem.');
      }
      final List<Vault> vaults = await _registry.load();
      final AppVaultLocation location;
      try {
        location = await _locations.createAppFolder(trimmed);
      } on VaultFolderTaken {
        throw VaultActionRejected('A vault folder named "$trimmed" exists.');
      }
      final Vault vault = Vault(
        id: VaultId.generate(_random),
        name: trimmed,
        location: location,
      );
      await _registry.save(<Vault>[...vaults, vault]);
      return vault;
    });
  }

  /// The storage of the folder called [name] under the vaults home when it
  /// exists and no vault in the list uses it, such as a vault removed from
  /// Plumo, whose files stay (owner, 2026-11-30); otherwise null.
  Future<VaultStorage?> unlistedAppFolder(String name) async {
    final String trimmed = name.trim();
    if (VaultPath.segmentProblem(trimmed) != null ||
        !await _locations.appFolderExists(trimmed)) {
      return null;
    }
    final AppVaultLocation location = AppVaultLocation(trimmed);
    for (final Vault v in await _registry.load()) {
      if (_locations.overlaps(v.location, location)) {
        return null;
      }
    }
    return _locations.storageFor(location);
  }

  /// The folders under the vaults home that no vault in the list uses.
  Future<List<String>> unlistedAppFolders() async {
    final List<Vault> vaults = await _registry.load();
    return <String>[
      for (final String name in await _locations.appFolderNames())
        if (!vaults.any(
          (Vault v) => _locations.overlaps(v.location, AppVaultLocation(name)),
        ))
          name,
    ];
  }

  /// Puts the existing folder called [name] under the vaults home back in
  /// the list, as it is: nothing in it is created, changed, or removed.
  Future<Vault> registerAppFolder(String name) {
    return _registryChanges.run(() async {
      final String trimmed = name.trim();
      final String? problem = VaultPath.segmentProblem(trimmed);
      if (problem != null) {
        throw VaultActionRejected('The name $problem.');
      }
      if (!await _locations.appFolderExists(trimmed)) {
        throw VaultActionRejected('There is no folder named "$trimmed".');
      }
      final AppVaultLocation location = AppVaultLocation(trimmed);
      final List<Vault> vaults = await _registry.load();
      for (final Vault existing in vaults) {
        if (_locations.overlaps(existing.location, location)) {
          throw VaultActionRejected(
            'The folder "$trimmed" is already the vault "${existing.name}".',
          );
        }
      }
      final Vault vault = Vault(
        id: VaultId.generate(_random),
        name: trimmed,
        location: location,
      );
      await _registry.save(<Vault>[...vaults, vault]);
      return vault;
    });
  }

  /// Registers an existing folder as a vault. Its files are not changed.
  Future<Vault> addExistingFolder(String rootPath) {
    return _registryChanges.run(() async {
      final ExternalVaultLocation location = ExternalVaultLocation(rootPath);
      final List<Vault> vaults = await _registry.load();
      for (final Vault existing in vaults) {
        if (_locations.overlaps(existing.location, location)) {
          throw VaultActionRejected(
            'This folder is, contains, or is inside the vault '
            '"${existing.name}".',
          );
        }
      }
      try {
        await _locations.storageFor(location).checkAccess();
      } on VaultUnavailable {
        throw const VaultActionRejected('The folder cannot be read.');
      }
      final Vault vault = Vault(
        id: VaultId.generate(_random),
        name: _locations.defaultName(location),
        location: location,
      );
      await _registry.save(<Vault>[...vaults, vault]);
      return vault;
    });
  }

  /// Forgets a vault and deletes what the app kept about it (its index and
  /// saved layout). Its folder and notes stay where they are.
  ///
  /// The vault is forgotten even if its app data cannot be deleted; then
  /// this throws [VaultActionRejected] saying so, and the data is deleted
  /// on a later start.
  Future<void> removeVault(VaultId id) async {
    final String? blocked = await _removalBlocker?.call(id);
    if (blocked != null) {
      throw VaultActionRejected(blocked);
    }
    await _registryChanges.run(() async {
      final List<Vault> vaults = await _registry.load();
      await _registry.save(<Vault>[
        for (final Vault vault in vaults)
          if (vault.id != id) vault,
      ]);
      _opened.remove(id);
    });
    try {
      await _forgetAppData?.call(id);
    } on Exception {
      throw const VaultActionRejected(
        'The vault was removed, but some of the app\'s data about it could '
        'not be deleted yet. It is deleted the next time Plumo starts.',
      );
    }
  }

  /// The registered vault with [id], or null.
  Future<Vault?> vaultWithId(VaultId id) async =>
      (await _registry.load()).where((Vault v) => v.id == id).firstOrNull;

  /// The storage of a registered vault, after confirming it is reachable.
  ///
  /// Throws [VaultUnavailable] if the folder is missing or unreadable, and
  /// [VaultActionRejected] if the vault is not registered.
  Future<SerializedVaultStorage> openVault(VaultId id) async {
    final List<Vault> vaults = await _registry.load();
    final Vault? vault = vaults.where((Vault v) => v.id == id).firstOrNull;
    if (vault == null) {
      throw const VaultActionRejected('This vault is no longer registered.');
    }
    final SerializedVaultStorage storage = _opened.putIfAbsent(
      id,
      () => SerializedVaultStorage(_locations.storageFor(vault.location)),
    );
    await storage.checkAccess();
    await _recordOpened(id);
    return storage;
  }

  /// The one serialized storage of a registered [vault], the same that
  /// [openVault] hands out, without checking access or recording the
  /// opening: for sync's identity checks (ADR-015), whose writes must queue
  /// with the app's own.
  SerializedVaultStorage storageOf(Vault vault) => _opened.putIfAbsent(
    vault.id,
    () => SerializedVaultStorage(_locations.storageFor(vault.location)),
  );

  /// Remembers that the vault was opened now, for the recent-first order.
  Future<void> _recordOpened(VaultId id) {
    return _registryChanges.run(() async {
      try {
        final List<Vault> vaults = await _registry.load();
        final DateTime now = _now();
        await _registry.save(<Vault>[
          for (final Vault vault in vaults)
            if (vault.id == id) vault.openedAt(now) else vault,
        ]);
      } on Exception {
        // Deliberately not reported: the order of the vault list is a
        // convenience, and failing to store it must not stop the user from
        // opening a vault they can otherwise read.
      }
    });
  }

  static List<Vault> _recentFirst(List<Vault> vaults) {
    final List<Vault> opened =
        vaults.where((Vault v) => v.lastOpened != null).toList()
          ..sort((Vault a, Vault b) => b.lastOpened!.compareTo(a.lastOpened!));
    return <Vault>[
      ...opened,
      ...vaults.where((Vault v) => v.lastOpened == null),
    ];
  }

  Future<bool> _isAvailable(Vault vault) async {
    try {
      await _locations.storageFor(vault.location).checkAccess();
      return true;
    } on StorageFailure {
      return false;
    }
  }
}
