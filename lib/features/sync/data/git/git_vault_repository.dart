/// One vault's Git repository, as layout 2a has it (ADR-015, section 1): a
/// bare Git directory in the sync area, with the vault attached as its
/// working tree in memory only. Synchronous: it runs on the repository's
/// worker isolate, never on the UI isolate (ADR-014, section 4).
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:git2dart/git2dart.dart' as g2;
import 'package:git2dart_binaries/git2dart_binaries.dart' as bin;
import 'package:path/path.dart' as p;

import '../../domain/history.dart';
import '../../domain/sync_repository.dart';
import 'libgit2_direct.dart';

/// The author and committer of every revision Plumo records (M6,
/// decision 2).
const String commitName = 'Plumo';
const String commitEmail = 'sync@plumo.invalid';

/// Overrides any `.gitattributes` in the vault, so that libgit2 applies no
/// filter, line-ending conversion, or encoding when it reads a note:
/// `info/attributes` in the Git directory takes precedence over attribute
/// files in the working tree (ADR-014, section 5: no filters).
const String pinnedAttributes =
    '* -text -eol -crlf -ident -filter -working-tree-encoding\n';

/// Where a provider-neutral name lives among Git's refs.
abstract final class GitRefs {
  /// A sync target, such as `vaults/<vaultId>` (ADR-015, section 5).
  static String target(String name) => 'refs/heads/$name';

  /// The fetched copy of a target.
  static String fetched(String name) => 'refs/remotes/origin/$name';

  /// An anchor that keeps a prepared revision reachable (doc 18).
  static String anchor(String name) => 'refs/plumo/$name';
}

final class GitVaultRepository {
  GitVaultRepository._(this._repo, this.gitDir, this.vaultRoot, this.target);

  final g2.Repository _repo;

  /// The Git directory, opened by its path only, never by searching.
  final String gitDir;

  /// The vault folder, attached in memory.
  final String vaultRoot;

  /// The sync target this repository records, such as `vaults/<id>`.
  final String target;

  /// Creates a bare Git directory at [gitDir], which must not exist or be
  /// empty, with HEAD on [target] and Plumo's pinned configuration, and
  /// opens it with [vaultRoot] attached.
  static GitVaultRepository create({
    required String gitDir,
    required String vaultRoot,
    required String target,
  }) {
    final Directory dir = Directory(gitDir);
    if (dir.existsSync() && dir.listSync().isNotEmpty) {
      throw StateError('The Git directory $gitDir is not empty');
    }
    final g2.Repository repo = g2.Repository.initBasic(
      path: gitDir,
      bare: true,
    );
    try {
      repo.setHead(GitRefs.target(target));
    } finally {
      repo.free();
    }
    return open(gitDir: gitDir, vaultRoot: vaultRoot, target: target);
  }

  /// Opens the bare Git directory [gitDir], checks that HEAD names
  /// [target], pins the configuration again, and attaches [vaultRoot] in
  /// memory. Nothing is written into the vault.
  static GitVaultRepository open({
    required String gitDir,
    required String vaultRoot,
    required String target,
  }) {
    final g2.Repository repo = g2.Repository.openBare(gitDir);
    try {
      if (!repo.isBare) {
        throw StateError('The Git directory $gitDir is not bare');
      }
      final String head = File(p.join(gitDir, 'HEAD')).readAsStringSync();
      if (head.trim() != 'ref: ${GitRefs.target(target)}') {
        throw StateError('The Git directory $gitDir is not on $target');
      }
      _pin(repo, gitDir, vaultRoot);
      repo.setWorkdir(path: vaultRoot);
      return GitVaultRepository._(repo, gitDir, vaultRoot, target);
    } on Object {
      repo.free();
      rethrow;
    }
  }

