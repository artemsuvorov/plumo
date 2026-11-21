import '../../search/application/note_catalog.dart' as catalog;
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import 'link_update_plan.dart';

/// Reads a whole vault for link updates after a rename or move (ADR-011,
/// section 8): its notes as its folders list them, never the index, and
/// every note's current contents. In the app this runs on a background
/// isolate, so a large vault does not hold up the UI.
abstract interface class VaultScanner {
  /// Every note of the vault, as its folders list them now. Throws
  /// [StorageFailure] when a folder cannot be listed.
  Future<List<VaultPath>> listNotes();

  /// Reads and plans each of [notes], in order (see [NotePlanner]).
  Future<List<Object?>> planNotes(
    List<VaultPath> notes,
    NewTargetOf newTargetOf,
  );
}

/// Makes the [VaultScanner] of the vault whose folder is [rootPath].
typedef VaultScannerFactory = VaultScanner Function(String rootPath);

/// A [VaultScanner] on the calling isolate, over [storage]. For tests,
/// and for storage that is not a folder on this device.
final class InProcessVaultScanner implements VaultScanner {
  const InProcessVaultScanner(this._storage);

  final VaultStorage _storage;

  @override
  Future<List<VaultPath>> listNotes() => catalog.listNotes(_storage);

  @override
  Future<List<Object?>> planNotes(
    List<VaultPath> notes,
    NewTargetOf newTargetOf,
  ) async => <Object?>[
    for (final VaultPath note in notes)
      await planNoteIn(_storage, note, newTargetOf),
  ];
}
