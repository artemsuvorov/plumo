// M5 slice 5: the backend side of the MergeEngine input contract
// (docs/16-conflict-resolution.md), as a prototype.
//
// A backend answers three questions through [HistoryReader]: the common
// base of two revisions, what changed between two revisions (renames
// detected), and the bytes of a blob. From those, [buildMergeInput] derives,
// per note, what each side did since the base and which case that is. It
// applies no merge rule: deciding a merged result is the MergeEngine's job.
//
// Spike code: names and shapes are proposals for the MergeEngine contract,
// not Plumo's API.

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// One revision as the merge needs it: a stable ID and the committer time,
/// which a later ordering policy may use as a hint, never as a clock.
final class Revision {
  const Revision(this.id, this.committerTime);
  final String id;
  final DateTime committerTime;
  @override
  String toString() => id.substring(0, 8);
}

enum ChangeOp { added, modified, deleted, renamed }

/// One entry of a tree diff, renames detected.
final class TreeChange {
  const TreeChange(
    this.op, {
    this.oldPath,
    this.newPath,
    this.oldBlob,
    this.newBlob,
  });
  final ChangeOp op;
  final String? oldPath;
  final String? newPath;
  final String? oldBlob;
  final String? newBlob;

  /// As `git diff --name-status` prints it, for comparison with real Git.
  String get nameStatus => switch (op) {
    ChangeOp.added => 'A $newPath',
    ChangeOp.modified => 'M $newPath',
    ChangeOp.deleted => 'D $oldPath',
    ChangeOp.renamed => 'R $oldPath -> $newPath',
  };
  @override
  String toString() => nameStatus;
}

abstract interface class HistoryReader {
  String get name;

  /// The commit `HEAD` and [ref] point to, or null.
  Revision? revision(String ref);

  /// The best common ancestor of [a] and [b], or null when they share no
  /// history.
  Revision? mergeBase(Revision a, Revision b);

  /// Changes from [from] to [to], renames detected.
  List<TreeChange> diff(Revision from, Revision to);

  Uint8List blob(String id);
}

/// What one side did to one note since the base.
final class SideChange {
  const SideChange(this.op, this.path, this.blob);

  /// Null: the side left it unchanged.
  final ChangeOp? op;

  /// Where the note is on this side afterwards; null when deleted.
  final String? path;

  /// Its content on this side afterwards; null when deleted.
  final String? blob;

  static const SideChange unchanged = SideChange(null, null, null);

  bool get isUnchanged => op == null;

  @override
  String toString() =>
      isUnchanged ? 'unchanged' : '${op!.name} ${path ?? ''}'.trim();
}

/// The cases a backend can tell apart without merging anything.
enum MergeCase {
  /// Only this device changed the note.
  localOnly,

  /// Only the other device changed it.
  remoteOnly,

  /// Both made the same change: same result path and content, or both
  /// deleted it.
  identical,

  /// Both modified it in place, differently: the MergeEngine's three-way
  /// case.
  bothModified,

  /// One side deleted it, the other edited or renamed it.
  deleteVsEdit,

  /// One side renamed it, the other edited it in place.
  renameVsEdit,

  /// Both renamed it, to different paths.
  renameVsRename,

  /// Both added a note at the same path, with different content; or one
  /// added at a path the other renamed into.
  addVsAdd,

  /// No common base: nothing may be merged automatically (ADR-006).
  noBase,
}

final class FileInput {
  FileInput({
    required this.basePath,
    required this.baseBlob,
    required this.local,
    required this.remote,
    required this.kind,
    required this.conflictId,
  });

  /// The note in the base; null when it did not exist there.
  final String? basePath;
  final String? baseBlob;
  final SideChange local;
  final SideChange remote;
  final MergeCase kind;

  /// Deterministic and symmetric (section "Deterministic, symmetric conflict
  /// ID" of the M5 plan); null for cases that need no resolution.
  final String? conflictId;

  bool get needsResolution =>
      kind != MergeCase.localOnly &&
      kind != MergeCase.remoteOnly &&
      kind != MergeCase.identical;

  @override
  String toString() =>
      '${kind.name}: base ${basePath ?? '-'} | local $local | remote $remote';
}

final class MergeInput {
  MergeInput({
    required this.base,
    required this.local,
    required this.remote,
    required this.files,
  });

  /// Null when the two sides share no history.
  final Revision? base;
  final Revision local;
  final Revision remote;
  final List<FileInput> files;

  /// Neither side contains the other: a push would be refused as
  /// non-fast-forward, and an integration is needed.
  bool get diverged =>
      base != null && base!.id != local.id && base!.id != remote.id;
}

