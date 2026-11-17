import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../../vaults/domain/visible_entries.dart';

/// Every note of a vault, found by walking its folders: the notes the tree
/// shows (Markdown files, hidden entries left out), in no particular order.
///
/// Derived on demand from the files and never stored; M4 replaces it with
/// an index. Throws [StorageFailure] if a folder cannot be listed.
Future<List<VaultPath>> listNotes(VaultStorage storage) async {
  final List<VaultPath> notes = <VaultPath>[];
  final List<VaultPath> folders = <VaultPath>[VaultPath.root];
  while (folders.isNotEmpty) {
    final VaultPath folder = folders.removeLast();
    for (final VaultEntry entry in visibleEntries(await storage.list(folder))) {
      if (entry.isDirectory) {
        folders.add(entry.path);
      } else {
        notes.add(entry.path);
      }
    }
  }
  return notes;
}
