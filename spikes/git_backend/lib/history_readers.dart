// M5 slice 5: HistoryReader over each candidate. Read-only: nothing here
// changes a repository.

import 'dart:typed_data';

import 'package:git2dart/git2dart.dart' as g2;
import 'package:git_dart/git_dart.dart' as gd;
import 'package:path/path.dart' as p;

import 'merge_inputs.dart';

class Git2dartHistory implements HistoryReader {
  Git2dartHistory(String dir) : _repo = g2.Repository.open(dir);

  final g2.Repository _repo;

  @override
  String get name => 'git2dart';

  Revision _rev(g2.Commit c) => Revision(
    c.oid.sha,
    DateTime.fromMillisecondsSinceEpoch(c.time * 1000, isUtc: true),
  );

  @override
  Revision? revision(String ref) {
    try {
      return _rev(g2.RevParse.single(repo: _repo, spec: ref) as g2.Commit);
    } on Object {
      return null;
    }
  }

  @override
  Revision? mergeBase(Revision a, Revision b) {
    try {
      final g2.Oid base = g2.Merge.base(
        _repo,
        g2.Oid.fromSHA(_repo, a.id),
        g2.Oid.fromSHA(_repo, b.id),
      );
      return _rev(g2.Commit.lookup(repo: _repo, oid: base));
    } on Object {
      return null;
    }
  }

  @override
  List<TreeChange> diff(Revision from, Revision to) {
    final g2.Tree a = g2.Commit.lookup(
      repo: _repo,
      oid: g2.Oid.fromSHA(_repo, from.id),
    ).tree;
    final g2.Tree b = g2.Commit.lookup(
      repo: _repo,
      oid: g2.Oid.fromSHA(_repo, to.id),
    ).tree;
    final g2.Diff d = g2.Diff.treeToTree(repo: _repo, oldTree: a, newTree: b)
      ..findSimilar(flags: <g2.GitDiffFind>{g2.GitDiffFind.renames});
    final List<TreeChange> out = <TreeChange>[];
    for (final g2.DiffDelta x in d.deltas) {
      final String oldId = x.oldFile.oid.sha, newId = x.newFile.oid.sha;
      switch (x.status) {
        case g2.GitDelta.added:
          out.add(
            TreeChange(ChangeOp.added, newPath: x.newFile.path, newBlob: newId),
          );
        case g2.GitDelta.deleted:
          out.add(
            TreeChange(
              ChangeOp.deleted,
              oldPath: x.oldFile.path,
              oldBlob: oldId,
            ),
          );
        case g2.GitDelta.renamed:
          out.add(
            TreeChange(
              ChangeOp.renamed,
              oldPath: x.oldFile.path,
              newPath: x.newFile.path,
              oldBlob: oldId,
              newBlob: newId,
            ),
          );
        default:
          out.add(
            TreeChange(
              ChangeOp.modified,
              oldPath: x.oldFile.path,
              newPath: x.newFile.path,
              oldBlob: oldId,
              newBlob: newId,
            ),
          );
      }
    }
    return out;
  }

  @override
  Uint8List blob(String id) =>
      g2.Blob.lookup(repo: _repo, oid: g2.Oid.fromSHA(_repo, id)).contentBytes;

  void close() => _repo.free();
}

class GitDartHistory implements HistoryReader {
  GitDartHistory(String dir)
    : _repo = gd.Repository.at(p.join(dir, '.git'), workTree: dir)
        ..hooks = gd.HookRunner.none;

  /// Opens a Git directory directly, such as ADR-015's bare one.
  GitDartHistory.at(String gitDir)
    : _repo = gd.Repository.at(gitDir)..hooks = gd.HookRunner.none;

  final gd.Repository _repo;

  @override
  String get name => 'git_dart';

  Revision _rev(gd.ObjectId id) {
    final gd.Commit c = _repo.objects.readTyped<gd.Commit>(id);
    return Revision(
      id.hex,
      DateTime.fromMillisecondsSinceEpoch(
        c.committer.seconds * 1000,
        isUtc: true,
      ),
    );
  }

  @override
  Revision? revision(String ref) {
    final gd.ObjectId? id = _repo.resolve(ref);
    return id == null ? null : _rev(id);
  }

  @override
  Revision? mergeBase(Revision a, Revision b) {
    final List<gd.ObjectId> bases = gd.mergeBases(
      _repo,
      gd.ObjectId.fromHex(a.id),
      gd.ObjectId.fromHex(b.id),
    );
    return bases.isEmpty ? null : _rev(bases.first);
  }

  @override
  List<TreeChange> diff(Revision from, Revision to) => <TreeChange>[
    for (final gd.DiffEntry e in _repo.diff(
      gd.ObjectId.fromHex(from.id),
      gd.ObjectId.fromHex(to.id),
    ))
      TreeChange(
        switch (e.kind) {
          gd.ChangeKind.added => ChangeOp.added,
          gd.ChangeKind.deleted => ChangeOp.deleted,
          gd.ChangeKind.renamed => ChangeOp.renamed,
          _ => ChangeOp.modified,
        },
        oldPath: e.oldPath,
        newPath: e.newPath,
        oldBlob: e.oldId?.hex,
        newBlob: e.newId?.hex,
      ),
  ];

  @override
  Uint8List blob(String id) =>
      _repo.objects.readTyped<gd.Blob>(gd.ObjectId.fromHex(id)).content;

  void close() => _repo.close();
}
