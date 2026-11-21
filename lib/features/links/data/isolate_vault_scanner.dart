import 'dart:isolate';

import '../../search/application/note_catalog.dart' as catalog;
import '../../vaults/data/local_vault_storage.dart';
import '../../vaults/domain/vault_path.dart';
import '../application/link_update_plan.dart';
import '../application/vault_scanner.dart';

/// A [VaultScanner] that lists and reads the vault at [rootPath] on a
/// background isolate, with blocking reads as the index does: on Android
/// they were about a hundred times faster there (M4 slice 3), and they hold
/// up nothing but that isolate.
///
/// It only reads. Exclusivity is the caller's: the snapshot before a move
/// is taken while the move holds the vault's write queue, so no write of
/// the app can come in between.
final class IsolateVaultScanner implements VaultScanner {
  const IsolateVaultScanner(this.rootPath);

  final String rootPath;

  @override
  Future<List<VaultPath>> listNotes() {
    final String root = rootPath;
    return Isolate.run(
      () => catalog.listNotes(LocalVaultStorage(root, blocking: true)),
      debugName: 'relocation scan',
    );
  }

  @override
  Future<List<Object?>> planNotes(
    List<VaultPath> notes,
    NewTargetOf newTargetOf,
  ) {
    final String root = rootPath;
    return Isolate.run(() async {
      final LocalVaultStorage storage = LocalVaultStorage(root, blocking: true);
      return <Object?>[
        for (final VaultPath note in notes)
          await planNoteIn(storage, note, newTargetOf),
      ];
    }, debugName: 'relocation plan');
  }
}
