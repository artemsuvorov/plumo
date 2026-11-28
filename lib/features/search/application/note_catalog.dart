import '../../sync/application/conflict_state.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../../vaults/domain/visible_entries.dart';

/// Every note of a vault, found by walking its folders: the notes the tree
/// shows (Markdown files, hidden entries left out), in no particular order.
///
/// Derived on demand from the files and never stored: the fallback when
/// the index cannot answer. Throws [StorageFailure] if a folder cannot be
/// listed.
Future<List<VaultPath>> listNotes(VaultStorage storage) async {
  final List<VaultPath> notes = <VaultPath>[];
  // Conflict copies are never offered as notes (ADR-018, section 6).
  final Set<VaultPath> copies = (await readConflictState(storage)).copies;
  final List<VaultPath> folders = <VaultPath>[VaultPath.root];
  while (folders.isNotEmpty) {
    final VaultPath folder = folders.removeLast();
    for (final VaultEntry entry in visibleEntries(await storage.list(folder))) {
      if (entry.isDirectory) {
        folders.add(entry.path);
      } else if (!copies.contains(entry.path)) {
        notes.add(entry.path);
      }
    }
  }
  return notes;
}

/// Where the app gets the list of a vault's notes: the index when there is
/// one, walking the folders otherwise. Both give the notes the tree shows.
abstract interface class NoteCatalog {
  /// Every note of the vault. Throws [StorageFailure] if the folders
  /// cannot be read.
  Future<List<VaultPath>> notes();
}

/// The notes found by walking the folders each time ([listNotes]).
final class WalkingNoteCatalog implements NoteCatalog {
  const WalkingNoteCatalog(this._storage);

  final VaultStorage _storage;

  @override
  Future<List<VaultPath>> notes() => listNotes(_storage);
}
