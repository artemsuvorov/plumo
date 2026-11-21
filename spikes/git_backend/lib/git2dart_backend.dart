// M5 slice 2: LocalGitBackend over git2dart 0.5.6 (libgit2 1.9.7).
//
// Status does not use git2dart's `Repository.status`, which in 0.5.6 passes
// status options with no flags (see `rawStatus` and the slice-2 section of
// docs/spikes/M5-git-backend.md). The spike calls libgit2's status API itself
// with explicit flags instead. This workaround lives only in the spike.

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:git2dart/git2dart.dart';
import 'package:git2dart_binaries/git2dart_binaries.dart' hide Libgit2;
import 'package:git2dart_binaries/git2dart_binaries.dart' as bin show Libgit2;

import 'local_backend.dart';

/// The flags the spike asks for: what `git status --porcelain -uall
/// --ignored=matching` reports, with staged renames detected.
final int spikeStatusFlags =
    git_status_opt_t.GIT_STATUS_OPT_INCLUDE_UNTRACKED.value |
    git_status_opt_t.GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS.value |
    git_status_opt_t.GIT_STATUS_OPT_INCLUDE_IGNORED.value |
    git_status_opt_t.GIT_STATUS_OPT_RECURSE_IGNORED_DIRS.value |
    git_status_opt_t.GIT_STATUS_OPT_RENAMES_HEAD_TO_INDEX.value;

/// How [rawStatus] passes options to `git_status_list_new`.
enum StatusOptionsMode {
  /// A null options pointer: libgit2 uses its documented defaults.
  nullPointer,

  /// Options from `git_status_options_init` with nothing changed, which is
  /// what git2dart 0.5.6 does.
  initializedOnly,

  /// Options from `git_status_options_init` with [spikeStatusFlags].
  explicitFlags,
}

/// One libgit2 status entry: its flags and the paths of its deltas.
final class RawStatusEntry {
  RawStatusEntry(this.flags, this.headToIndex, this.indexToWorkdir);

  final int flags;
  final ({String oldPath, String newPath})? headToIndex;
  final ({String oldPath, String newPath})? indexToWorkdir;
}

List<RawStatusEntry> rawStatus(Repository repo, StatusOptionsMode mode) {
  final bin.Libgit2 b = libgit2Runtime.bindings;
  return using((Arena arena) {
    final Pointer<Pointer<git_status_list>> out =
        arena<Pointer<git_status_list>>();
    Pointer<git_status_options> opts = nullptr;
    if (mode != StatusOptionsMode.nullPointer) {
      opts = arena<git_status_options>();
      _check(b.git_status_options_init(opts, GIT_STATUS_OPTIONS_VERSION));
      if (mode == StatusOptionsMode.explicitFlags) {
        opts.ref.flags = spikeStatusFlags;
      }
    }
    // The raw pointer is marked internal to git2dart; the spike needs it to
    // call libgit2's status API itself.
    // ignore: invalid_use_of_internal_member
    _check(b.git_status_list_new(out, repo.pointer, opts));
    final Pointer<git_status_list> list = out.value;
    try {
      final int count = b.git_status_list_entrycount(list);
      return <RawStatusEntry>[
        for (int i = 0; i < count; i++) _entry(b.git_status_byindex(list, i)),
      ];
    } finally {
      b.git_status_list_free(list);
    }
  });
}

RawStatusEntry _entry(Pointer<git_status_entry> e) {
  ({String oldPath, String newPath})? paths(Pointer<git_diff_delta> d) {
    if (d == nullptr) {
      return null;
    }
    return (
      oldPath: d.ref.old_file.path.cast<Utf8>().toDartString(),
      newPath: d.ref.new_file.path.cast<Utf8>().toDartString(),
    );
  }

  return RawStatusEntry(
    e.ref.statusAsInt,
    paths(e.ref.head_to_index),
    paths(e.ref.index_to_workdir),
  );
}

void _check(int error) {
  if (error < 0) {
    throw StateError('libgit2 error $error');
  }
}

// libgit2's git_status_t bits.
const int _indexNew = 1, _indexModified = 2, _indexDeleted = 4;
const int _indexRenamed = 8, _indexTypeChange = 16;
const int _wtNew = 128, _wtModified = 256, _wtDeleted = 512;
const int _wtTypeChange = 1024, _wtRenamed = 2048;
const int _ignored = 16384, _conflicted = 32768;

