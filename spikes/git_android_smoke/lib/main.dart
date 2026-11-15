// M1 spike: does git2dart (libgit2 over FFI) work on Android in a release
// build, on a repository in app-private storage (ADR-007)?
//
// Not part of the Plumo app. Remote operations are deferred to M5.
//
// First launch: init, write, status, add, commit, modify, commit again,
// free everything, reopen in-process, verify history.
// Later launches: reopen the repository left by the previous process and
// verify it, so "close and reopen" also covers a process restart.
//
// Every step prints a `PLUMO_GIT_SMOKE` line to logcat; the last one is
// `PLUMO_GIT_SMOKE RESULT: PASS` or `... FAIL: <reason>`.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:git2dart/git2dart.dart';
import 'package:path_provider/path_provider.dart';

final List<String> _log = <String>[];

void _step(String message) {
  _log.add(message);
  // print() reaches logcat in release builds as well.
  // ignore: avoid_print
  print('PLUMO_GIT_SMOKE $message');
}

void _check(bool condition, String what) {
  if (!condition) {
    throw StateError('check failed: $what');
  }
  _step('ok: $what');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  String result;
  try {
    await _run();
    result = 'PASS';
  } catch (error, stackTrace) {
    result = 'FAIL: $error';
    _step('stack: $stackTrace');
  }
  _step('RESULT: $result');
  runApp(_ResultApp(lines: List<String>.of(_log)));
}

Future<void> _run() async {
  await PlatformSpecific.initialize();
  _step('libgit2 ${Libgit2.version}, ${Platform.operatingSystemVersion}');

  final Directory documents = await getApplicationDocumentsDirectory();
  final String repoPath = '${documents.path}/Plumo/git-smoke';
  _step('repository path: $repoPath');

  // Written only after a fully successful first run.
  final File done = File('${documents.path}/Plumo/git-smoke.done');
  if (done.existsSync()) {
    _step('found repository from an earlier process; reopening');
    _verifyReopened(repoPath, expectedCommits: 2);
    return;
  }
  final Directory leftover = Directory(repoPath);
  if (leftover.existsSync()) {
    leftover.deleteSync(recursive: true);
  }

  final Signature author = Signature.create(
    name: 'Plumo Smoke',
    email: 'smoke@example.invalid',
  );

  // init
  final Repository repo = Repository.init(path: repoPath);
  _check(repo.isEmpty, 'new repository is empty');
  _check(!repo.isBare, 'repository has a working tree');

  // write a note and see it in status
  final File note = File('$repoPath/Hello.md');
  await note.writeAsString('# Hello\n\nFirst line.\n');
  // Finding: git2dart 0.5.6 `repo.status` passes status options with no
  // flags, so libgit2 omits untracked files from the list. Recorded, not
  // failed; per-file status does report them.
  _step(
    'finding: repo.status after adding an untracked file = ${repo.status} '
    '(untracked files are not listed)',
  );
  _check(
    repo.statusFile('Hello.md').contains(GitStatus.wtNew),
    'statusFile shows Hello.md as new',
  );

  // add + commit
  final Oid first = _commitAll(repo, author, 'Add Hello', parents: <Commit>[]);
  _check(repo.status.isEmpty, 'status is clean after first commit');

  // modify + commit
  await note.writeAsString('# Hello\n\nFirst line.\nSecond line.\n');
  _check(
    repo.status['Hello.md']?.contains(GitStatus.wtModified) ?? false,
    'status shows Hello.md as modified',
  );
  final Commit parent = Commit.lookup(repo: repo, oid: first);
  _commitAll(repo, author, 'Extend Hello', parents: <Commit>[parent]);
  parent.free();
  _check(repo.status.isEmpty, 'status is clean after second commit');

  // close
  repo.free();
  _step('repository freed');

  // reopen in this process
  _verifyReopened(repoPath, expectedCommits: 2);
  done.writeAsStringSync('ok');
}

Oid _commitAll(
  Repository repo,
  Signature author,
  String message, {
  required List<Commit> parents,
}) {
  final Index index = repo.index;
  index.add('Hello.md');
  index.write();
  final Oid treeOid = index.writeTree();
  final Tree tree = Tree.lookup(repo: repo, oid: treeOid);
  final Oid oid = Commit.create(
    repo: repo,
    updateRef: 'HEAD',
    author: author,
    committer: author,
    message: '$message\n',
    tree: tree,
    parents: parents,
  );
  tree.free();
  index.free();
  _step('committed "$message" as ${oid.sha}');
  return oid;
}

void _verifyReopened(String repoPath, {required int expectedCommits}) {
  final Repository repo = Repository.open(repoPath);
  _check(!repo.isEmpty, 'reopened repository has history');
  final Commit head = Commit.lookup(repo: repo, oid: repo.head.target);
  _check(head.message == 'Extend Hello\n', 'HEAD is the second commit');
  final RevWalk walker = RevWalk(repo)..pushHead();
  final List<Commit> history = walker.walk();
  _check(
    history.length == expectedCommits,
    'history has $expectedCommits commits',
  );
  _check(repo.status.isEmpty, 'reopened working tree is clean');
  _check(
    File('$repoPath/Hello.md').readAsStringSync().endsWith('Second line.\n'),
    'working tree file has the committed content',
  );
  for (final Commit commit in history) {
    commit.free();
  }
  walker.free();
  head.free();
  repo.free();
  _step('reopened repository freed');
}

class _ResultApp extends StatelessWidget {
  const _ResultApp({required this.lines});

  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('git2dart Android smoke test')),
        body: ListView(
          padding: const EdgeInsets.all(12),
          children: <Widget>[for (final String line in lines) Text(line)],
        ),
      ),
    );
  }
}
