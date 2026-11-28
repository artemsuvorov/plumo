import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/data/git/git_vault_repository.dart';
import 'package:plumo/features/sync/domain/commit_messages.dart';
import 'package:plumo/features/sync/domain/history.dart';
import 'package:plumo/features/sync/domain/sync_repository.dart';

import '../../support/git_fixtures.dart';

const String target = 'vaults/0f8e2c1a-6b9d-4e3f-a1c2-7d5e9b3a4c10';

void main() {
  late Directory root;
  late String vault;
  late String gitDir;
  late GitVaultRepository repo;

  setUp(() {
    root = tempFolder('repo');
    (vault: vault, gitDir: gitDir) = vaultAndGitDir(root);
    repo = GitVaultRepository.create(
      gitDir: gitDir,
      vaultRoot: vault,
      target: target,
    );
    addTearDown(repo.close);
  });

  /// Stages [paths] and moves the target to a new revision of them.
  Revision record(Set<String> paths, {String anchor = 'test'}) {
    final Revision? before = repo.revisionOf(target);
    repo.stage(paths);
    final Revision next = repo.commitIndex(
      parents: <Revision>[?before],
      anchor: anchor,
      message: CommitMessages.sync,
    );
    expect(repo.advance(target, expected: before, next: next), isTrue);
    repo.deleteRef(GitRefs.anchor(anchor));
    return next;
  }

  Uint8List recorded(String path) {
    final g2.Repository raw = g2.Repository.openBare(gitDir);
    addTearDown(raw.free);
    final g2.Commit head = g2.Commit.lookup(
      repo: raw,
      oid: g2.Reference.lookup(repo: raw, name: GitRefs.target(target)).target,
    );
    return g2.Blob.lookup(repo: raw, oid: head.tree[path].oid).contentBytes;
  }

  group('layout 2a', () {
    test('the Git directory is bare, on the target, outside the vault', () {
      writeText(vault, 'Plan.md', '# Plan\n');
      final List<String> before = listing(vault);

      record(<String>{'Plan.md'});

      expect(listing(vault), before, reason: 'nothing written into the vault');
      final g2.Repository raw = g2.Repository.openBare(gitDir);
      addTearDown(raw.free);
      expect(raw.isBare, isTrue);
      expect(raw.workdir, isEmpty, reason: 'no working tree on disk');
      expect(
        File(p.join(gitDir, 'HEAD')).readAsStringSync().trim(),
        'ref: refs/heads/$target',
      );
    });

    test('pins the configuration and neutralizes attribute files', () {
      final g2.Config config = g2.Config.open(p.join(gitDir, 'config'));
      expect(config['core.autocrlf'].value, 'false');
      expect(
        config['core.ignorecase'].value,
        Platform.isWindows ? 'true' : 'false',
      );
      expect(config['core.bare'].value, 'true');
      expect(
        File(p.join(gitDir, 'info', 'attributes')).readAsStringSync(),
        pinnedAttributes,
      );
    });

    test('refuses a Git directory on another target', () {
      repo.close();
      expect(
        () => GitVaultRepository.open(
          gitDir: gitDir,
          vaultRoot: vault,
          target: 'vaults/another',
        ),
        throwsStateError,
      );
      repo = GitVaultRepository.open(
        gitDir: gitDir,
        vaultRoot: vault,
        target: target,
      );
    });

    test('refuses to create over an existing Git directory', () {
      expect(
        () => GitVaultRepository.create(
          gitDir: gitDir,
          vaultRoot: vault,
          target: target,
        ),
        throwsStateError,
      );
    });
  });

  group('changes', () {
    test('an empty history sees every file as added, nested and Cyrillic', () {
      writeText(vault, 'Plan.md', 'x\n');
      writeText(vault, 'Идеи/Заметка.md', 'y\n');

      expect(repo.changes(), <WorkingChange>[
        const WorkingChange(WorkingChangeKind.added, 'Plan.md'),
        const WorkingChange(WorkingChangeKind.added, 'Идеи/Заметка.md'),
      ]);
    });

    test('added, modified, and deleted against the target', () {
      writeText(vault, 'keep.md', '1\n');
      writeText(vault, 'gone.md', '2\n');
      record(<String>{'keep.md', 'gone.md'});
      writeText(vault, 'keep.md', '1, edited\n');
      deleteFile(vault, 'gone.md');
      writeText(vault, 'new.md', '3\n');

      expect(repo.changes(), <WorkingChange>[
        const WorkingChange(WorkingChangeKind.deleted, 'gone.md'),
        const WorkingChange(WorkingChangeKind.modified, 'keep.md'),
        const WorkingChange(WorkingChangeKind.added, 'new.md'),
      ]);
      record(<String>{'keep.md', 'gone.md', 'new.md'});
      expect(repo.changes(), isEmpty);
    });

    test('a .gitignore in the vault hides nothing', () {
      writeText(vault, '.gitignore', '*.md\n');
      writeText(vault, 'Plan.md', 'x\n');

      expect(
        repo.changes(),
        contains(const WorkingChange(WorkingChangeKind.added, 'Plan.md')),
      );
    });

    test('a staged but unrecorded change still counts', () {
      writeText(vault, 'a.md', '1\n');
      record(<String>{'a.md'});
      writeText(vault, 'a.md', '2\n');
      repo.stage(<String>['a.md']);

      expect(repo.changes(), <WorkingChange>[
        const WorkingChange(WorkingChangeKind.modified, 'a.md'),
      ]);
    });

    test(
      'a case-only rename is a deletion and an addition',
      () {
        writeText(vault, 'note.md', 'same\n');
        record(<String>{'note.md'});
        File(p.join(vault, 'note.md')).renameSync(p.join(vault, 'Note.md'));

        expect(existsExactly(vault, 'note.md'), isFalse);
        expect(existsExactly(vault, 'Note.md'), isTrue);
        final Revision r = record(<String>{'note.md', 'Note.md'});
        expect(repo.changes(), isEmpty);
        final g2.Repository raw = g2.Repository.openBare(gitDir);
        addTearDown(raw.free);
        final g2.Tree tree = g2.Commit.lookup(
          repo: raw,
          oid: g2.Oid.fromSHA(raw, r.id),
        ).tree;
        expect(
          <String>[for (final g2.TreeEntry e in tree.entries) e.name],
          <String>['Note.md'],
        );
      },
      skip: Platform.isWindows ? false : 'needs a case-insensitive file system',
    );
  });

  group('bytes', () {
    final Map<String, List<int>> versions = <String, List<int>>{
      'lf.md': utf8.encode('a\nb\n'),
      'crlf.md': utf8.encode('a\r\nb\r\n'),
      'mixed.md': utf8.encode('a\r\nb\nc'),
      'bom.md': <int>[0xEF, 0xBB, 0xBF, ...utf8.encode('# Тема\r\n')],
    };

    test('every note is recorded byte for byte', () {
      versions.forEach((String path, List<int> bytes) {
        writeBytes(vault, path, bytes);
      });

      record(versions.keys.toSet());

      versions.forEach((String path, List<int> bytes) {
        expect(recorded(path), bytes, reason: path);
      });
      expect(repo.changes(), isEmpty);
    });

    test('a .gitattributes in the vault converts nothing', () {
      writeText(
        vault,
        '.gitattributes',
        '* text=auto eol=crlf\n*.md filter=lfs\n',
      );
      versions.forEach((String path, List<int> bytes) {
        writeBytes(vault, path, bytes);
      });

      record(versions.keys.toSet());

      versions.forEach((String path, List<int> bytes) {
        expect(recorded(path), bytes, reason: path);
      });
      expect(repo.changes().map((WorkingChange c) => c.path), <String>[
        '.gitattributes',
      ]);
    });
  });

  group('history', () {
    test('merge base, rename-aware diff, and content across two sides', () {
      // Several lines: similarity is by line, so a one-line note whose line
      // changed is not a rename, for libgit2 as for command-line Git.
      writeText(vault, 'Plan.md', 'A plan.\nWith several lines.\nSimilar.\n');
      writeText(vault, 'Gone.md', 'deleted later\n');
      final Revision base = record(<String>{'Plan.md', 'Gone.md'});

      // One side: rename with a small edit, delete, add.
      File(p.join(vault, 'Plan.md')).renameSync(p.join(vault, 'Roadmap.md'));
      writeText(
        vault,
        'Roadmap.md',
        'A plan.\nWith several lines.\nSimilar!\n',
      );
      deleteFile(vault, 'Gone.md');
      writeText(vault, 'New.md', 'new\n');
      final Revision local = record(<String>{
        'Plan.md',
        'Roadmap.md',
        'Gone.md',
        'New.md',
      });

      // The other side, from the base.
      repo.resetPaths(<String>[
        'Plan.md',
        'Roadmap.md',
        'Gone.md',
        'New.md',
      ], base);
      final Revision remote = repo.commitIndex(
        parents: <Revision>[base],
        anchor: 'remote',
        message: CommitMessages.sync,
      );

      expect(repo.mergeBase(local, remote), base);
      expect(
        repo.diff(base, local).map((TreeChange c) => '$c').toList()..sort(),
        <String>['A New.md', 'D Gone.md', 'R Plan.md -> Roadmap.md'],
      );
      final TreeChange rename = repo
          .diff(base, local)
          .firstWhere((TreeChange c) => c.kind == TreeChangeKind.renamed);
      expect(
        utf8.decode(repo.content(rename.newContent!)),
        'A plan.\nWith several lines.\nSimilar!\n',
      );
      expect(repo.diff(base, remote), isEmpty);
    });

    test('unrelated histories have no merge base', () {
      writeText(vault, 'a.md', '1\n');
      final Revision one = record(<String>{'a.md'});
      // Another tree, so that it is not the same commit object.
      writeText(vault, 'a.md', '2\n');
      repo.stage(<String>['a.md']);
      final Revision other = repo.commitIndex(
        parents: <Revision>[],
        anchor: 'other',
        message: CommitMessages.sync,
      );

      expect(repo.mergeBase(one, other), isNull);
    });
  });

  group('the sync step operations', () {
    test('a stale anchor is replaced, and advance refuses a moved target', () {
      writeText(vault, 'a.md', '1\n');
      final Revision start = record(<String>{'a.md'});
      writeText(vault, 'a.md', '2\n');
      repo.stage(<String>['a.md']);
      repo.commitIndex(
        parents: <Revision>[start],
        anchor: 'step',
        message: CommitMessages.sync,
      );
      // A retry of the same step: the anchor from the first try is stale.
      final Revision result = repo.commitIndex(
        parents: <Revision>[start],
        anchor: 'step',
        message: CommitMessages.sync,
      );

      writeText(vault, 'b.md', 'other\n');
      final Revision moved = record(<String>{'b.md'}, anchor: 'other');
      expect(repo.advance(target, expected: start, next: result), isFalse);
      expect(repo.revisionOf(target), moved);
      expect(repo.advance(target, expected: moved, next: result), isTrue);
      repo.deleteRef(GitRefs.anchor('step'));
      expect(repo.revisionOf(GitRefs.anchor('step')), isNull);
    });

    test('discarding prepared paths resets the index, not the disk', () {
      writeText(vault, 'a.md', '1\n');
      final Revision start = record(<String>{'a.md'});
      writeText(vault, 'a.md', '2\n');
      writeText(vault, 'b.md', 'new\n');
      repo.stage(<String>['a.md', 'b.md']);

      repo.resetPaths(<String>['a.md', 'b.md'], start);

      expect(File(p.join(vault, 'a.md')).readAsStringSync(), '2\n');
      expect(repo.changes(), <WorkingChange>[
        const WorkingChange(WorkingChangeKind.modified, 'a.md'),
        const WorkingChange(WorkingChangeKind.added, 'b.md'),
      ]);
    });

    test('commits carry the fixed identity and message', () {
      writeText(vault, 'a.md', '1\n');
      final Revision r = record(<String>{'a.md'});
      final g2.Repository raw = g2.Repository.openBare(gitDir);
      addTearDown(raw.free);
      final g2.Commit c = g2.Commit.lookup(
        repo: raw,
        oid: g2.Oid.fromSHA(raw, r.id),
      );

      expect(c.author.name, 'Plumo');
      expect(c.author.email, 'sync@plumo.invalid');
      expect(c.committer.name, 'Plumo');
      expect(c.committer.email, 'sync@plumo.invalid');
      expect(c.message, 'Plumo: sync\n');
    });
  });

  test('a remote URL never carries credentials', () {
    expect(
      () => repo.setRemote('https://user:token@example.invalid/r.git'),
      throwsArgumentError,
    );
    repo.setRemote('https://example.invalid/r.git');
    expect(repo.remoteUrl(), 'https://example.invalid/r.git');
  });
}
