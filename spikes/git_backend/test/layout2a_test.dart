// M5 slice 3 follow-up: prototypes for the points the owner raised before
// accepting ADR-015 (2026-11-22):
//   1. external tools: Plumo-only repository vs a `.git` pointer file;
//   2. relinking a moved vault, with its identity checked first;
//   3. the Git directory's lifecycle: loss, corruption, restore;
//   4. branch per vault: strict isolation between branches;
//   5. conflict-copy identity arriving with the copy.
//
// Layout semantics are Git's, so command-line Git runs most checks; the
// "bare on disk, working tree attached on open" design is also checked with
// git2dart and git_dart. The Android run is integration_test/layout2a_test.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:git_backend/git2dart_backend.dart';
import 'package:git_backend/layout2a.dart';
import 'package:git_dart/git_dart.dart' as gd;
import 'package:path/path.dart' as p;

import 'support/sandbox.dart';

late Sandbox s;

const String idA = 'v7k2m9q4x1c8d5f3';
const String idB = 'h3n8p1r6t9w2y5z0';

/// A vault with two notes and its synchronized identity.
String newVault(String name, String vaultId) {
  final String v = s.dir(name);
  write(v, 'Welcome.md', '# Welcome\n');
  write(v, 'Projects/Plan.md', '# Plan\n');
  VaultIdentity(vaultId).write(v);
  return v;
}

/// A Git directory in "app support" that is bare on disk: it records no
/// working tree, so nothing can act on a vault unless Plumo attaches one.
String newGitDir(String vaultId) {
  final String gitDir = p.join(s.dir('support/sync'), '$vaultId.git');
  s.git(<String>['init', '-q', '--bare', '-b', 'vaults/$vaultId', gitDir]);
  return gitDir;
}

/// Command-line Git on [gitDir] with [vault] attached as the working tree.
String at(
  String gitDir,
  String vault,
  List<String> args, {
  bool allowFail = false,
}) => s.git(
  <String>['--git-dir=$gitDir', '--work-tree=$vault', ...args],
  cwd: vault,
  allowFail: allowFail,
);

List<String> statusAt(String gitDir, String vault) =>
    lines(at(gitDir, vault, <String>['status', '--porcelain=v1', '-uall']));

void commitAll(String gitDir, String vault, String message) {
  at(gitDir, vault, <String>['add', '-A']);
  at(gitDir, vault, <String>['commit', '-qm', message]);
}

String remote() {
  final String r = p.join(s.dir('remote'), 'notes.git');
  if (!Directory(r).existsSync()) {
    s.git(<String>['init', '-q', '--bare', '-b', 'main', r]);
  }
  return r;
}

void push(String gitDir, String vaultId) => s.git(<String>[
  '--git-dir=$gitDir',
  'push',
  '-q',
  remote(),
  'HEAD:refs/heads/vaults/$vaultId',
]);

