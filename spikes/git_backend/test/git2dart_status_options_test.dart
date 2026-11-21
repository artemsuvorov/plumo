// M5 slice 2: reproduces git2dart 0.5.6's missing untracked files (found in
// M1) and checks the suspected cause, instead of assuming it.
//
// Suspected cause: `Repository.status` passes options built with
// `git_status_options_init` and nothing else, so `flags` is 0, while a null
// options pointer would give libgit2's defaults, which include untracked
// files. The tests state what is observed today; if a later git2dart fixes
// the bug, the first group fails and says so.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart';
import 'package:git_backend/git2dart_backend.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late Git2dartBackend backend;

  void write(String path, String text) {
    final File f = File(p.joinAll(<String>[root.path, ...path.split('/')]));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(text);
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('plumo_m5_status_');
    backend = Git2dartBackend()..init(root.path, ignoreCase: true);
    write('tracked.md', 'one\n');
    write('.gitignore', '*.tmp\n');
    backend.stage('tracked.md');
    backend.stage('.gitignore');
    backend.commit('base');
    write('tracked.md', 'one\ntwo\n');
    write('untracked.md', 'u\n');
    write('Folder/nested.md', 'n\n');
    write('scratch.tmp', 't\n');
  });

  tearDown(() {
    backend.close();
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // libgit2 may still hold a handle on Windows.
    }
  });

  Set<String> paths(StatusOptionsMode mode) => <String>{
    for (final RawStatusEntry e in rawStatus(backend.repository, mode))
      porcelainOf(e),
  };

  group('reproduction', () {
    test('git2dart Repository.status omits untracked files', () {
      final Map<String, Set<GitStatus>> status = backend.repository.status;
      expect(status.keys, contains('tracked.md'));
      expect(status.keys, isNot(contains('untracked.md')));
      expect(status.keys, isNot(contains('Folder/nested.md')));
    });

    test('statusFile still reports an untracked file (the M1 workaround)', () {
      expect(backend.repository.statusFile('untracked.md'), <GitStatus>{
        GitStatus.wtNew,
      });
    });
  });

  group('cause', () {
    test('git_status_options_init leaves flags at 0', () {
      expect(Git2dartBackend.initializedStatusFlags(), 0);
    });

    test('initialized options without flags: untracked files are missing', () {
      expect(paths(StatusOptionsMode.initializedOnly), <String>{
        ' M tracked.md',
      });
    });

    test('a null options pointer: libgit2 defaults include them', () {
      // GIT_STATUS_OPT_DEFAULTS: untracked, ignored, and recursion into
      // untracked folders.
      expect(paths(StatusOptionsMode.nullPointer), <String>{
        ' M tracked.md',
        '?? untracked.md',
        '?? Folder/nested.md',
        '!! scratch.tmp',
      });
    });

    test('explicit flags (the spike workaround) match command-line Git', () {
      expect(paths(StatusOptionsMode.explicitFlags), <String>{
        ' M tracked.md',
        '?? untracked.md',
        '?? Folder/nested.md',
        '!! scratch.tmp',
      });
    });
  });
}
