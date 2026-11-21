// M5 slice 3: small repository prototypes for the layout comparison in
// docs/spikes/M5-git-backend.md.
//
// Layouts:
//   1. `.git` inside the vault.
//   2. A per-vault repository whose Git directory lives outside the vault
//      (in app support), the vault being its working tree. 2a writes nothing
//      into the vault; 2b leaves a `.git` file pointing at the Git directory.
//   3. A parent repository whose working tree contains the vault.
//   4. A shared workspace repository containing several vaults.
//
// Layout semantics are Git's, so most checks use command-line Git (system
// and global configuration off). Where a layout depends on what a library
// can do (a separate Git directory, how a repository is found, nested
// repositories, ignore rules), git2dart and git_dart are checked too.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:git_backend/git2dart_backend.dart';
import 'package:git_dart/git_dart.dart' as gd;
import 'package:path/path.dart' as p;
import 'package:plumo/features/index/domain/indexed_note.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';
import 'package:plumo/features/vaults/domain/visible_entries.dart';

late Directory sandbox;
late String emptyConfig;

Map<String, String> get _env => <String, String>{
  'GIT_CONFIG_NOSYSTEM': '1',
  'GIT_CONFIG_GLOBAL': emptyConfig,
  'GIT_AUTHOR_NAME': 'Spike',
  'GIT_AUTHOR_EMAIL': 'spike@example.invalid',
  'GIT_COMMITTER_NAME': 'Spike',
  'GIT_COMMITTER_EMAIL': 'spike@example.invalid',
};

