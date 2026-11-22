// M5 slice 7: SyncRepository over each candidate, for ADR-015's layout: a
// Git directory that is bare on disk, with the vault attached as the
// working tree in memory.

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:git2dart_binaries/git2dart_binaries.dart' hide Libgit2;
import 'package:git_dart/git_dart.dart' as gd;
import 'package:path/path.dart' as p;

import 'sync_recovery.dart';

/// libgit2's GIT_EMODIFIED: the reference was not at the expected value.
const int _gitEModified = -15;

class Git2dartSyncRepo implements SyncRepository {
  Git2dartSyncRepo({required String gitDir, required this.workTree})
    : _repo = g2.Repository.open(gitDir)..setWorkdir(path: workTree);

  final String workTree;
  final g2.Repository _repo;

  @override
  String get name => 'git2dart';

  @override
  String? refTarget(String ref) {
    try {
      return g2.Reference.lookup(repo: _repo, name: ref).target.sha;
    } on Object {
      return null;
    }
  }

  @override
  void stage(Set<String> paths) {
    final g2.Index index = _repo.index;
    for (final String path in paths) {
      if (File(p.joinAll(<String>[workTree, ...path.split('/')]))
          .existsSync()) {
        index.add(path);
      } else if (index.find(path)) {
        index.remove(path);
      }
    }
    index.write();
  }

  @override
  void resetIndex(Set<String> paths, String commit) => _repo.resetDefault(
    oid: g2.Oid.fromSHA(_repo, commit),
    pathspec: paths.toList(),
  );

  @override
  String createCommit({
    required List<String> parents,
    required String message,
    required String anchorRef,
  }) {
    final g2.Signature who = g2.Signature.create(
      name: 'Plumo Spike',
      email: 'spike@example.invalid',
    );
    return g2.Commit.create(
      repo: _repo,
      updateRef: anchorRef,
      author: who,
      committer: who,
      message: message,
      tree: g2.Tree.lookup(repo: _repo, oid: _repo.index.writeTree()),
      parents: <g2.Commit>[
        for (final String id in parents)
          g2.Commit.lookup(repo: _repo, oid: g2.Oid.fromSHA(_repo, id)),
      ],
    ).sha;
  }

  @override
  bool advanceRef(
    String ref, {
    required String expected,
    required String next,
  }) {
    // git_reference_create_matching: atomic compare-and-swap in libgit2.
    return using((Arena arena) {
      final Pointer<Pointer<git_reference>> out =
          arena<Pointer<git_reference>>();
      final int error = libgit2Runtime.bindings.git_reference_create_matching(
        out,
        // ignore: invalid_use_of_internal_member
        _repo.pointer,
        ref.toNativeUtf8(allocator: arena).cast(),
        // ignore: invalid_use_of_internal_member
        g2.Oid.fromSHA(_repo, next).pointer,
        1,
        // ignore: invalid_use_of_internal_member
        g2.Oid.fromSHA(_repo, expected).pointer,
        'sync'.toNativeUtf8(allocator: arena).cast(),
      );
      if (error == 0) {
        libgit2Runtime.bindings.git_reference_free(out.value);
        return true;
      }
      if (error == _gitEModified) {
        return false;
      }
      throw StateError('libgit2 error $error moving $ref');
    });
  }

  @override
  void deleteRef(String ref) {
    try {
      g2.Reference.delete(repo: _repo, name: ref);
    } on Object {
      // Already gone: deleting is idempotent.
    }
  }

  @override
  void close() => _repo.free();
}

class GitDartSyncRepo implements SyncRepository {
  GitDartSyncRepo({required String gitDir, required String workTree})
    : _repo = gd.Repository.at(gitDir, workTree: workTree)
        ..hooks = gd.HookRunner.none;

  final gd.Repository _repo;

  @override
  String get name => 'git_dart';

  @override
  String? refTarget(String ref) => _repo.refs.resolve(ref)?.hex;

  @override
  void stage(Set<String> paths) {
    for (final String path in paths) {
      _repo.stage(path);
    }
  }

  @override
  void resetIndex(Set<String> paths, String commit) {
    // git_dart's unstage restores HEAD's entry; HEAD is the branch, which
    // recovery has checked is still at [commit].
    if (_repo.headId?.hex != commit) {
      throw StateError('HEAD is not at the sync start');
    }
    for (final String path in paths) {
      _repo.unstage(path);
    }
  }

  @override
  String createCommit({
    required List<String> parents,
    required String message,
    required String anchorRef,
  }) {
    final gd.ObjectId id = _repo.commitTree(
      tree: _repo.writeTreeFromIndex(),
      message: message,
      author: gd.Identity(
        name: 'Plumo Spike',
        email: 'spike@example.invalid',
        seconds: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        timezone: '+0000',
      ),
      parents: <gd.ObjectId>[
        for (final String x in parents) gd.ObjectId.fromHex(x),
      ],
      updateHead: false,
    );
    _repo.refs.write(anchorRef, id);
    return id.hex;
  }

  @override
  bool advanceRef(
    String ref, {
    required String expected,
    required String next,
  }) {
    try {
      _repo.refs.compareAndSwap(
        ref,
        expected: gd.ObjectId.fromHex(expected),
        to: gd.ObjectId.fromHex(next),
        reflogMessage: 'sync',
      );
      return true;
    } on gd.RefRaceException {
      return false;
    }
  }

  @override
  void deleteRef(String ref) => _repo.refs.delete(ref);

  @override
  void close() => _repo.close();
}
