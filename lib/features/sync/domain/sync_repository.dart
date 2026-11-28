/// The provider operations a sync step uses to record and advance a
/// vault's history (doc 18, "Provider-independent model"). With Git, the
/// adapter in `data/git/` implements them; nothing here names Git.
library;

import 'history.dart';

/// How a path in the vault differs from what the target records.
enum WorkingChangeKind {
  /// Not recorded yet.
  added,
  modified,
  deleted,
}

/// One path that differs between the vault and its target.
final class WorkingChange {
  const WorkingChange(this.kind, this.path);

  final WorkingChangeKind kind;

  /// Vault-relative, with `/` separators.
  final String path;

  @override
  bool operator ==(Object other) =>
      other is WorkingChange && other.kind == kind && other.path == path;

  @override
  int get hashCode => Object.hash(kind, path);

  @override
  String toString() => '${kind.name} $path';
}

abstract interface class SyncRepository {
  /// The revision [target] names now, or null when it names none.
  Future<Revision?> revisionOf(String target);

  /// Every path of the vault folder that differs from [target]'s revision:
  /// new, changed, or missing. Reads only; records nothing.
  Future<List<WorkingChange>> changes();

  /// Records exactly the bytes now on disk at [paths] (a path missing on
  /// disk is recorded as deleted) as a new revision with [parents], and
  /// keeps it reachable under [anchor] until [dropAnchor]. A stale
  /// [anchor] from an earlier attempt is dropped first.
  Future<Revision> prepareResult({
    required Set<String> paths,
    required List<Revision> parents,
    required String anchor,
    required String message,
  });

  /// Moves [target] from [expected] to [next], only if it is still at
  /// [expected]: true when moved, false when [target] had moved on. With
  /// [expected] null, [target] must not exist yet.
  Future<bool> advance(
    String target, {
    required Revision? expected,
    required Revision next,
  });

  /// Forgets what was prepared for [paths], back to [revision], without
  /// reading the disk.
  Future<void> discardPrepared(Set<String> paths, Revision revision);

  /// Releases [anchor]. Nothing happens when it does not exist.
  Future<void> dropAnchor(String anchor);
}