/// Runs command-line Git; returns stdout, or throws with stderr.
String git(List<String> args, {required String cwd, bool allowFail = false}) {
  final ProcessResult r = Process.runSync(
    'git',
    args,
    workingDirectory: cwd,
    environment: _env,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (r.exitCode != 0 && !allowFail) {
    throw StateError('git ${args.join(' ')}: ${r.stderr}');
  }
  return r.exitCode == 0 ? r.stdout as String : 'ERROR: ${r.stderr}';
}

String dir(String name) =>
    (Directory(p.join(sandbox.path, name))..createSync(recursive: true)).path;

void write(String root, String path, String text) {
  final File f = File(p.joinAll(<String>[root, ...path.split('/')]));
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(text);
}

bool exists(String root, String path) =>
    FileSystemEntity.typeSync(p.joinAll(<String>[root, ...path.split('/')])) !=
    FileSystemEntityType.notFound;

/// Porcelain status lines, untracked files listed one by one.
List<String> status(List<String> gitArgs, String cwd) => git(<String>[
  ...gitArgs,
  'status',
  '--porcelain=v1',
  '-uall',
], cwd: cwd).split('\n').where((String l) => l.isNotEmpty).toList()..sort();

/// A vault with two notes, like one Plumo created or the user opened.
String makeVault(String name) {
  final String v = dir(name);
  write(v, 'Welcome.md', '# Welcome\n');
  write(v, 'Projects/Plan.md', '# Plan\n');
  return v;
}

void main() {
  setUpAll(() {
    final File empty = File(
      p.join(Directory.systemTemp.path, 'plumo_m5_empty.cfg'),
    )..writeAsStringSync('');
    emptyConfig = empty.path;
  });

  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('plumo_m5_layout_');
  });

  tearDown(() {
    try {
      sandbox.deleteSync(recursive: true);
    } on FileSystemException {
      // A library may still hold a handle on Windows.
    }
  });

  group('Plumo already hides Git and sync metadata in a vault', () {
    VaultEntry entry(String path, {bool directory = false}) => VaultEntry(
      path: VaultPath.parse(path),
      kind: directory ? VaultEntryKind.directory : VaultEntryKind.file,
      size: 0,
      modified: DateTime(2026),
    );

    test('.git, .plumo, and a nested .git are not shown or indexed', () {
      final List<VaultEntry> shown = visibleEntries(<VaultEntry>[
        entry('.git', directory: true),
        entry('.plumo', directory: true),
        entry('.gitignore'),
        entry('Notes', directory: true),
        entry('Welcome.md'),
      ]);
      expect(shown.map((VaultEntry e) => e.path.name), <String>[
        'Notes',
        'Welcome.md',
      ]);
      expect(isIndexedNotePath(VaultPath.parse('.plumo/x.md')), isFalse);
      expect(isIndexedNotePath(VaultPath.parse('Code/.git/x.md')), isFalse);
      // But notes beside a nested repository's .git are ordinary notes.
      expect(isIndexedNotePath(VaultPath.parse('Code/readme.md')), isTrue);
    });
  });

  group('layout 1: .git inside the vault', () {
    test('a copy of the vault folder carries the history and the identity', () {
      final String v = makeVault('Vault');
      git(<String>['init', '-q', '-b', 'main'], cwd: v);
      write(v, '.plumo/vault.json', '{"id":"vault-1"}\n');
      git(<String>['add', '-A'], cwd: v);
      git(<String>['commit', '-qm', 'first'], cwd: v);

      final String copy = p.join(sandbox.path, 'Vault copy');
      _copyTree(v, copy);
      expect(status(<String>[], copy), isEmpty);
      expect(git(<String>['log', '--format=%s'], cwd: copy).trim(), 'first');
      // Two vaults on one device now claim the same identity.
      expect(
        File(p.join(copy, '.plumo', 'vault.json')).readAsStringSync(),
        contains('vault-1'),
      );
    });

    test('turning sync off by moving .git aside leaves every note', () {
      final String v = makeVault('Vault');
      git(<String>['init', '-q', '-b', 'main'], cwd: v);
      git(<String>['add', '-A'], cwd: v);
      git(<String>['commit', '-qm', 'first'], cwd: v);
      final String archive = p.join(dir('support'), 'vault-1.git');
      Directory(p.join(v, '.git')).renameSync(archive);
      expect(exists(v, 'Welcome.md') && exists(v, 'Projects/Plan.md'), isTrue);
      expect(exists(v, '.git'), isFalse);
      // Turning it back on: the history is intact.
      Directory(archive).renameSync(p.join(v, '.git'));
      expect(status(<String>[], v), isEmpty);
    });
  });

  group('layout 2: Git directory outside the vault', () {
    test('2a: command-line Git with --git-dir/--work-tree writes nothing '
        'into the vault', () {
      final String v = makeVault('Vault');
      final String gd2 = p.join(dir('support'), 'vault-1.git');
      git(<String>[
        'init',
        '-q',
        '--bare',
        '-b',
        'main',
        gd2,
      ], cwd: sandbox.path);
      git(<String>[
        '--git-dir=$gd2',
        'config',
        'core.bare',
        'false',
      ], cwd: sandbox.path);
      git(<String>[
        '--git-dir=$gd2',
        'config',
        'core.worktree',
        v,
      ], cwd: sandbox.path);
      git(<String>['--git-dir=$gd2', 'add', '-A'], cwd: v);
      git(<String>['--git-dir=$gd2', 'commit', '-qm', 'first'], cwd: v);
      expect(
        Directory(v).listSync().map((FileSystemEntity e) => p.basename(e.path)),
        unorderedEquals(<String>['Welcome.md', 'Projects']),
      );
      expect(status(<String>['--git-dir=$gd2'], v), isEmpty);
      // An external tool in the vault finds no repository.
      expect(
        git(<String>['status'], cwd: v, allowFail: true),
        startsWith('ERROR'),
      );
    });

    test('2a with git2dart: init with a separate working tree', () {
      final String v = makeVault('Vault');
      final String gd2 = p.join(dir('support'), 'vault-1.git');
      final g2.Repository repo = g2.Repository.init(
        path: gd2,
        workdirPath: v,
        flags: <g2.GitRepositoryInit>{
          g2.GitRepositoryInit.mkpath,
          g2.GitRepositoryInit.noDotGitDir,
        },
        initialHead: 'main',
      );
      final bool wroteGitFile = exists(v, '.git');
      // ignore: avoid_print
      print(
        'git2dart wrote a .git file into the vault: $wroteGitFile '
        '(${wroteGitFile ? File(p.join(v, '.git')).readAsStringSync().trim() : '-'})',
      );
      final List<String> st = <String>[
        for (final RawStatusEntry e in rawStatus(
          repo,
          StatusOptionsMode.explicitFlags,
        ))
          porcelainOf(e),
      ]..sort();
      repo.free();
      expect(st, <String>['?? Projects/Plan.md', '?? Welcome.md']);
      // Reopened from the Git directory alone, it finds its working tree.
      final g2.Repository again = g2.Repository.open(gd2);
      expect(p.equals(again.workdir, v), isTrue);
      again.free();
      // And command-line Git reads it from the Git directory.
      expect(status(<String>['--git-dir=$gd2'], v), <String>[
        '?? Projects/Plan.md',
        '?? Welcome.md',
      ]);
    });

    test('2a with git2dart without a .git file: bare init, then '
        'core.worktree', () {
      final String v = makeVault('Vault');
      final String gd2 = p.join(dir('support'), 'vault-1.git');
      g2.Repository.init(path: gd2, bare: true, initialHead: 'main').free();
      final g2.Repository setUp = g2.Repository.open(gd2);
      setUp.config['core.bare'] = false;
      setUp.config['core.worktree'] = v;
      setUp.free();
      final g2.Repository repo = g2.Repository.open(gd2);
      expect(p.equals(repo.workdir, v), isTrue);
      final List<String> st = <String>[
        for (final RawStatusEntry e in rawStatus(
          repo,
          StatusOptionsMode.explicitFlags,
        ))
          porcelainOf(e),
      ]..sort();
      repo.free();
      expect(exists(v, '.git'), isFalse);
      expect(st, <String>['?? Projects/Plan.md', '?? Welcome.md']);
    });

    test('2a with git_dart: Repository.at with an explicit working tree', () {
      final String v = makeVault('Vault');
      final String gd2 = p.join(dir('support'), 'vault-1.git');
      git(<String>[
        'init',
        '-q',
        '--bare',
        '-b',
        'main',
        gd2,
      ], cwd: sandbox.path);
      git(<String>[
        '--git-dir=$gd2',
        'config',
        'core.bare',
        'false',
      ], cwd: sandbox.path);
      final gd.Repository repo = gd.Repository.at(gd2, workTree: v);
      repo.hooks = gd.HookRunner.none;
      repo.stage('Welcome.md');
      repo.stage('Projects/Plan.md');
      repo.commitIndex(
        message: 'first',
        author: const gd.Identity(
          name: 'Spike',
          email: 'spike@example.invalid',
          seconds: 1763769600,
          timezone: '+0000',
        ),
      );
      repo.close();
      expect(exists(v, '.git'), isFalse);
      // Command-line Git needs to be told the working tree (git_dart did not
      // record core.worktree), then agrees the tree is clean.
      expect(status(<String>['--git-dir=$gd2', '--work-tree=$v'], v), isEmpty);
    });

    test('2b: --separate-git-dir leaves a .git file that tools follow', () {
      final String v = makeVault('Vault');
      final String gd2 = p.join(dir('support'), 'vault-1.git');
      git(<String>[
        'init',
        '-q',
        '-b',
        'main',
        '--separate-git-dir=$gd2',
        v,
      ], cwd: sandbox.path);
      expect(File(p.join(v, '.git')).readAsStringSync(), startsWith('gitdir:'));
      expect(status(<String>[], v), <String>[
        '?? Projects/Plan.md',
        '?? Welcome.md',
      ]);
    });

    test(
      'a moved vault: the Git directory points at a missing working tree',
      () {
        final String v = makeVault('Vault');
        final String gd2 = p.join(dir('support'), 'vault-1.git');
        git(<String>[
          'init',
          '-q',
          '--bare',
          '-b',
          'main',
          gd2,
        ], cwd: sandbox.path);
        git(<String>[
          '--git-dir=$gd2',
          'config',
          'core.bare',
          'false',
        ], cwd: sandbox.path);
        git(<String>[
          '--git-dir=$gd2',
          'config',
          'core.worktree',
          v,
        ], cwd: sandbox.path);
        git(<String>['--git-dir=$gd2', 'add', '-A'], cwd: v);
        git(<String>['--git-dir=$gd2', 'commit', '-qm', 'first'], cwd: v);
        Directory(v).renameSync(p.join(sandbox.path, 'Vault moved'));

        final String cli = git(
          <String>['--git-dir=$gd2', 'status', '--porcelain'],
          cwd: sandbox.path,
          allowFail: true,
        );
        Object? libgit2Result;
        try {
          final g2.Repository repo = g2.Repository.open(gd2);
          libgit2Result = <String>[
            for (final RawStatusEntry e in rawStatus(
              repo,
              StatusOptionsMode.explicitFlags,
            ))
              porcelainOf(e),
          ];
          repo.free();
        } on Object catch (error) {
          libgit2Result = 'threw: $error';
        }
        // ignore: avoid_print
        print(
          'missing working tree: command-line Git: ${cli.trim()} | '
          'libgit2: $libgit2Result',
        );
        // Both refuse rather than report every note as deleted.
        expect(cli, startsWith('ERROR'));
        expect(libgit2Result, startsWith('threw'));
      },
    );

    test('a wrong working tree: another folder looks like a mass deletion', () {
      final String v = makeVault('Vault');
      final String other = dir('Other vault');
      write(other, 'Unrelated.md', 'u\n');
      final String gd2 = p.join(dir('support'), 'vault-1.git');
      git(<String>[
        'init',
        '-q',
        '--bare',
        '-b',
        'main',
        gd2,
      ], cwd: sandbox.path);
      git(<String>[
        '--git-dir=$gd2',
        'config',
        'core.bare',
        'false',
      ], cwd: sandbox.path);
      git(<String>['--git-dir=$gd2', '--work-tree=$v', 'add', '-A'], cwd: v);
      git(<String>[
        '--git-dir=$gd2',
        '--work-tree=$v',
        'commit',
        '-qm',
        'one',
      ], cwd: v);
      // The binding now points at the wrong folder.
      expect(
        status(<String>['--git-dir=$gd2', '--work-tree=$other'], other),
        <String>[' D Projects/Plan.md', ' D Welcome.md', '?? Unrelated.md'],
      );
    });
  });

  group('layout 2 with one remote for several vaults', () {
    /// A vault bound to its own Git directory, pushing to [branch] of a
    /// shared remote.
    void bindAndPush(
      String vault,
      String gitDir,
      String remote,
      String branch,
    ) {
      git(<String>[
        'init',
        '-q',
        '--bare',
        '-b',
        branch,
        gitDir,
      ], cwd: sandbox.path);
      git(<String>[
        '--git-dir=$gitDir',
        'config',
        'core.bare',
        'false',
      ], cwd: sandbox.path);
      git(<String>[
        '--git-dir=$gitDir',
        '--work-tree=$vault',
        'add',
        '-A',
      ], cwd: vault);
      git(<String>[
        '--git-dir=$gitDir',
        '--work-tree=$vault',
        'commit',
        '-qm',
        'first',
      ], cwd: vault);
      git(<String>[
        '--git-dir=$gitDir',
        'push',
        '-q',
        remote,
        'HEAD:refs/heads/$branch',
      ], cwd: sandbox.path);
    }

    test('each vault on its own branch: independent histories, one remote', () {
      final String remote = p.join(dir('remote'), 'notes.git');
      git(<String>[
        'init',
        '-q',
        '--bare',
        '-b',
        'main',
        remote,
      ], cwd: sandbox.path);
      final String personal = makeVault('Personal');
      final String work = dir('Work');
      write(work, 'Plan.md', '# Plan\n');
      final String support = dir('support');
      bindAndPush(personal, p.join(support, 'p.git'), remote, 'vaults/p');
      bindAndPush(work, p.join(support, 'w.git'), remote, 'vaults/w');

      // A second device lists the vaults the remote has, then takes one.
      final String branches = git(<String>[
        'ls-remote',
        '--heads',
        remote,
      ], cwd: sandbox.path);
      expect(branches, contains('refs/heads/vaults/p'));
      expect(branches, contains('refs/heads/vaults/w'));
      final String deviceB = dir('deviceB/Work');
      final String gitB = p.join(dir('deviceB-support'), 'w.git');
      git(<String>['init', '-q', '--bare', gitB], cwd: sandbox.path);
      git(<String>[
        '--git-dir=$gitB',
        'config',
        'core.bare',
        'false',
      ], cwd: sandbox.path);
      git(<String>[
        '--git-dir=$gitB',
        'fetch',
        '-q',
        remote,
        'refs/heads/vaults/w:refs/heads/vaults/w',
      ], cwd: sandbox.path);
      git(<String>[
        '--git-dir=$gitB',
        '--work-tree=$deviceB',
        'checkout',
        '-q',
        'vaults/w',
      ], cwd: deviceB);
      expect(exists(deviceB, 'Plan.md'), isTrue);
      expect(exists(deviceB, 'Welcome.md'), isFalse);

      // Stopping sync of Work on this device deletes nothing anywhere: the
      // binding goes, the notes and the remote branch stay.
      Directory(gitB).deleteSync(recursive: true);
      expect(exists(deviceB, 'Plan.md'), isTrue);
      expect(
        git(<String>['ls-remote', '--heads', remote], cwd: sandbox.path),
        contains('refs/heads/vaults/w'),
      );
    });
  });

  group('finding the repository', () {
    test('git_dart discovery walks up into a parent repository', () {
      final String parent = dir('Documents');
      git(<String>['init', '-q', '-b', 'main'], cwd: parent);
      write(parent, 'Taxes/2026.xlsx', 'private\n');
      final String v = p.join(parent, 'Vault');
      write(v, 'Welcome.md', '# Welcome\n');

      final gd.Repository found = gd.Repository.open(v);
      expect(p.equals(found.workTree!, parent), isTrue);
      expect(
        found
            .status(collapseUntrackedDirectories: false)
            .entries
            .map((gd.StatusEntry e) => e.path),
        contains('Taxes/2026.xlsx'),
      );
      found.close();
    });

    test('git2dart Repository.open does not walk up', () {
      final String parent = dir('Documents');
      git(<String>['init', '-q', '-b', 'main'], cwd: parent);
      final String v = p.join(parent, 'Vault');
      write(v, 'Welcome.md', '# Welcome\n');
      expect(() => g2.Repository.open(v), throwsA(anything));
    });

    test('command-line Git in the vault also walks up (external tools)', () {
      final String parent = dir('Documents');
      git(<String>['init', '-q', '-b', 'main'], cwd: parent);
      final String v = p.join(parent, 'Vault');
      write(v, 'Welcome.md', '# Welcome\n');
      expect(
        p.equals(
              git(<String>['rev-parse', '--show-toplevel'], cwd: v).trim(),
              parent.replaceAll(r'\', '/'),
            ) ||
            git(<String>['rev-parse', '--show-toplevel'], cwd: v).trim() ==
                parent.replaceAll(r'\', '/'),
        isTrue,
      );
    });
  });

  group('a nested repository inside a vault', () {
    String setUpNested() {
      final String v = makeVault('Vault');
      git(<String>['init', '-q', '-b', 'main'], cwd: v);
      final String code = p.join(v, 'Code');
      write(code, 'readme.md', '# Code notes\n');
      git(<String>['init', '-q', '-b', 'main'], cwd: code);
      git(<String>['add', '-A'], cwd: code);
      git(<String>['commit', '-qm', 'inner'], cwd: code);
      return v;
    }

    test('command-line Git: the folder is one opaque entry; adding it '
        'records a link, not the notes', () {
      final String v = setUpNested();
      expect(status(<String>[], v), contains('?? Code/'));
      final String addNote = git(
        <String>['add', 'Code/readme.md'],
        cwd: v,
        allowFail: true,
      );
      // ignore: avoid_print
      print('git add Code/readme.md: ${addNote.trim()}');
      git(<String>['add', 'Code'], cwd: v, allowFail: true);
      final String staged = git(<String>['ls-files', '-s'], cwd: v);
      // ignore: avoid_print
      print('index after git add Code: ${staged.trim()}');
      expect(staged, contains('160000'));
      expect(staged, isNot(contains('Code/readme.md')));
    });

    test('git2dart and git_dart: what status says about it', () {
      final String v = setUpNested();
      final g2.Repository r2 = g2.Repository.open(v);
      final List<String> libgit2 = <String>[
        for (final RawStatusEntry e in rawStatus(
          r2,
          StatusOptionsMode.explicitFlags,
        ))
          porcelainOf(e),
      ]..sort();
      r2.free();
      final gd.Repository rd = gd.Repository.open(v)
        ..hooks = gd.HookRunner.none;
      final List<String> gitDart =
          rd
              .status(collapseUntrackedDirectories: false)
              .entries
              .map((gd.StatusEntry e) => e.toString())
              .toList()
            ..sort();
      rd.close();
      // ignore: avoid_print
      print('nested repository status: libgit2 $libgit2 | git_dart $gitDart');
      expect(libgit2, contains('?? Code/'));
    });
  });

  group('layout 3: parent repository containing the vault', () {
    test('everything beside the vault is untracked and one add away', () {
      final String parent = dir('Documents');
      write(parent, 'Taxes/2026.xlsx', 'private\n');
      write(parent, 'Vault/Welcome.md', '# Welcome\n');
      git(<String>['init', '-q', '-b', 'main'], cwd: parent);
      expect(status(<String>[], parent), <String>[
        '?? Taxes/2026.xlsx',
        '?? Vault/Welcome.md',
      ]);
      git(<String>['add', '-A'], cwd: parent);
      expect(
        git(<String>['ls-files'], cwd: parent),
        contains('Taxes/2026.xlsx'),
      );
    });

    test(
      'an allow-list .gitignore keeps only named folders (not in git_dart)',
      () {
        final String parent = dir('Workspace');
        write(parent, 'Taxes/2026.xlsx', 'private\n');
        write(parent, 'Personal/Welcome.md', '# Welcome\n');
        write(parent, 'Work/Plan.md', '# Plan\n');
        write(parent, 'stray.md', 'not a vault\n');
        write(parent, '.plumo/workspace.json', '{}\n');
        write(
          parent,
          '.gitignore',
          '/*\n!/.gitignore\n!/.plumo/\n!/Personal/\n!/Work/\n',
        );
        git(<String>['init', '-q', '-b', 'main'], cwd: parent);
        const List<String> expected = <String>[
          '?? .gitignore',
          '?? .plumo/workspace.json',
          '?? Personal/Welcome.md',
          '?? Work/Plan.md',
        ];
        expect(status(<String>[], parent), expected);

        final g2.Repository r2 = g2.Repository.open(parent);
        final List<String> libgit2 = <String>[
          for (final RawStatusEntry e in rawStatus(
            r2,
            StatusOptionsMode.explicitFlags,
          ))
            if (!porcelainOf(e).startsWith('!!')) porcelainOf(e),
        ]..sort();
        r2.free();
        // ignore: avoid_print
        print('allow-list: libgit2 $libgit2');
        expect(libgit2, expected);

        final gd.Repository rd = gd.Repository.at(
          p.join(parent, '.git'),
          workTree: parent,
        )..hooks = gd.HookRunner.none;
        final List<String> gitDart =
            rd
                .status(collapseUntrackedDirectories: false)
                .entries
                .map((gd.StatusEntry e) => e.toString())
                .toList()
              ..sort();
        rd.close();
        // ignore: avoid_print
        print('allow-list: git_dart $gitDart');
        // git_dart 0.4.0 does not re-include negated folders: every vault
        // under the allow-list would silently drop out of sync.
        expect(gitDart, <String>['?? .gitignore']);
      },
    );
  });

  group('layout 4: shared workspace with several vaults', () {
    /// A bare remote and two devices with Personal and Work.
    ({String a, String b}) twoDevices() {
      final String remote = p.join(dir('remote'), 'notes.git');
      git(<String>[
        'init',
        '-q',
        '--bare',
        '-b',
        'main',
        remote,
      ], cwd: sandbox.path);
      final String a = dir('deviceA');
      git(<String>['clone', '-q', remote, '.'], cwd: a);
      write(a, 'Personal/Diary.md', '# Diary\n');
      write(a, 'Work/Plan.md', '# Plan\n');
      git(<String>['add', '-A'], cwd: a);
      git(<String>['commit', '-qm', 'two vaults'], cwd: a);
      git(<String>['push', '-q', 'origin', 'main'], cwd: a);
      final String b = dir('deviceB');
      git(<String>['clone', '-q', remote, '.'], cwd: b);
      return (a: a, b: b);
    }

    test(
      'removing one vault from sync on one device deletes it on the other',
      () {
        final ({String a, String b}) d = twoDevices();
        // Device A stops syncing Work the Git way: untrack it, keep the files.
        git(<String>['rm', '-r', '-q', '--cached', 'Work'], cwd: d.a);
        write(d.a, '.gitignore', '/Work/\n');
        git(<String>['add', '.gitignore'], cwd: d.a);
        git(<String>['commit', '-qm', 'stop syncing Work'], cwd: d.a);
        git(<String>['push', '-q', 'origin', 'main'], cwd: d.a);
        expect(exists(d.a, 'Work/Plan.md'), isTrue);

        git(<String>['pull', '-q', '--ff-only'], cwd: d.b);
        // Device B never asked for this, and its Work notes are gone.
        expect(exists(d.b, 'Work/Plan.md'), isFalse);
      },
    );

    test('a device-local sparse checkout removes the vault from that disk', () {
      final ({String a, String b}) d = twoDevices();
      git(<String>[
        'sparse-checkout',
        'set',
        '--no-cone',
        '/*',
        '!/Work/',
      ], cwd: d.b);
      expect(exists(d.b, 'Work/Plan.md'), isFalse);
      expect(exists(d.b, 'Personal/Diary.md'), isTrue);
    });

    test('a conflict in one vault stops the merge for every vault', () {
      final ({String a, String b}) d = twoDevices();
      write(d.a, 'Work/Plan.md', '# Plan\nA\n');
      write(d.a, 'Personal/Diary.md', '# Diary\nfrom A\n');
      git(<String>['commit', '-qam', 'A'], cwd: d.a);
      git(<String>[
        'push',
        '-q',
        'origin',
        'main',
      ], cwd: d.b.isEmpty ? d.a : d.a);
      write(d.b, 'Work/Plan.md', '# Plan\nB\n');
      git(<String>['commit', '-qam', 'B'], cwd: d.b);
      git(<String>['fetch', '-q'], cwd: d.b);
      final String merge = git(
        <String>['merge', 'origin/main'],
        cwd: d.b,
        allowFail: true,
      );
      expect(merge, startsWith('ERROR'));
      // Personal merged cleanly in the working tree but is not committed:
      // nothing can be pushed until Work is resolved.
      expect(status(<String>[], d.b), <String>[
        'M  Personal/Diary.md',
        'UU Work/Plan.md',
      ]);
    });
  });
}

void _copyTree(String from, String to) {
  for (final FileSystemEntity e in Directory(from).listSync(recursive: true)) {
    final String rel = p.relative(e.path, from: from);
    final String target = p.join(to, rel);
    if (e is Directory) {
      Directory(target).createSync(recursive: true);
    } else if (e is File) {
      Directory(p.dirname(target)).createSync(recursive: true);
      e.copySync(target);
    }
  }
}