  /// ADR-014, section 5, set on every open so that nothing drifts.
  static void _pin(g2.Repository repo, String gitDir, String vaultRoot) {
    final g2.Config config = repo.config;
    config['core.autocrlf'] = 'false';
    config['core.ignorecase'] = isCaseInsensitive(vaultRoot) ? 'true' : 'false';
    final File attributes = File(p.join(gitDir, 'info', 'attributes'));
    if (!attributes.existsSync() ||
        attributes.readAsStringSync() != pinnedAttributes) {
      attributes.parent.createSync(recursive: true);
      attributes.writeAsStringSync(pinnedAttributes, flush: true);
    }
  }

  /// The libgit2 handle, for the transport in this folder only.
  g2.Repository get handle => _repo;

  Revision? revisionOf(String name) {
    final String ref = name.startsWith('refs/') ? name : GitRefs.target(name);
    if (!_repo.references.contains(ref)) {
      return null;
    }
    final g2.Reference reference = g2.Reference.lookup(repo: _repo, name: ref);
    return _revision(g2.Commit.lookup(repo: _repo, oid: reference.target));
  }

  Revision _revision(g2.Commit c) => Revision(
    c.oid.sha,
    DateTime.fromMillisecondsSinceEpoch(c.time * 1000, isUtc: true),
  );

  g2.Commit _commit(Revision r) =>
      g2.Commit.lookup(repo: _repo, oid: g2.Oid.fromSHA(_repo, r.id));

  // -- History --------------------------------------------------------------

  Revision? mergeBase(Revision a, Revision b) {
    final g2.Oid oa = g2.Oid.fromSHA(_repo, a.id);
    final g2.Oid ob = g2.Oid.fromSHA(_repo, b.id);
    try {
      return _revision(
        g2.Commit.lookup(repo: _repo, oid: g2.Merge.base(_repo, oa, ob)),
      );
    } on bin.LibGit2Error catch (e) {
      if (e.message.contains('no merge base')) {
        return null;
      }
      rethrow;
    }
  }

  List<TreeChange> diff(Revision from, Revision to) {
    final g2.Diff d = g2.Diff.treeToTree(
      repo: _repo,
      oldTree: _commit(from).tree,
      newTree: _commit(to).tree,
    )..findSimilar(flags: <g2.GitDiffFind>{g2.GitDiffFind.renames});
    return <TreeChange>[
      for (final g2.DiffDelta x in d.deltas)
        switch (x.status) {
          g2.GitDelta.added => TreeChange(
            TreeChangeKind.added,
            newPath: x.newFile.path,
            newContent: x.newFile.oid.sha,
          ),
          g2.GitDelta.deleted => TreeChange(
            TreeChangeKind.deleted,
            oldPath: x.oldFile.path,
            oldContent: x.oldFile.oid.sha,
          ),
          g2.GitDelta.renamed => TreeChange(
            TreeChangeKind.renamed,
            oldPath: x.oldFile.path,
            newPath: x.newFile.path,
            oldContent: x.oldFile.oid.sha,
            newContent: x.newFile.oid.sha,
          ),
          _ => TreeChange(
            TreeChangeKind.modified,
            oldPath: x.oldFile.path,
            newPath: x.newFile.path,
            oldContent: x.oldFile.oid.sha,
            newContent: x.newFile.oid.sha,
          ),
        },
    ];
  }

  List<TreeFile> filesOf(Revision revision) {
    final List<TreeFile> out = <TreeFile>[];
    void walk(g2.Tree tree, String prefix) {
      for (final g2.TreeEntry e in tree.entries) {
        final String path = '$prefix${e.name}';
        if (e.filemode == g2.GitFilemode.tree) {
          walk(g2.Tree.lookup(repo: _repo, oid: e.oid), '$path/');
        } else if (e.filemode == g2.GitFilemode.blob ||
            e.filemode == g2.GitFilemode.blobExecutable) {
          out.add(TreeFile(path, e.oid.sha));
        }
        // Links and submodules are not files Plumo syncs.
      }
    }

    walk(_commit(revision).tree, '');
    return out..sort((TreeFile a, TreeFile b) => a.path.compareTo(b.path));
  }

