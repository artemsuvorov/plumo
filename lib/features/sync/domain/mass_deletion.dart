/// The mass-deletion guard (ADR-015, section 3; owner, 2026-11-22): a sync
/// that would record the deletion of more than half of the tracked notes
/// stops and asks, whatever the cause and whatever the vault's size.
library;

/// What a guarded change would delete, for the confirmation's preview.
final class MassDeletion {
  const MassDeletion({required this.deleted, required this.tracked});

  /// The notes it would delete, sorted.
  final List<String> deleted;

  /// How many notes the history tracks now.
  final int tracked;

  @override
  String toString() => 'MassDeletion(${deleted.length} of $tracked)';
}

/// Whether a note counts for the guard: a Markdown note, not `.plumo/`
/// metadata, which is never what a user sees as their notes.
bool isGuardedNote(String path) =>
    !path.startsWith('.plumo/') && path.toLowerCase().endsWith('.md');

/// The guard's verdict: null when the change may go ahead, otherwise what
/// needs the user's explicit confirmation. [tracked] are the notes the
/// history records now; [deleted] those the change would remove.
MassDeletion? massDeletionOf({
  required Iterable<String> tracked,
  required Iterable<String> deleted,
}) {
  final Set<String> notes = <String>{...tracked.where(isGuardedNote)};
  final List<String> gone = <String>[
    for (final String path in deleted.toSet())
      if (notes.contains(path)) path,
  ]..sort();
  if (gone.length * 2 > notes.length) {
    return MassDeletion(deleted: gone, tracked: notes.length);
  }
  return null;
}
