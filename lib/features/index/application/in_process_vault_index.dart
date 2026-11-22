import '../../search/application/note_catalog.dart';
import '../../vaults/domain/vault_change.dart';
import '../../vaults/domain/vault_path.dart';
import '../domain/backlink.dart';
import '../domain/search_hit.dart';
import '../domain/tag_summary.dart';
import 'vault_index.dart';
import 'vault_indexer.dart';

/// A [VaultIndex] that runs its indexer in the calling isolate. The app
/// uses the isolate one; this serves tests, which then exercise the real
/// indexer and store without an isolate in between.
final class InProcessVaultIndex implements VaultIndex {
  InProcessVaultIndex(this.indexer, {required this.fallback});

  final VaultIndexer indexer;

  /// Answers [notes] while the index cannot.
  final NoteCatalog fallback;

  @override
  void notify(VaultChange change) => indexer.notify(change);

  @override
  Future<List<VaultPath>> notes() async =>
      indexer.notes() ?? await fallback.notes();

  @override
  Future<List<Backlink>?> backlinks(VaultPath note) async =>
      indexer.backlinks(note);

  @override
  Future<List<SearchHit>?> search(String query) async => indexer.search(query);

  @override
  Future<List<TagSummary>?> tags() async => indexer.tags();

  @override
  Future<List<VaultPath>?> notesWithTag(String tag) async =>
      indexer.notesWithTag(tag);

  @override
  bool get busy => indexer.busy;

  @override
  Stream<bool> get busyChanges => indexer.busyChanges;

  @override
  Future<void> reconcile({required bool full}) => indexer.reconcile(full: full);

  @override
  Future<void> rebuild() => indexer.rebuild();

  @override
  Future<IndexTimings> timings() async => indexer.timings;

  @override
  Future<void> idle() => indexer.idle();

  @override
  Future<void> close() => indexer.close();
}