  Uint8List content(String id) =>
      g2.Blob.lookup(repo: _repo, oid: g2.Oid.fromSHA(_repo, id)).contentBytes;

  // -- Working tree ---------------------------------------------------------

  /// Every path that differs from HEAD, from libgit2's status with explicit
  /// flags. Ignore rules do not hide a note: Plumo decides what is synced,
  /// not a `.gitignore`, so an ignored file counts as added.
  List<WorkingChange> changes() {
    final Revision? head = revisionOf(target);
    final g2.Tree? headTree = head == null ? null : _commit(head).tree;
    bool inHead(String path) {
      if (headTree == null) {
        return false;
      }
      try {
        headTree[path];
        return true;
      } on g2.Git2DartError {
        return false; // not at the top level
      } on bin.LibGit2Error {
        return false; // not at a nested path
      }
    }

    final Map<String, WorkingChangeKind> out = <String, WorkingChangeKind>{};
    for (final StatusEntry e in statusOf(_repo)) {
      if (e.has(bin.git_status_t.GIT_STATUS_INDEX_RENAMED)) {
        final ({String oldPath, String newPath}) r = e.headToIndex!;
        out[r.oldPath] = WorkingChangeKind.deleted;
        out[r.newPath] = e.has(bin.git_status_t.GIT_STATUS_WT_DELETED)
            ? WorkingChangeKind.deleted
            : WorkingChangeKind.added;
        continue;
      }
      final String path = e.path;
      if (e.has(bin.git_status_t.GIT_STATUS_WT_DELETED) ||
          (e.has(bin.git_status_t.GIT_STATUS_INDEX_DELETED) &&
              !e.has(bin.git_status_t.GIT_STATUS_WT_NEW))) {
        out[path] = WorkingChangeKind.deleted;
      } else if (e.has(bin.git_status_t.GIT_STATUS_WT_NEW) ||
          e.has(bin.git_status_t.GIT_STATUS_IGNORED) ||
          e.has(bin.git_status_t.GIT_STATUS_INDEX_NEW)) {
        out[path] =
            e.has(bin.git_status_t.GIT_STATUS_INDEX_DELETED) || inHead(path)
            ? WorkingChangeKind.modified
            : WorkingChangeKind.added;
      } else {
        out[path] = WorkingChangeKind.modified;
      }
    }
    return <WorkingChange>[
      for (final MapEntry<String, WorkingChangeKind> e in out.entries)
        WorkingChange(e.value, e.key),
    ]..sort((WorkingChange a, WorkingChange b) => a.path.compareTo(b.path));
  }

  /// Puts the bytes now on disk at [paths] into the index; a path not on
  /// disk (with exactly this name) is removed from it.
  void stage(Iterable<String> paths) {
    final g2.Index index = _repo.index;
    final ExactNames names = ExactNames(vaultRoot);
    for (final String path in paths) {
      if (names.exists(path)) {
        index.add(path);
      } else if (index.find(path)) {
        index.remove(path);
      }
    }
    index.write();
  }

  /// Resets the index entries of [paths] to [revision]'s, or removes them
  /// when [revision] is null.
  void resetPaths(Iterable<String> paths, Revision? revision) {
    final List<String> list = paths.toList();
    if (list.isEmpty) {
      return;
    }
    if (revision == null) {
      final g2.Index index = _repo.index;
      for (final String path in list) {
        if (index.find(path)) {
          index.remove(path);
        }
      }
      index.write();
      return;
    }
    _repo.resetDefault(oid: g2.Oid.fromSHA(_repo, revision.id), pathspec: list);
  }

