import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/write_gate.dart';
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
  bool _closedForMove = false;

  /// Closes every index (each checkpoints its database) and opens none
  /// again: no indexing, reconciliation, or sweep runs after it, for a
  /// data-root move (ADR-016). Safe to call more than once.
  Future<void> closeForMove() async {
    _closedForMove = true;
    await closeAll();
  }

  /// What is wrong with the index files in [folder], by vault folder, or
  /// an empty map. Reads only the first bytes of each database: anything
  /// odd means the index is rebuilt, never that data is lost.
  static Future<Map<String, String>> problemsIn(Directory folder) async {
    final Map<String, String> problems = <String, String>{};
    if (!await folder.exists()) {
      return problems;
    }
    await for (final FileSystemEntity vault in folder.list()) {
      if (vault is! Directory) {
        continue;
      }
      final String name = p.basename(vault.path);
      final File database = File(p.join(vault.path, 'index.sqlite'));
      final File log = File('${database.path}-wal');
      try {
        if (!await database.exists()) {
          continue; // Built again when the vault opens.
        }
        final RandomAccessFile handle = await database.open();
        final List<int> header;
        try {
          header = await handle.read(16);
        } finally {
          await handle.close();
        }
        if (String.fromCharCodes(header) != 'SQLite format 3\u{0}') {
          problems[name] = 'not an SQLite database';
        } else if (await log.exists() && await log.length() > 0) {
          problems[name] = 'its write-ahead log was not checkpointed';
        }
      } on FileSystemException catch (error) {
        problems[name] = error.message;
      }
    }
    return problems;
  }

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
    if (_closedForMove) {
      return Future<VaultIndex>.error(const StoreClosedForMove());
    }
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
    if (_closedForMove) {
      return;
    }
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
    if (_closedForMove) {
      throw const StoreClosedForMove();
    }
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
    if (_closedForMove || !_root.existsSync()) {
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