/// Porcelain v1 line for a libgit2 status entry.
StatusLine porcelainOf(RawStatusEntry e) {
  final int f = e.flags;
  final String path = e.headToIndex?.newPath ?? e.indexToWorkdir!.oldPath;
  if (f & _conflicted != 0) {
    return 'UU $path';
  }
  if (f & _ignored != 0) {
    return '!! $path';
  }
  final bool indexed =
      f &
          (_indexNew |
              _indexModified |
              _indexDeleted |
              _indexRenamed |
              _indexTypeChange) !=
      0;
  if (f & _wtNew != 0 && !indexed) {
    return '?? ${e.indexToWorkdir!.oldPath}';
  }
  final String x = f & _indexRenamed != 0
      ? 'R'
      : f & _indexNew != 0
      ? 'A'
      : f & _indexDeleted != 0
      ? 'D'
      : f & _indexModified != 0
      ? 'M'
      : f & _indexTypeChange != 0
      ? 'T'
      : ' ';
  final String y = f & _wtDeleted != 0
      ? 'D'
      : f & _wtModified != 0
      ? 'M'
      : f & _wtTypeChange != 0
      ? 'T'
      : f & _wtRenamed != 0
      ? 'R'
      : ' ';
  if (x == 'R') {
    return 'R$y ${e.headToIndex!.oldPath} -> ${e.headToIndex!.newPath}';
  }
  return '$x$y $path';
}

class Git2dartBackend implements LocalGitBackend {
  late Repository _repo;

  @override
  String get name => 'git2dart';

  @override
  bool get reportsIgnored => true;

  @override
  final Map<String, String?> configWrittenByInit = <String, String?>{};

  @override
  void init(String root, {required bool ignoreCase}) {
    _repo = Repository.init(path: root, initialHead: 'main');
    final Config local = _repo.config;
    for (final String key in fixtureConfig(ignoreCase: ignoreCase).keys) {
      configWrittenByInit[key] = _localValue(key);
    }
    fixtureConfig(ignoreCase: ignoreCase).forEach((String key, String value) {
      local[key] = value;
    });
  }

  /// The value from the repository's own config file only, so global and
  /// system values do not show up as written by init.
  String? _localValue(String key) {
    final Config levelLocal = Config.open('${_repo.path}config');
    try {
      return levelLocal[key].value;
    } on LibGit2Error {
      return null;
    }
  }

  @override
  void stage(String path) {
    final Index index = _repo.index;
    index.add(path);
    index.write();
  }

  @override
  void stageRemoval(String path) {
    final Index index = _repo.index;
    index.remove(path);
    index.write();
  }

  @override
  void commit(String message) {
    final Signature who = Signature.create(
      name: spikeName,
      email: spikeEmail,
      time: spikeTime,
    );
    final Tree tree = Tree.lookup(repo: _repo, oid: _repo.index.writeTree());
    final List<Commit> parents = _repo.isBranchUnborn
        ? <Commit>[]
        : <Commit>[Commit.lookup(repo: _repo, oid: _repo.head.target)];
    Commit.create(
      repo: _repo,
      updateRef: 'HEAD',
      author: who,
      committer: who,
      message: message,
      tree: tree,
      parents: parents,
    );
  }

  @override
  List<StatusLine> status() => sortedStatus(
    rawStatus(_repo, StatusOptionsMode.explicitFlags).map(porcelainOf),
  );

  @override
  Uint8List? headBlob(String path) {
    if (_repo.isBranchUnborn) {
      return null;
    }
    final Tree tree = Commit.lookup(repo: _repo, oid: _repo.head.target).tree;
    try {
      return Blob.lookup(repo: _repo, oid: tree[path].oid).contentBytes;
    } on Object {
      return null;
    }
  }

  @override
  Uint8List? indexBlob(String path) {
    final Index index = _repo.index;
    if (!index.find(path)) {
      return null;
    }
    return Blob.lookup(repo: _repo, oid: index[path].oid).contentBytes;
  }

  @override
  List<String> indexPaths() =>
      <String>[for (final IndexEntry e in _repo.index) e.path]..sort();

  /// What `git_status_options_init` leaves in `flags`, which git2dart 0.5.6
  /// passes on unchanged.
  static int initializedStatusFlags() {
    return using((Arena arena) {
      final Pointer<git_status_options> opts = arena<git_status_options>();
      _check(
        libgit2Runtime.bindings.git_status_options_init(
          opts,
          GIT_STATUS_OPTIONS_VERSION,
        ),
      );
      return opts.ref.flags;
    });
  }

  /// The open repository, for the status-options experiment.
  Repository get repository => _repo;

  @override
  void close() => _repo.free();
}
