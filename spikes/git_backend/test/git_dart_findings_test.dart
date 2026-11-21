// M5 slice 2: git_dart checks outside the shared matrix.
//
// 1. Hooks: git_dart runs a repository's hooks unless told not to. A vault
//    repository must never run scripts, so the spike turns them off; these
//    tests show that the default is to run them and that `HookRunner.none`
//    stops them.
// 2. The two matrix failures, isolated: core.ignorecase is not honored, and
//    committing the deletion of the last file is refused.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git_backend/cli_git_backend.dart';
import 'package:git_backend/git2dart_backend.dart';
import 'package:git_backend/git_dart_backend.dart';
import 'package:git_backend/local_backend.dart';
import 'package:git_dart/git_dart.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late File emptyConfig;

  void write(String path, String text) {
    final File f = File(p.joinAll(<String>[root.path, ...path.split('/')]));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(text);
  }

  bool exists(String path) =>
      File(p.joinAll(<String>[root.path, ...path.split('/')])).existsSync();

  setUp(() {
    root = Directory.systemTemp.createTempSync('plumo_m5_gitdart_');
    emptyConfig = File('${root.path}.cfg')..writeAsStringSync('');
  });

  tearDown(() {
    try {
      root.deleteSync(recursive: true);
      emptyConfig.deleteSync();
    } on FileSystemException {
      // A handle may still be open on Windows.
    }
  });

  /// A pre-commit hook that leaves a marker file and then fails the commit.
  void installFailingHook() {
    write(
      '.git/hooks/pre-commit',
      '#!/bin/sh\necho ran > "\$(git rev-parse --show-toplevel)/hook-ran"\n'
          'exit 1\n',
    );
  }

  group('hooks', () {
    test('a repository opened plainly would run its hooks (the default)', () {
      Repository.init(root.path).close();
      final Repository plain = Repository.open(root.path);
      expect(identical(plain.hooks, HookRunner.disk), isTrue);
      plain.close();
    });

    test('with HookRunner.none a failing pre-commit hook does not run', () {
      final GitDartBackend backend = GitDartBackend()
        ..init(root.path, ignoreCase: true);
      expect(identical(backend.hooks, HookRunner.none), isTrue);
      installFailingHook();
      write('a.md', 'a\n');
      backend.stage('a.md');
      backend.commit('one');
      expect(exists('hook-ran'), isFalse);
      expect(backend.status(), isEmpty);
      backend.close();

      // Reopened the way the spike opens repositories: still off.
      final GitDartBackend again = GitDartBackend()..open(root.path);
      write('b.md', 'b\n');
      again.stage('b.md');
      again.commit('two');
      expect(exists('hook-ran'), isFalse);
      again.close();
    });

    test('control: with the default runner the same hook runs', () {
      final GitDartBackend backend = GitDartBackend()
        ..init(root.path, ignoreCase: true);
      backend.close();
      installFailingHook();
      final Repository plain = Repository.open(root.path);
      write('a.md', 'a\n');
      plain.stage('a.md');
      Object? failure;
      try {
        plain.commitIndex(
          message: 'one',
          author: const Identity(
            name: spikeName,
            email: spikeEmail,
            seconds: spikeTime,
            timezone: '+0000',
          ),
        );
      } on Object catch (error) {
        failure = error;
      }
      plain.close();
      // On Windows the hook needs a POSIX shell; record what happened
      // rather than assume one is there.
      // ignore: avoid_print
      print('default runner: hook-ran=${exists('hook-ran')} failure=$failure');
      expect(exists('hook-ran') || failure != null, isTrue);
    });
  });

  group('core.ignorecase', () {
    test('git_dart reports a case-only rename as untracked', () {
      final GitDartBackend backend = GitDartBackend()
        ..init(root.path, ignoreCase: true);
      write('Note.md', 'n\n');
      backend.stage('Note.md');
      backend.commit('note');
      File(p.join(root.path, 'Note.md'))
          .renameSync(p.join(root.path, 'note.md'));
      expect(backend.status(), <String>['?? note.md']);
      backend.close();
    });

    test('staging the new case alone: what each backend puts in the index', () {
      final Map<String, List<String>> indexes = <String, List<String>>{};
      final Map<String, List<String>> statuses = <String, List<String>>{};
      for (final LocalGitBackend backend in <LocalGitBackend>[
        CliGitBackend(emptyConfig.path),
        Git2dartBackend(),
        GitDartBackend(),
      ]) {
        final Directory repo = root.createTempSync('case_');
        backend.init(repo.path, ignoreCase: true);
        File(p.join(repo.path, 'Note.md')).writeAsStringSync('n\n');
        backend.stage('Note.md');
        backend.commit('note');
        File(p.join(repo.path, 'Note.md'))
            .renameSync(p.join(repo.path, 'note.md'));
        backend.stage('note.md');
        indexes[backend.name] = backend.indexPaths();
        statuses[backend.name] = backend.status();
        backend.close();
      }
      // ignore: avoid_print
      print('index after staging only note.md: $indexes');
      // ignore: avoid_print
      print('status: $statuses');
      // Command-line Git keeps the one entry under its old case.
      expect(indexes['git (command line)'], <String>['Note.md']);
      // git_dart adds a second entry that differs only in case: a tree that
      // cannot be checked out on a case-insensitive file system.
      expect(indexes['git_dart'], <String>['Note.md', 'note.md']);
    });
  });

  group('deleting the last file', () {
    test('commitIndex refuses an empty index unless allowEmpty is set', () {
      final GitDartBackend backend = GitDartBackend()
        ..init(root.path, ignoreCase: true);
      write('only.md', 'o\n');
      backend.stage('only.md');
      backend.commit('one');
      File(p.join(root.path, 'only.md')).deleteSync();
      backend.stageRemoval('only.md');
      expect(backend.status(), <String>['D  only.md']);
      expect(() => backend.commit('gone'), throwsStateError);

      // Workaround: allowEmpty, after checking status that something is
      // staged. Command-line Git then sees an empty tree.
      backend.repository.commitIndex(
        message: 'gone',
        allowEmpty: true,
        author: const Identity(
          name: spikeName,
          email: spikeEmail,
          seconds: spikeTime,
          timezone: '+0000',
        ),
      );
      expect(backend.status(), isEmpty);
      backend.close();
      final CliGitBackend cli = CliGitBackend(emptyConfig.path);
      expect(cli.statusOf(root.path), isEmpty);
      expect(cli.blobOf(root.path, 'HEAD:only.md'), isNull);
    });
  });
}