  /// A revision of the index as it is now, with [parents], kept under the
  /// anchor ref [anchor], which is replaced if it exists.
  Revision commitIndex({
    required List<Revision> parents,
    required String anchor,
    required String message,
  }) {
    final String ref = GitRefs.anchor(anchor);
    deleteRef(ref);
    final g2.Signature who = g2.Signature.create(
      name: commitName,
      email: commitEmail,
    );
    final g2.Oid id = g2.Commit.create(
      repo: _repo,
      updateRef: ref,
      author: who,
      committer: who,
      message: '$message\n',
      tree: g2.Tree.lookup(repo: _repo, oid: _repo.index.writeTree()),
      parents: <g2.Commit>[for (final Revision r in parents) _commit(r)],
    );
    return _revision(g2.Commit.lookup(repo: _repo, oid: id));
  }

  bool advance(
    String name, {
    required Revision? expected,
    required Revision next,
  }) => compareAndSwapRef(
    _repo,
    GitRefs.target(name),
    expected: expected?.id,
    next: next.id,
    logMessage: 'Plumo: advance',
  );

  void deleteRef(String ref) {
    if (_repo.references.contains(ref)) {
      g2.Reference.delete(repo: _repo, name: ref);
    }
  }

  // -- Remote ---------------------------------------------------------------

  /// Points `origin` at [url]. A URL never carries credentials (ADR-017,
  /// section 8). Only test fixtures call this in M6.
  void setRemote(String url) {
    if (Uri.tryParse(url)?.userInfo.isNotEmpty ?? false) {
      throw ArgumentError('A remote URL must not carry credentials');
    }
    if (_repo.remotes.contains('origin')) {
      g2.Remote.setUrl(repo: _repo, remote: 'origin', url: url);
      g2.Remote.setPushUrl(repo: _repo, remote: 'origin', url: url);
    } else {
      g2.Remote.create(repo: _repo, name: 'origin', url: url);
    }
  }

  /// The remote's URL, or null when there is no remote.
  String? remoteUrl() => _repo.remotes.contains('origin')
      ? g2.Remote.lookup(repo: _repo, name: 'origin').url
      : null;

  void close() => _repo.free();
}

/// Answers whether paths exist with exactly their names, for one batch.
/// On a case-insensitive file system `note.md` "exists" after a rename to
/// `Note.md`; staging must see the rename. Each folder is listed once per
/// batch, and only where the file system ignores case.
final class ExactNames {
  ExactNames(this.root) : _ignoresCase = isCaseInsensitive(root);

  final String root;
  final bool _ignoresCase;
  final Map<String, Set<String>> _listings = <String, Set<String>>{};

  /// Whether the file [path], relative to [root] with `/` separators,
  /// exists with exactly this name.
  bool exists(String path) {
    final List<String> segments = path.split('/');
    final String full = p.joinAll(<String>[root, ...segments]);
    if (!FileSystemEntity.isFileSync(full)) {
      return false;
    }
    if (!_ignoresCase) {
      return true;
    }
    String dir = root;
    for (final String name in segments) {
      final Set<String> names = _listings.putIfAbsent(
        dir,
        () => <String>{
          for (final FileSystemEntity e in Directory(
            dir,
          ).listSync(followLinks: false))
            p.basename(e.path),
        },
      );
      if (!names.contains(name)) {
        return false;
      }
      dir = p.join(dir, name);
    }
    return true;
  }
}

/// Whether [path] exists under [root] with exactly this name.
bool existsExactly(String root, String path) => ExactNames(root).exists(path);

/// Whether the file system holding [folder] ignores case: true when the
/// folder is also found under its name with the case of its letters
/// swapped. Reads only. Where the name has no letters, the platform's
/// default is used.
bool isCaseInsensitive(String folder) {
  final String name = p.basename(p.normalize(folder));
  final String swapped = String.fromCharCodes(
    name.runes.map((int c) {
      final String s = String.fromCharCode(c);
      final String u = s.toUpperCase();
      return (u == s ? s.toLowerCase() : u).runes.first;
    }),
  );
  if (swapped == name) {
    return Platform.isWindows || Platform.isMacOS;
  }
  return Directory(p.join(p.dirname(folder), swapped)).existsSync();
}
