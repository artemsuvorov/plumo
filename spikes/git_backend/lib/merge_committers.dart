// M5 slice 6: MergeCommitter over each candidate. Stages only the paths
// Plumo touched, from the bytes on disk, and commits with both parents.
// Neither calls a checkout.

import 'dart:io';

import 'package:git2dart/git2dart.dart' as g2;
import 'package:git_dart/git_dart.dart' as gd;
import 'package:path/path.dart' as p;

import 'merge_inputs.dart';
import 'sync_apply.dart';

class Git2dartCommitter implements MergeCommitter {
  Git2dartCommitter(this.dir) : _repo = g2.Repository.open(dir);

  final String dir;
  final g2.Repository _repo;

  @override
  String get name => 'git2dart';

  @override
  String commitMerge({
    required Set<String> touched,
    required Revision local,
    required Revision remote,
    required String message,
  }) {
    final g2.Index index = _repo.index;
    for (final String path in touched) {
      if (File(p.joinAll(<String>[dir, ...path.split('/')])).existsSync()) {
        index.add(path);
      } else if (index.find(path)) {
        index.remove(path);
      }
    }
    index.write();
    final g2.Oid tree = index.writeTree();
    final g2.Signature who = g2.Signature.create(
      name: 'Plumo Spike',
      email: 'spike@example.invalid',
    );
    g2.Commit.create(
      repo: _repo,
      updateRef: 'HEAD',
      author: who,
      committer: who,
      message: message,
      tree: g2.Tree.lookup(repo: _repo, oid: tree),
      parents: <g2.Commit>[
        g2.Commit.lookup(repo: _repo, oid: g2.Oid.fromSHA(_repo, local.id)),
        g2.Commit.lookup(repo: _repo, oid: g2.Oid.fromSHA(_repo, remote.id)),
      ],
    );
    return tree.sha;
  }

  @override
  void close() => _repo.free();
}

class GitDartCommitter implements MergeCommitter {
  GitDartCommitter(String dir)
    : _repo = gd.Repository.at(p.join(dir, '.git'), workTree: dir)
        ..hooks = gd.HookRunner.none;

  final gd.Repository _repo;

  @override
  String get name => 'git_dart';

  @override
  String commitMerge({
    required Set<String> touched,
    required Revision local,
    required Revision remote,
    required String message,
  }) {
    for (final String path in touched) {
      // Stages the file as it is on disk, or its deletion when it is gone.
      _repo.stage(path);
    }
    final gd.ObjectId tree = _repo.writeTreeFromIndex();
    _repo.commitTree(
      tree: tree,
      message: message,
      author: gd.Identity(
        name: 'Plumo Spike',
        email: 'spike@example.invalid',
        seconds: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        timezone: '+0000',
      ),
      parents: <gd.ObjectId>[
        gd.ObjectId.fromHex(local.id),
        gd.ObjectId.fromHex(remote.id),
      ],
    );
    return tree.hex;
  }

  @override
  void close() => _repo.close();
}
