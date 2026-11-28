import '../../vaults/domain/vault_path.dart';
import '../domain/indexed_note.dart';
import '../domain/search_hit.dart';
import '../domain/tag_summary.dart';

/// The stored index cannot be used as it is: damaged, written by another
/// schema or derivation version, or not a database at all. Its files are
/// deleted and it is rebuilt from the notes (ADR-012, "Recovery").
final class IndexUnusable implements Exception {
  const IndexUnusable(this.reason);

  final String reason;

  @override
  String toString() => 'IndexUnusable: $reason';
}

/// What reconciliation compares with the files: size, time, and hash.
typedef StoredFileState = ({int size, int modified, String hash});

/// A stored wiki link, as backlinks show it.
typedef StoredLink = ({
  VaultPath source,
  int position,
  String target,
  String? heading,
  String? label,
  int? start,
  int? end,
  String context,
  int contextStart,
  int contextEnd,
});

/// A vault's stored index, as the indexer uses it. The SQLite store is the
/// one implementation; the port lets tests wrap it to make it fail.
///
/// Methods are synchronous and may throw; the indexer turns every failure
/// into a dirty index or a rebuild, never into a failed note write.
abstract interface class IndexStore {
  /// False while a rebuild has not finished, also after a crash in one.
  bool get complete;

  /// Empties the index for a rebuild; [complete] is false until
  /// [markComplete].
  void clear();
  void markComplete();

  void putAll(Iterable<IndexedNote> notes);
  void remove(VaultPath path);

  /// Removes every note at or below [path].
  void removeWithin(VaultPath path);

  /// Records a new size and time for a note whose content is unchanged.
  void touch(VaultPath path, {required int size, required int modified});

  Map<VaultPath, StoredFileState> fileStates();
  List<VaultPath> notes();

  /// Replaces the set of conflict copies, the files identity records name
  /// as copies (ADR-018, section 5). They stay indexed, for search, and
  /// are left out of [notes], [candidates], and link sources.
  void replaceConflictCopies(Set<VaultPath> copies);

  Set<VaultPath> conflictCopies();
  List<VaultPath> candidates(String target);

  /// The links whose target key may name [note], in source order by
  /// source path. Which of them lead to it is decided with [candidates].
  List<StoredLink> linksThatMayName(VaultPath note);
  List<SearchHit> search(String query, {int limit});

  /// Every tag by key, with its label and note count (ADR-019, section 10).
  List<TagSummary> tags();

  /// The notes with the tag whose key is [key], or one nested below it.
  List<VaultPath> notesWithTag(String key);

  /// Every stored fact in a canonical order, for comparing two indexes.
  String dump();

  /// What SQLite's own checks found, or null when they pass.
  String? integrityProblem();

  void close();
}
