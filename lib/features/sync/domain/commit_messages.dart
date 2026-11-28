/// The fixed messages of the revisions Plumo records (M6, decision 2).
/// They carry no user or device identifier.
abstract final class CommitMessages {
  /// The first revision of a vault's history.
  static const String enableSync = 'Plumo: enable sync';

  /// This device's own changes, and a sync step's result.
  static const String sync = 'Plumo: sync';

  /// A conflict resolution: the first 12 hex digits of its conflict ID.
  static String resolveConflict(String conflictId) {
    if (!RegExp(r'^[0-9a-f]{12,}$').hasMatch(conflictId)) {
      throw ArgumentError.value(conflictId, 'conflictId', 'not a conflict ID');
    }
    return 'Plumo: resolve conflict ${conflictId.substring(0, 12)}';
  }
}
