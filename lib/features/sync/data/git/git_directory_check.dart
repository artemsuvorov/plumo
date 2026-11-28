/// The Git provider's validation of its data in a root (ADR-016, section
/// 1: "with Git, that each repository opens and its recorded commits
/// exist"). Reads only, on a short-lived isolate: the caller's isolate never
/// calls git2dart (ADR-014, section 4).
library;

import 'dart:io';
import 'dart:isolate';

import 'package:git2dart/git2dart.dart' as g2;
import 'package:path/path.dart' as p;

/// One Git directory a binding names, and what it must contain.
typedef GitDirectoryExpectation = ({
  String name,
  String gitDir,
  String target,
  List<String> revisions,
});

/// Name to reason, for every Git directory that does not open as a bare
/// repository on its target, or lacks one of its recorded revisions.
Future<Map<String, String>> gitDirectoryProblems(
  List<GitDirectoryExpectation> expected,
) {
  if (expected.isEmpty) {
    return Future<Map<String, String>>.value(const <String, String>{});
  }
  return Isolate.run(
    () => <String, String>{
      for (final GitDirectoryExpectation e in expected)
        if (_problemOf(e) case final String problem) e.name: problem,
    },
  );
}

String? _problemOf(GitDirectoryExpectation e) {
  if (!Directory(e.gitDir).existsSync()) {
    return 'its Git directory is missing';
  }
  final g2.Repository repo;
  try {
    repo = g2.Repository.openBare(e.gitDir);
  } on Object catch (error) {
    return 'its Git directory does not open: $error';
  }
  try {
    if (!repo.isBare) {
      return 'its Git directory is not bare';
    }
    final String head = File(p.join(e.gitDir, 'HEAD')).readAsStringSync();
    if (head.trim() != 'ref: refs/heads/${e.target}') {
      return 'its Git directory is not on ${e.target}';
    }
    for (final String id in e.revisions) {
      try {
        g2.Commit.lookup(repo: repo, oid: g2.Oid.fromSHA(repo, id));
      } on Object {
        return 'its Git directory lacks the recorded revision $id';
      }
    }
    return null;
  } finally {
    repo.free();
  }
}
