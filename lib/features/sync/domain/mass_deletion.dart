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
///
/// [moved] are deleted notes whose content the change keeps at another
/// path ([movedNotes]): a rename loses nothing, so it is not counted.
MassDeletion? massDeletionOf({
  required Iterable<String> tracked,
  required Iterable<String> deleted,
  Set<String> moved = const <String>{},
}) {
  final Set<String> notes = <String>{...tracked.where(isGuardedNote)};
  final List<String> gone = <String>[
    for (final String path in deleted.toSet())
      if (notes.contains(path) && !moved.contains(path)) path,
  ]..sort();
  if (gone.length * 2 > notes.length) {
    return MassDeletion(deleted: gone, tracked: notes.length);
  }
  return null;
}

/// The deleted notes that are genuine renames (F8, owner, 2026-11-29): each
/// one's exact content, by [deleted]'s digests, reappears at one added note
/// of [added], matched one to one, so that two identical notes deleted with
/// one copy added count as one rename and one loss. Content that merely
/// resembles is never a rename. Paths that are not guarded notes on both
/// sides are ignored.
Set<String> movedNotes({
  required Map<String, String> deleted,
  required Map<String, String> added,
}) {
  final Map<String, int> free = <String, int>{};
  for (final MapEntry<String, String> e in added.entries) {
    if (isGuardedNote(e.key)) {
      free[e.value] = (free[e.value] ?? 0) + 1;
    }
  }
  final Set<String> moved = <String>{};
  for (final String path in deleted.keys.toList()..sort()) {
    final String digest = deleted[path]!;
    final int left = free[digest] ?? 0;
    if (isGuardedNote(path) && left > 0) {
      free[digest] = left - 1;
      moved.add(path);
    }
  }
  return moved;
}
