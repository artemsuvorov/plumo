import '../../search/application/note_catalog.dart';
import '../../vaults/domain/vault_change.dart';
import '../../vaults/domain/vault_path.dart';
import '../domain/backlink.dart';
import '../domain/search_hit.dart';
import '../domain/tag_summary.dart';
import 'vault_indexer.dart';

/// One vault's index as the app uses it, from the UI isolate. The work
/// happens elsewhere (ADR-012: a background isolate owns the database);
/// this hands it changes and asks it questions.
///
/// As a [NoteCatalog] it answers from the index and, while the index
/// cannot answer (still opening, rebuilding after damage), by walking the
/// folders, so the app keeps working without it.
abstract interface class VaultIndex implements NoteCatalog {
  /// Passes on a change the app made; returns at once.
  void notify(VaultChange change);

  /// The links that lead to [note] (ADR-011, section 7), or null while the
  /// index cannot answer (opening, rebuilding, or dirty). Never found by
  /// scanning the files; ask again when [busyChanges] reports idle.
  Future<List<Backlink>?> backlinks(VaultPath note);

  /// Full-text search over titles and text (ADR-012), or null while the
  /// index cannot answer. Never answered by scanning the files; ask again
  /// when [busyChanges] reports idle.
  Future<List<SearchHit>?> search(String query);

  /// The vault's tags with their labels and note counts (ADR-019, section
  /// 10), or null while the index cannot answer.
  Future<List<TagSummary>?> tags();

  /// The notes with [tag] or a tag nested below it, matched by `nameKey`,
  /// or null while the index cannot answer.
  Future<List<VaultPath>?> notesWithTag(String tag);

  /// Whether the index is updating; [busyChanges] reports changes.
  bool get busy;
  Stream<bool> get busyChanges;

  /// Compares the index with the files (quick: by size and time; full: by
  /// content), as after the app was in the background.
  Future<void> reconcile({required bool full});

  /// Empties the index and indexes every note again.
  Future<void> rebuild();

  /// How long each of the index's steps took last.
  Future<IndexTimings> timings();

  /// Completes when the index has caught up with everything so far.
  Future<void> idle();

  Future<void> close();
}
