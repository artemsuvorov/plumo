/// What the merge input needs from a sync provider's history (ADR-014,
/// section 1; doc 16, "Backend independence"). Provider-neutral: a
/// revision and a content ID are opaque strings, never Git objects.
library;

import 'dart:typed_data';

/// One revision of a vault's sync target.
final class Revision {
  const Revision(this.id, this.committedAt);

  /// Stable and opaque. Equal IDs are the same revision.
  final String id;

  /// When the revision says it was made, by the making device's clock. A
  /// hint for ordering at most, never a clock (doc 16).
  final DateTime committedAt;

  @override
  bool operator ==(Object other) => other is Revision && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'Revision(${id.length > 12 ? id.substring(0, 12) : id})';
}

enum TreeChangeKind { added, modified, deleted, renamed }

/// One path's change between two revisions, renames detected.
final class TreeChange {
  const TreeChange(
    this.kind, {
    this.oldPath,
    this.newPath,
    this.oldContent,
    this.newContent,
  });

  final TreeChangeKind kind;

  /// Vault-relative, with `/` separators; null for an addition.
  final String? oldPath;

  /// Vault-relative, with `/` separators; null for a deletion.
  final String? newPath;

  /// Content IDs, readable through [HistoryReader.content]; null where the
  /// path does not exist on that side.
  final String? oldContent;
  final String? newContent;

  @override
  bool operator ==(Object other) =>
      other is TreeChange &&
      other.kind == kind &&
      other.oldPath == oldPath &&
      other.newPath == newPath &&
      other.oldContent == oldContent &&
      other.newContent == newContent;

  @override
  int get hashCode =>
      Object.hash(kind, oldPath, newPath, oldContent, newContent);

  @override
  String toString() => switch (kind) {
    TreeChangeKind.added => 'A $newPath',
    TreeChangeKind.modified => 'M $newPath',
    TreeChangeKind.deleted => 'D $oldPath',
    TreeChangeKind.renamed => 'R $oldPath -> $newPath',
  };
}

/// One file of a revision.
final class TreeFile {
  const TreeFile(this.path, this.content);

  /// Vault-relative, with `/` separators.
  final String path;

  /// Its content ID, readable through [HistoryReader.content].
  final String content;

  @override
  bool operator ==(Object other) =>
      other is TreeFile && other.path == path && other.content == content;

  @override
  int get hashCode => Object.hash(path, content);

  @override
  String toString() => 'TreeFile($path)';
}

/// Read-only access to a vault's sync history.
abstract interface class HistoryReader {
  /// The revision [target] names now, or null when it names none.
  Future<Revision?> revisionOf(String target);

  /// The best common ancestor of [a] and [b], or null when they share no
  /// history (ADR-006: nothing is merged automatically then).
  Future<Revision?> mergeBase(Revision a, Revision b);

  /// What changed from [from] to [to], renames detected.
  Future<List<TreeChange>> diff(Revision from, Revision to);

  /// The exact bytes of the content [id].
  Future<Uint8List> content(String id);

  /// Every file [revision] records, sorted by path.
  Future<List<TreeFile>> filesOf(Revision revision);
}
