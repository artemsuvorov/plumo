import '../../links/application/link_update_journals.dart';
import '../../notes/application/note_service.dart';
import '../../vaults/domain/vault_path.dart';
import '../domain/sync_hooks.dart';
import 'editor_merge.dart';

/// The sync step's hooks over one vault's own state (doc 18, "Offers,
/// journals, and the report"): its link-update journals (ADR-013), its
/// relocation offers (ADR-011, section 8), and its open notes.
final class NoteSyncHooks implements SyncHooks {
  NoteSyncHooks({
    required this.notes,
    required this.journals,
    required this.vault,
  });

  final NoteService notes;

  /// Null where the app keeps no journals; then nothing blocks.
  final LinkUpdateJournals? journals;

  /// The registry ID the journals are kept under.
  final String vault;

  @override
  Future<String?> blocker() async {
    final LinkUpdateJournals? store = journals;
    if (store == null) {
      return null;
    }
    try {
      final List<StoredJournal> found = await store.list(vault);
      if (found.isEmpty) {
        return null;
      }
      return found.any((StoredJournal j) => j is UnreadableJournal)
          ? 'A link update could not be read. Open it and dismiss it '
                'before syncing.'
          : 'A link update is not finished. Finish or undo it before '
                'syncing.';
    } on Object catch (error) {
      // Fails safe: when it cannot tell, it blocks.
      return 'The link updates could not be read ($error).';
    }
  }

  @override
  Future<void> saveOpenNotes() => notes.saveOpenNotes();

  @override
  Future<void> filesChanged(List<String> paths) => notes.checkOpenNotes(
    paths.map(VaultPath.parse),
    merge: mergeUnsavedWithSync,
  );

  @override
  Future<Map<String, String>> pendingOffers() => notes.pendingLinkOffers();

  @override
  Future<Map<String, String>> recountOffers() => notes.recountLinkOffers();
}
