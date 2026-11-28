/// Devices bound to one local bare remote, the way M6's tests create
/// bindings (M6, decision 1: no user-facing setup). Each device has its own
/// vault folder, binding store, and Git directories, as two installations
/// would.
library;

import 'dart:io';

import 'package:git2dart/git2dart.dart' as g2;
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/data/git/git_sync_backends.dart';
import 'package:plumo/features/sync/data/git/git_vault_repository.dart';
import 'package:plumo/features/sync/data/json_sync_bindings.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

final class SyncDevice {
  SyncDevice._(this.name, this.folder, this.vault, this.bindings, this.backends)
    : storage = SerializedVaultStorage(LocalVaultStorage(folder));

  final String name;

  /// The vault folder.
  final String folder;
  final Vault vault;
  final SerializedVaultStorage storage;
  final JsonSyncBindings bindings;
  final GitSyncBackends backends;

  SyncEnabler get enabler =>
      SyncEnabler(bindings: bindings, backends: backends);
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
    return SyncDevice._(
      name,
      folder,
      vault,
      bindings,
      GitSyncBackends(bindings, folderOf: (_) => folder),
    );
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