void main() {
  setUp(() => s = Sandbox());
  tearDown(() => s.dispose());

  group('bare on disk, working tree attached on open', () {
    test('command-line Git: the Git directory alone acts on no folder', () {
      final String v = newVault('Vault', idA);
      final String gitDir = newGitDir(idA);
      commitAll(gitDir, v, 'first');
      expect(statusAt(gitDir, v), isEmpty);
      expect(
        s.git(<String>['--git-dir=$gitDir', 'status'], allowFail: true),
        contains('must be run in a work tree'),
      );
      expect(exists(v, '.git'), isFalse);
    });

    test('git2dart: setWorkdir attaches the vault in memory only', () {
      final String v = newVault('Vault', idA);
      final String gitDir = newGitDir(idA);
      final g2.Repository repo = g2.Repository.open(gitDir);
      expect(repo.isBare, isTrue);
      repo.setWorkdir(path: v);
      expect(repo.isBare, isFalse);
      final List<String> st = <String>[
        for (final RawStatusEntry e in rawStatus(
          repo,
          StatusOptionsMode.explicitFlags,
        ))
          porcelainOf(e),
      ]..sort();
      repo.free();
      expect(st, <String>[
        '?? .plumo/vault.json',
        '?? Projects/Plan.md',
        '?? Welcome.md',
      ]);
      // Nothing was recorded: reopened, it is bare again, and the vault has
      // no .git.
      final g2.Repository again = g2.Repository.open(gitDir);
      expect(again.isBare, isTrue);
      again.free();
      expect(exists(v, '.git'), isFalse);
      expect(
        s.git(<String>[
          '--git-dir=$gitDir',
          'config',
          'core.worktree',
        ], allowFail: true),
        startsWith('ERROR'),
      );
    });

    test('git_dart: Repository.at with an explicit working tree on a bare '
        'directory', () {
      final String v = newVault('Vault', idA);
      final String gitDir = newGitDir(idA);
      final gd.Repository repo = gd.Repository.at(gitDir, workTree: v)
        ..hooks = gd.HookRunner.none;
      final List<String> st =
          repo
              .status(collapseUntrackedDirectories: false)
              .entries
              .map((gd.StatusEntry e) => e.toString())
              .toList()
            ..sort();
      repo.close();
      expect(st, <String>[
        '?? .plumo/vault.json',
        '?? Projects/Plan.md',
        '?? Welcome.md',
      ]);
      expect(exists(v, '.git'), isFalse);
    });
  });

  group('external tools: Plumo-only repository vs a .git pointer file', () {
    test('Plumo-only: tools in the vault find no repository', () {
      final String v = newVault('Vault', idA);
      final String gitDir = newGitDir(idA);
      commitAll(gitDir, v, 'first');
      expect(
        s.git(<String>['status'], cwd: v, allowFail: true),
        contains('not a git repository'),
      );
    });

    test('a pointer to a bare-on-disk directory is not enough for tools', () {
      final String v = newVault('Vault', idA);
      final String gitDir = newGitDir(idA);
      commitAll(gitDir, v, 'first');
      File(p.join(v, '.git')).writeAsStringSync('gitdir: $gitDir\n');
      final String out = s.git(<String>['status'], cwd: v, allowFail: true);
      // ignore: avoid_print
      print('pointer + core.bare=true: ${out.trim()}');
      expect(out, startsWith('ERROR'));
    });

    test('a pointer works once the directory records the vault as its '
        'working tree; the pointer itself is never committed', () {
      final String v = newVault('Vault', idA);
      final String gitDir = newGitDir(idA);
      commitAll(gitDir, v, 'first');
      s.git(<String>['--git-dir=$gitDir', 'config', 'core.bare', 'false']);
      s.git(<String>['--git-dir=$gitDir', 'config', 'core.worktree', v]);
      File(p.join(v, '.git')).writeAsStringSync('gitdir: $gitDir\n');

      expect(lines(s.git(<String>['status', '--porcelain'], cwd: v)), isEmpty);
      final String inSub = p.join(v, 'Projects');
      expect(
        p.equals(
          s.git(<String>['rev-parse', '--show-toplevel'], cwd: inSub).trim(),
          v.replaceAll(r'\', '/'),
        ),
        isTrue,
      );
      expect(s.git(<String>['log', '--format=%s'], cwd: v).trim(), 'first');
      s.git(<String>['add', '-A'], cwd: v);
      expect(s.git(<String>['ls-files'], cwd: v), isNot(contains('.git')));
    });

    test('a copy of a vault with a pointer: tools in the copy act on the '
        'original', () {
      final String v = newVault('Vault', idA);
      final String gitDir = newGitDir(idA);
      commitAll(gitDir, v, 'first');
      s.git(<String>['--git-dir=$gitDir', 'config', 'core.bare', 'false']);
      s.git(<String>['--git-dir=$gitDir', 'config', 'core.worktree', v]);
      File(p.join(v, '.git')).writeAsStringSync('gitdir: $gitDir\n');

      final String copy = s.dir('Vault copy');
      for (final FileSystemEntity e in Directory(v).listSync(recursive: true)) {
        final String target = p.join(copy, p.relative(e.path, from: v));
        if (e is Directory) {
          Directory(target).createSync(recursive: true);
        } else if (e is File) {
          Directory(p.dirname(target)).createSync(recursive: true);
          e.copySync(target);
        }
      }
      write(copy, 'Welcome.md', '# Welcome\nedited in the copy\n');
      // The tool in the copy reports the original, which is unchanged.
      expect(
        lines(s.git(<String>['status', '--porcelain'], cwd: copy)),
        isEmpty,
      );
      expect(
        p.equals(
          s.git(<String>['rev-parse', '--show-toplevel'], cwd: copy).trim(),
          v.replaceAll(r'\', '/'),
        ),
        isTrue,
      );
    });

    test('a moved vault with a pointer: tools refuse', () {
      final String v = newVault('Vault', idA);
      final String gitDir = newGitDir(idA);
      commitAll(gitDir, v, 'first');
      s.git(<String>['--git-dir=$gitDir', 'config', 'core.bare', 'false']);
      s.git(<String>['--git-dir=$gitDir', 'config', 'core.worktree', v]);
      File(p.join(v, '.git')).writeAsStringSync('gitdir: $gitDir\n');
      final String moved = p.join(s.root.path, 'Moved vault');
      Directory(v).renameSync(moved);
      final String out = s.git(<String>['status'], cwd: moved, allowFail: true);
      // ignore: avoid_print
      print('moved vault with pointer: ${out.trim()}');
      expect(out, startsWith('ERROR'));
    });
  });

  group('relink vault', () {
    late String v;
    late String gitDir;
    late SyncBinding binding;

    setUp(() {
      v = newVault('Vault', idA);
      gitDir = newGitDir(idA);
      commitAll(gitDir, v, 'first');
      binding = SyncBinding(
        bindingId: 'b1',
        vaultId: idA,
        gitDir: gitDir,
        workTree: v,
      );
    });

    test('a moved vault is missing, never "every note deleted"', () {
      final String moved = p.join(s.root.path, 'Moved vault');
      Directory(v).renameSync(moved);
      expect(checkWorkTree(binding, binding.workTree), isA<WorkTreeMissing>());
    });

    test('relink to the moved folder after its identity matches', () {
      final String moved = p.join(s.root.path, 'Moved vault');
      Directory(v).renameSync(moved);
      final SyncBinding relinked = relink(binding, moved);
      expect(relinked.workTree, moved);
      expect(statusAt(relinked.gitDir, relinked.workTree), isEmpty);
      // And with git2dart, attached in memory.
      final g2.Repository repo = g2.Repository.open(gitDir)
        ..setWorkdir(path: moved);
      final List<RawStatusEntry> st = rawStatus(
        repo,
        StatusOptionsMode.explicitFlags,
      );
      repo.free();
      expect(st, isEmpty);
    });

    test(
      'relink to another vault, or a folder without identity, is refused',
      () {
        final String other = newVault('Other', idB);
        expect(() => relink(binding, other), throwsStateError);
        expect(checkWorkTree(binding, other), isA<WorkTreeOfOtherVault>());
        final String plain = s.dir('Plain folder');
        write(plain, 'Welcome.md', '# Welcome\n');
        expect(() => relink(binding, plain), throwsStateError);
        expect(checkWorkTree(binding, plain), isA<WorkTreeWithoutIdentity>());
      },
    );

    test('an emptied vault with its identity still needs confirmation', () {
      File(p.join(v, 'Welcome.md')).deleteSync();
      File(p.join(v, 'Projects', 'Plan.md')).deleteSync();
      expect(checkWorkTree(binding, v), isA<WorkTreeOk>());
      final List<String> st = statusAt(gitDir, v);
      expect(st, <String>[' D Projects/Plan.md', ' D Welcome.md']);
      expect(needsDeletionConfirmation(st, 2), isTrue);
      expect(needsDeletionConfirmation(<String>[' D Welcome.md'], 30), isFalse);
      // More than half, whatever the size; exactly half does not ask.
      expect(
        needsDeletionConfirmation(<String>[' D a.md', ' D b.md'], 3),
        isTrue,
      );
      expect(needsDeletionConfirmation(<String>[' D a.md'], 2), isFalse);
    });
  });

  group('copying a synced vault versus moving it', () {
    test('a copy carries the same ID: detected, neither synced silently', () {
      final String v = newVault('Vault', idA);
      final String gitDir = newGitDir(idA);
      commitAll(gitDir, v, 'first');
      final SyncBinding binding = SyncBinding(
        bindingId: 'b1',
        vaultId: idA,
        gitDir: gitDir,
        workTree: v,
      );
      final String copy = s.dir('Vault copy');
      _copyDir(v, copy);
      expect(duplicateIdentities(<String>[v, copy]), <String, List<String>>{
        idA: <String>[v, copy],
      });
      // Both pass the identity check on their own, which is why detection
      // must come first; neither shows deletions.
      expect(checkWorkTree(binding, copy), isA<WorkTreeOk>());
      expect(statusAt(gitDir, copy), isEmpty);
      expect(statusAt(gitDir, v), isEmpty);
    });

    test('making the copy independent: new ID, no binding, notes unchanged, '
        'the original keeps its sync', () {
      final String v = newVault('Vault', idA);
      final String gitDir = newGitDir(idA);
      commitAll(gitDir, v, 'first');
      final SyncBinding binding = SyncBinding(
        bindingId: 'b1',
        vaultId: idA,
        gitDir: gitDir,
        workTree: v,
      );
      final String copy = s.dir('Vault copy');
      _copyDir(v, copy);
      final String before = read(copy, 'Welcome.md');
      final VaultIdentity fresh = makeIndependentCopy(copy, idB);
      expect(duplicateIdentities(<String>[v, copy]), isEmpty);
      expect(read(copy, 'Welcome.md'), before);
      expect(fresh.branch, 'vaults/$idB');
      // The copy can no longer be mistaken for the synced vault.
      expect(checkWorkTree(binding, copy), isA<WorkTreeOfOtherVault>());
      expect(checkWorkTree(binding, v), isA<WorkTreeOk>());
      expect(statusAt(gitDir, v), isEmpty);
    });

    test('moving keeps the ID: one folder, relinked', () {
      final String v = newVault('Vault', idA);
      final String gitDir = newGitDir(idA);
      commitAll(gitDir, v, 'first');
      final SyncBinding binding = SyncBinding(
        bindingId: 'b1',
        vaultId: idA,
        gitDir: gitDir,
        workTree: v,
      );
      final String moved = p.join(s.root.path, 'Moved');
      Directory(v).renameSync(moved);
      expect(duplicateIdentities(<String>[v, moved]), isEmpty);
      expect(VaultIdentity.read(moved)!.vaultId, idA);
      expect(statusAt(gitDir, relink(binding, moved).workTree), isEmpty);
    });
  });

  group('Git directory lifecycle', () {
    /// Vault A, pushed once, then a local commit not pushed and an edit not
    /// committed.
    ({String v, String gitDir, String pushed}) withUnpushedWork() {
      final String v = newVault('Vault', idA);
      final String gitDir = newGitDir(idA);
      commitAll(gitDir, v, 'pushed');
      push(gitDir, idA);
      final String pushed = s.git(<String>[
        '--git-dir=$gitDir',
        'rev-parse',
        'HEAD',
      ]).trim();
      write(v, 'Welcome.md', '# Welcome\nunpushed commit\n');
      commitAll(gitDir, v, 'not pushed');
      write(v, 'Projects/Plan.md', '# Plan\nnot committed\n');
      return (v: v, gitDir: gitDir, pushed: pushed);
    }

    test('lost Git directory: a fresh repository has no common history, and '
        'a plain push is refused', () {
      final ({String v, String gitDir, String pushed}) w = withUnpushedWork();
      Directory(w.gitDir).deleteSync(recursive: true);
      final String fresh = newGitDir(idA);
      commitAll(fresh, w.v, 'reinitialized');
      s.git(<String>[
        '--git-dir=$fresh',
        'fetch',
        '-q',
        remote(),
        'vaults/$idA:refs/remotes/origin/vaults/$idA',
      ]);
      expect(
        s.git(<String>[
          '--git-dir=$fresh',
          'merge-base',
          'HEAD',
          'origin/vaults/$idA',
        ], allowFail: true),
        startsWith('ERROR'),
      );
      expect(
        s.git(<String>[
          '--git-dir=$fresh',
          'push',
          remote(),
          'HEAD:refs/heads/vaults/$idA',
        ], allowFail: true),
        contains('rejected'),
      );
    });

    test('recovery: fetch the remote, adopt its tip as the base without '
        'touching a note, and every local change shows as a change', () {
      final ({String v, String gitDir, String pushed}) w = withUnpushedWork();
      final Map<String, String> before = <String, String>{
        'Welcome.md': read(w.v, 'Welcome.md'),
        'Projects/Plan.md': read(w.v, 'Projects/Plan.md'),
      };
      Directory(w.gitDir).deleteSync(recursive: true);

      final String fresh = newGitDir(idA);
      s.git(<String>[
        '--git-dir=$fresh',
        'fetch',
        '-q',
        remote(),
        'vaults/$idA:refs/heads/vaults/$idA',
      ]);
      // Index from the remote tip; the working tree is not touched.
      at(fresh, w.v, <String>['reset', '-q', '--mixed', 'vaults/$idA']);
      expect(read(w.v, 'Welcome.md'), before['Welcome.md']);
      expect(read(w.v, 'Projects/Plan.md'), before['Projects/Plan.md']);
      expect(statusAt(fresh, w.v), <String>[
        ' M Projects/Plan.md',
        ' M Welcome.md',
      ]);
    });

    test('recovery cannot tell a local deletion from a remote addition', () {
      final ({String v, String gitDir, String pushed}) w = withUnpushedWork();
      // Another device adds a note and pushes; this device deletes one.
      final String other = s.dir('deviceB');
      final String otherGit = newGitDir('$idA-b');
      s.git(<String>[
        '--git-dir=$otherGit',
        'fetch',
        '-q',
        remote(),
        'vaults/$idA:refs/heads/vaults/$idA',
      ]);
      s.git(<String>[
        '--git-dir=$otherGit',
        'symbolic-ref',
        'HEAD',
        'refs/heads/vaults/$idA',
      ]);
      at(otherGit, other, <String>['checkout', '-q', '-f', 'vaults/$idA']);
      write(other, 'FromB.md', 'b\n');
      commitAll(otherGit, other, 'B adds');
      s.git(<String>[
        '--git-dir=$otherGit',
        'push',
        '-q',
        remote(),
        'HEAD:refs/heads/vaults/$idA',
      ]);
      File(p.join(w.v, 'Projects', 'Plan.md')).deleteSync();

      Directory(w.gitDir).deleteSync(recursive: true);
      final String fresh = newGitDir(idA);
      s.git(<String>[
        '--git-dir=$fresh',
        'fetch',
        '-q',
        remote(),
        'vaults/$idA:refs/heads/vaults/$idA',
      ]);
      at(fresh, w.v, <String>['reset', '-q', '--mixed', 'vaults/$idA']);
      // Both look the same without the lost base: a file the remote has
      // and the folder does not.
      expect(statusAt(fresh, w.v), <String>[
        ' D FromB.md',
        ' D Projects/Plan.md',
        ' M Welcome.md',
      ]);
    });

    test('a corrupted object: command-line Git and libgit2 both notice', () {
      final ({String v, String gitDir, String pushed}) w = withUnpushedWork();
      final String head = s.git(<String>[
        '--git-dir=${w.gitDir}',
        'rev-parse',
        'HEAD',
      ]).trim();
      final File object = File(
        p.join(w.gitDir, 'objects', head.substring(0, 2), head.substring(2)),
      );
      // Git writes loose objects read-only.
      Process.runSync('attrib', <String>['-R', object.path]);
      object.writeAsBytesSync(<int>[1, 2, 3]);
      expect(
        s.git(<String>['--git-dir=${w.gitDir}', 'fsck'], allowFail: true),
        startsWith('ERROR'),
      );
      Object? libgit2;
      try {
        final g2.Repository repo = g2.Repository.open(w.gitDir)
          ..setWorkdir(path: w.v);
        libgit2 = rawStatus(repo, StatusOptionsMode.explicitFlags).length;
        repo.free();
      } on Object catch (error) {
        libgit2 = 'threw: $error';
      }
      // ignore: avoid_print
      print('libgit2 status with a corrupt HEAD commit: $libgit2');
      expect('$libgit2', startsWith('threw'));
      // The notes are untouched; the directory can be set aside, not
      // deleted, and recovered as above.
      expect(read(w.v, 'Projects/Plan.md'), '# Plan\nnot committed\n');
      Directory(w.gitDir).renameSync('${w.gitDir}.corrupt-1');
      expect(Directory('${w.gitDir}.corrupt-1').existsSync(), isTrue);
    });

    test(
      'an older Git directory restored from backup is still an ancestor',
      () {
        final String v = newVault('Vault', idA);
        final String gitDir = newGitDir(idA);
        commitAll(gitDir, v, 'one');
        push(gitDir, idA);
        final String one = s.git(<String>[
          '--git-dir=$gitDir',
          'rev-parse',
          'HEAD',
        ]).trim();
        final String backup = '$gitDir-backup';
        // A file-level backup of app support: the directory as it was.
        _copyDir(gitDir, backup);
        write(v, 'Welcome.md', '# Welcome\ntwo\n');
        commitAll(gitDir, v, 'two');
        push(gitDir, idA);
        // Restore the older directory.
        Directory(gitDir).deleteSync(recursive: true);
        Directory(backup).renameSync(gitDir);
        s.git(<String>[
          '--git-dir=$gitDir',
          'fetch',
          '-q',
          remote(),
          'vaults/$idA:refs/remotes/origin/vaults/$idA',
        ]);
        expect(
          s.git(<String>[
            '--git-dir=$gitDir',
            'merge-base',
            'HEAD',
            'origin/vaults/$idA',
          ]).trim(),
          one,
        );
        // The folder already equals the remote tip: an identical change.
        expect(
          lines(
            at(gitDir, v, <String>[
              'diff',
              '--name-only',
              'origin/vaults/$idA',
            ]),
          ),
          isEmpty,
        );
      },
    );
  });

  group('branch per vault: strict isolation', () {
    test('fetching one vault brings none of another vault\'s objects', () {
      final String a = newVault('A', idA);
      final String gitA = newGitDir(idA);
      commitAll(gitA, a, 'a');
      push(gitA, idA);
      final String b = s.dir('B');
      write(b, 'Secret.md', 'only in B\n');
      VaultIdentity(idB).write(b);
      final String gitB = newGitDir(idB);
      commitAll(gitB, b, 'b');
      push(gitB, idB);
      final String blobB = s.git(<String>[
        '--git-dir=$gitB',
        'rev-parse',
        'HEAD:Secret.md',
      ]).trim();

      final String device = p.join(s.dir('device2/support'), 'a.git');
      s.git(<String>['init', '-q', '--bare', device]);
      s.git(<String>[
        '--git-dir=$device',
        'fetch',
        '-q',
        remote(),
        'refs/heads/vaults/$idA:refs/heads/vaults/$idA',
      ]);
      expect(
        s.git(<String>[
          '--git-dir=$device',
          'cat-file',
          '-e',
          blobB,
        ], allowFail: true),
        startsWith('ERROR'),
      );
      expect(
        lines(
          s.git(<String>['--git-dir=$device', 'branch', '--format=%(refname)']),
        ),
        <String>['refs/heads/vaults/$idA'],
      );
    });

    test(
      'one vault cannot overwrite another vault\'s branch without force',
      () {
        final String a = newVault('A', idA);
        final String gitA = newGitDir(idA);
        commitAll(gitA, a, 'a');
        push(gitA, idA);
        final String b = newVault('B', idB);
        final String gitB = newGitDir(idB);
        commitAll(gitB, b, 'b');
        push(gitB, idB);
        expect(
          s.git(<String>[
            '--git-dir=$gitA',
            'push',
            remote(),
            'HEAD:refs/heads/vaults/$idB',
          ], allowFail: true),
          contains('rejected'),
        );
      },
    );

    test('branch names from vault IDs are valid; names from titles may not '
        'be', () {
      expect(VaultIdentity(idA).branch, 'vaults/$idA');
      expect(
        s.git(<String>[
          'check-ref-format',
          'refs/heads/vaults/$idA',
        ], allowFail: true),
        isNot(startsWith('ERROR')),
      );
      expect(
        s.git(<String>[
          'check-ref-format',
          'refs/heads/vaults/My notes: 2026..',
        ], allowFail: true),
        startsWith('ERROR'),
      );
    });
  });

  group('conflict-copy identity arrives with the copy', () {
    const String copy = 'Plan (conflict 0123456789ab).md';

    test('a copy is a copy only with its record', () {
      expect(
        classifyCopy(
          path: copy,
          recordedIds: <String>{'0123456789ab'},
          applyInProgress: false,
        ),
        CopyClass.conflictCopy,
      );
    });

    test('during an apply, a copy whose record has not been written is held '
        'back, never shown as a note', () {
      expect(
        classifyCopy(
          path: copy,
          recordedIds: <String>{},
          applyInProgress: true,
        ),
        CopyClass.heldBack,
      );
    });

    test('outside a sync, a user note that merely looks like a copy is '
        'ordinary', () {
      expect(
        classifyCopy(
          path: copy,
          recordedIds: <String>{},
          applyInProgress: false,
        ),
        CopyClass.ordinary,
      );
      expect(
        classifyCopy(
          path: 'Plan.md',
          recordedIds: <String>{'0123456789ab'},
          applyInProgress: true,
        ),
        CopyClass.ordinary,
      );
    });

    test('in Git, the copy and its record travel in one commit', () {
      final String v = newVault('Vault', idA);
      final String gitDir = newGitDir(idA);
      commitAll(gitDir, v, 'base');
      write(v, '.plumo/conflicts/0123456789ab.json', '{"copy": "$copy"}\n');
      write(v, copy, '# Plan\nthe other version\n');
      commitAll(gitDir, v, 'conflict copy');
      expect(
        lines(
          at(gitDir, v, <String>['show', '--name-only', '--format=', 'HEAD']),
        ),
        <String>['.plumo/conflicts/0123456789ab.json', copy],
      );
    });
  });
}

void _copyDir(String from, String to) {
  for (final FileSystemEntity e in Directory(from).listSync(recursive: true)) {
    final String target = p.join(to, p.relative(e.path, from: from));
    if (e is Directory) {
      Directory(target).createSync(recursive: true);
    } else if (e is File) {
      Directory(p.dirname(target)).createSync(recursive: true);
      e.copySync(target);
    }
  }
}