/// Builds the input for integrating [remote] into [local] on one device.
MergeInput buildMergeInput({
  required HistoryReader reader,
  required String vaultId,
  required Revision local,
  required Revision remote,
}) {
  final Revision? base = reader.mergeBase(local, remote);
  if (base == null) {
    // ADR-006: without a base, divergent content is never auto-merged.
    // Every path that differs between the two sides is reported as is.
    final List<FileInput> files = <FileInput>[
      for (final TreeChange c in reader.diff(local, remote))
        FileInput(
          basePath: null,
          baseBlob: null,
          local: SideChange(null, c.oldPath, c.oldBlob),
          remote: SideChange(c.op, c.newPath, c.newBlob),
          kind: MergeCase.noBase,
          conflictId: null,
        ),
    ];
    return MergeInput(base: null, local: local, remote: remote, files: files);
  }
  final List<TreeChange> l = reader.diff(base, local);
  final List<TreeChange> r = reader.diff(base, remote);

  // Changes to notes that existed in the base, keyed by their base path;
  // additions keyed by their new path.
  Map<String, TreeChange> byBase(List<TreeChange> cs) => <String, TreeChange>{
    for (final TreeChange c in cs)
      if (c.op != ChangeOp.added) c.oldPath!: c,
  };
  Map<String, TreeChange> added(List<TreeChange> cs) => <String, TreeChange>{
    for (final TreeChange c in cs)
      if (c.op == ChangeOp.added) c.newPath!: c,
  };
  final Map<String, TreeChange> lb = byBase(l), rb = byBase(r);
  final Map<String, TreeChange> la = added(l), ra = added(r);

  SideChange side(TreeChange? c) =>
      c == null ? SideChange.unchanged : SideChange(c.op, c.newPath, c.newBlob);

  final List<FileInput> files = <FileInput>[];
  for (final String path in <String>{...lb.keys, ...rb.keys}.toList()..sort()) {
    final TreeChange? lc = lb[path], rc = rb[path];
    final String? baseBlob = (lc ?? rc)!.oldBlob;
    final SideChange ls = side(lc), rs = side(rc);
    final MergeCase kind = _classify(ls, rs);
    files.add(
      FileInput(
        basePath: path,
        baseBlob: baseBlob,
        local: ls,
        remote: rs,
        kind: kind,
        conflictId: _conflictId(vaultId, path, baseBlob, ls, rs, kind),
      ),
    );
  }
  // Additions: both at one path, or one at a path the other renamed into.
  Set<String> renamedTo(List<TreeChange> cs) => <String>{
    for (final TreeChange c in cs)
      if (c.op == ChangeOp.renamed) c.newPath!,
  };
  final Set<String> lTo = renamedTo(l), rTo = renamedTo(r);
  for (final String path in <String>{...la.keys, ...ra.keys}.toList()..sort()) {
    final TreeChange? lc = la[path], rc = ra[path];
    final SideChange ls = side(lc), rs = side(rc);
    MergeCase kind;
    if (lc != null && rc != null) {
      kind = lc.newBlob == rc.newBlob
          ? MergeCase.identical
          : MergeCase.addVsAdd;
    } else if ((lc != null && rTo.contains(path)) ||
        (rc != null && lTo.contains(path))) {
      kind = MergeCase.addVsAdd;
    } else {
      kind = lc != null ? MergeCase.localOnly : MergeCase.remoteOnly;
    }
    files.add(
      FileInput(
        basePath: null,
        baseBlob: null,
        local: ls,
        remote: rs,
        kind: kind,
        conflictId: _conflictId(vaultId, null, null, ls, rs, kind),
      ),
    );
  }
  return MergeInput(base: base, local: local, remote: remote, files: files);
}

MergeCase _classify(SideChange l, SideChange r) {
  if (l.isUnchanged) {
    return MergeCase.remoteOnly;
  }
  if (r.isUnchanged) {
    return MergeCase.localOnly;
  }
  if (l.op == ChangeOp.deleted && r.op == ChangeOp.deleted) {
    return MergeCase.identical;
  }
  if (l.op == ChangeOp.deleted || r.op == ChangeOp.deleted) {
    return MergeCase.deleteVsEdit;
  }
  if (l.path == r.path && l.blob == r.blob) {
    return MergeCase.identical;
  }
  final bool lr = l.op == ChangeOp.renamed, rr = r.op == ChangeOp.renamed;
  if (lr && rr) {
    return l.path == r.path ? MergeCase.bothModified : MergeCase.renameVsRename;
  }
  if (lr || rr) {
    return MergeCase.renameVsEdit;
  }
  return MergeCase.bothModified;
}

/// The canonical conflict descriptor, hashed: the vault, the base path and
/// content, and both sides' operations, result paths, and contents, the
/// two sides sorted so that "local" and "remote" do not matter (owner,
/// 2026-11-21 and 2026-11-22).
String? _conflictId(
  String vaultId,
  String? basePath,
  String? baseBlob,
  SideChange l,
  SideChange r,
  MergeCase kind,
) {
  if (kind == MergeCase.localOnly ||
      kind == MergeCase.remoteOnly ||
      kind == MergeCase.identical) {
    return null;
  }
  List<String> sideOf(SideChange s) => <String>[
    s.op?.name ?? 'unchanged',
    s.path ?? '-',
    s.blob ?? '-',
  ];
  final List<List<String>> sides = <List<String>>[sideOf(l), sideOf(r)]
    ..sort(
      (List<String> a, List<String> b) =>
          a.join('\u0000').compareTo(b.join('\u0000')),
    );
  final String descriptor = jsonEncode(<String, Object?>{
    'v': 1,
    'vault': vaultId,
    'base': <String?>[basePath, baseBlob],
    'sides': sides,
  });
  return sha256.convert(utf8.encode(descriptor)).toString();
}
