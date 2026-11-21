import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../search/application/note_catalog.dart';
import '../../vaults/application/serialized_vault_storage.dart';
import '../../vaults/domain/vault.dart';
import '../application/vault_index.dart';
import 'isolate_vault_index.dart';

/// The indexes of the vaults the app has opened: one per vault, kept in
/// `indexes/<vault id>/` under app support storage, never inside a vault
/// (ADR-007, ADR-012).
final class VaultIndexes {
  VaultIndexes(this._root);

  final Directory _root;
  final Map<VaultId, Future<VaultIndex>> _open =
      <VaultId, Future<VaultIndex>>{};

  /// Where the index of [vault] is kept.
  Directory folderOf(VaultId vault) =>
      Directory(p.join(_root.path, vault.value));

  /// The index of [vault], whose files are at [rootPath], started the
  /// first time and fed every change [storage] reports afterwards.
  Future<VaultIndex> open(
    VaultId vault,
    String rootPath,
    SerializedVaultStorage storage,
  ) {
    return _open.putIfAbsent(vault, () async {
      final VaultIndex index = await IsolateVaultIndex.start(
        rootPath: rootPath,
        folder: folderOf(vault),
        fallback: WalkingNoteCatalog(storage),
      );
      storage.changes.listen(index.notify);
      return index;
    });
  }

  /// Compares every open index with its files by size and time, as after
  /// the app comes back from the background.
  Future<void> reconcileAll() async {
    for (final Future<VaultIndex> index in _open.values) {
      unawaited((await index).reconcile(full: false));
    }
  }

  /// Completes once every open index has caught up with its vault, for
  /// measurements that should not include indexing.
  Future<void> idleAll() async {
    for (final Future<VaultIndex> index in _open.values.toList()) {
      await (await index).idle();
    }
  }

  /// Closes every open index, as when the app stops.
  Future<void> closeAll() async {
    final List<Future<VaultIndex>> open = _open.values.toList();
    _open.clear();
    for (final Future<VaultIndex> index in open) {
      await (await index).close();
    }
  }

  /// Closes the index of [vault] and deletes its data, for a vault being
  /// removed. Throws [FileSystemException] if the data cannot be deleted.
  Future<void> forget(VaultId vault) async {
    final Future<VaultIndex>? open = _open.remove(vault);
    if (open != null) {
      await (await open).close();
    }
    final Directory folder = folderOf(vault);
    if (folder.existsSync()) {
      folder.deleteSync(recursive: true);
    }
  }

  /// Deletes the index data of vaults that are not in [known], left behind
  /// when the app stopped between removing a vault and deleting its data.
  /// Best effort.
  void sweep(Set<VaultId> known) {
    if (!_root.existsSync()) {
      return;
    }
    final Set<String> keep = <String>{for (final VaultId id in known) id.value};
    for (final FileSystemEntity entry in _root.listSync()) {
      if (entry is Directory && !keep.contains(p.basename(entry.path))) {
        try {
          entry.deleteSync(recursive: true);
        } on FileSystemException {
          // Tried again on the next start.
        }
      }
    }
  }
}
