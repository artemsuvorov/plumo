/// Devices bound to one local bare remote, the way M6's tests create
/// bindings (M6, decision 1: no user-facing setup). Each device has its own
/// vault folder, binding store, and Git directories, as two installations
/// would.
library;

import 'dart:io';

import 'package:git2dart/git2dart.dart' as g2;
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/application/sync_safety.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/data/json_sync_records.dart';
import 'package:plumo/features/sync/domain/remote_access.dart';
import 'package:plumo/features/sync/domain/sync_hooks.dart';
import 'package:plumo/features/sync/data/git/git_sync_backends.dart';
import 'package:plumo/features/sync/data/git/git_vault_repository.dart';
import 'package:plumo/features/sync/data/json_sync_bindings.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

final class SyncDevice implements VaultLocator {
  SyncDevice._(this.name, this.folder, this.vault, this.bindings, this.folders)
    : storage = SerializedVaultStorage(LocalVaultStorage(folder)) {
    folders[vault.id] = folder;
    _storages[vault.id] = storage;
  }

  final String name;

  /// The vault folder.
  final String folder;
  final Vault vault;
  final SerializedVaultStorage storage;
  final JsonSyncBindings bindings;

  /// This device's registry: vault to folder.
  final Map<VaultId, String> folders;
  final Map<VaultId, SerializedVaultStorage> _storages =
      <VaultId, SerializedVaultStorage>{};
  int _registered = 0;

  late final GitSyncBackends backends = GitSyncBackends(
    bindings,
    folderOf: (VaultId v) => folders[v]!,
  );

  SyncEnabler get enabler =>
      SyncEnabler(bindings: bindings, backends: backends);

  SyncSafety get safety =>
      SyncSafety(vaults: this, bindings: bindings, backends: backends);

  /// The device's sync records, beside its bindings.
  late final JsonSyncRecords records = JsonSyncRecords(bindings.folder);

  /// Plumo's state as the step sees it; tests change it.
  final FakeSyncHooks hooks = FakeSyncHooks();

  /// A sync step for this device's vault, failing at [fail] if given.
  SyncStep step({FailurePoint? fail, RemoteAccess? access}) => SyncStep(
    bindings: bindings,
    records: records,
    backends: backends,
    safety: safety,
    storage: storage,
    hooks: hooks,
    fail: fail ?? (_) {},
    access: access ?? const LocalRemoteAccess(),
  );

  /// Registers another folder as a vault of this device, as adding a copied
  /// or moved folder does.
  VaultId register(String folder) {
    final VaultId id = VaultId('${name}x${++_registered}'.padLeft(32, '0'));
    folders[id] = folder;
    _storages[id] = SerializedVaultStorage(LocalVaultStorage(folder));
    return id;
  }

  /// Removes [vault] from this device's registry.
  void unregister(VaultId vault) {
    folders.remove(vault);
    _storages.remove(vault);
  }

  SerializedVaultStorage storageOfVault(VaultId vault) => _storages[vault]!;

  @override
  Future<List<VaultId>> vaults() async => folders.keys.toList();

  @override
  VaultStorage? storageOf(VaultId vault) => _storages[vault];
}

final class SyncFixture {
  SyncFixture(this.root) : remote = p.join(root, 'remote.git') {
    g2.Repository.initBasic(path: remote, bare: true).free();
  }

  /// A folder holding every device and the remote.
  final String root;

  /// The local bare remote, by path.
  final String remote;

  int _devices = 0;

  /// A new device with an empty vault folder named [name].
  SyncDevice device(String name) {
    final String base = p.join(root, 'device-$name');
    final String folder = p.join(base, 'Vault');
    Directory(folder).createSync(recursive: true);
    final Vault vault = Vault(
      id: VaultId('${++_devices}'.padLeft(32, '0')),
      name: name,
      location: ExternalVaultLocation(folder),
    );
    final JsonSyncBindings bindings = JsonSyncBindings(
      Directory(p.join(base, 'data', 'sync')),
    );
    return SyncDevice._(name, folder, vault, bindings, <VaultId, String>{});
  }

  /// The revision the remote's [target] names, or null.
  String? remoteTip(String target) {
    final g2.Repository r = g2.Repository.openBare(remote);
    try {
      final String ref = GitRefs.target(target);
      return r.references.contains(ref)
          ? g2.Reference.lookup(repo: r, name: ref).target.sha
          : null;
    } finally {
      r.free();
    }
  }
}

/// The step's view of link-update journals, offers, and open notes.
final class FakeSyncHooks implements SyncHooks {
  /// Why a link update blocks sync now, or null.
  String? blocking;

  /// Offers pending now, ID to how each stands.
  Map<String, String> offers = <String, String>{};

  int saves = 0;

  @override
  Future<String?> blocker() async => blocking;

  @override
  Future<Map<String, String>> pendingOffers() async =>
      Map<String, String>.of(offers);

  @override
  Future<Map<String, String>> recountOffers() async =>
      Map<String, String>.of(offers);

  /// Runs while the step saves open notes, before its fetch.
  void Function()? onSave;

  @override
  Future<void> saveOpenNotes() async {
    saves++;
    onSave?.call();
  }

  /// Every path sync reported as written, in order.
  final List<String> changed = <String>[];

  @override
  Future<void> filesChanged(List<String> paths) async => changed.addAll(paths);
}
