// M5 slice 2: runs one scenario against one backend and reports every
// difference from the expected states, instead of stopping at the first, so
// the results document says everything that was wrong.

import 'dart:io';
import 'dart:typed_data';

import 'cli_git_backend.dart';
import 'local_backend.dart';
import 'scenarios.dart';

final class ScenarioResult {
  ScenarioResult(this.backend, this.scenario);

  final String backend;
  final String scenario;
  final List<String> problems = <String>[];

  bool get passed => problems.isEmpty;

  @override
  String toString() => passed
      ? 'PASS $backend: $scenario'
      : 'FAIL $backend: $scenario\n  ${problems.join('\n  ')}';
}

/// Runs [scenario] in a new repository under [parent]. When [reference] is
/// given (the Windows host), command-line Git also reads the repository the
/// backend wrote at every check, so a candidate cannot pass with a
/// repository real Git sees differently.
ScenarioResult runScenario({
  required LocalGitBackend backend,
  required Scenario scenario,
  required Directory parent,
  required bool caseInsensitive,
  CliGitBackend? reference,
}) {
  final ScenarioResult result = ScenarioResult(backend.name, scenario.name);
  final Directory root = parent.createTempSync('repo_');
  try {
    backend.init(root.path, ignoreCase: caseInsensitive);
    int check = 0;
    for (final Step step in scenario.steps) {
      try {
        switch (step) {
          case Write() || Delete() || Rename():
            applyToWorkTree(root.path, step);
          case Stage(:final String path):
            backend.stage(path);
          case StageRemoval(:final String path):
            backend.stageRemoval(path);
          case Commit(:final String message):
            backend.commit(message);
          case Expect(:final List<StatusLine> lines):
            check++;
            final List<StatusLine> expected = backend.reportsIgnored
                ? lines
                : lines.where((StatusLine l) => !l.startsWith('!!')).toList();
            _compare(result, 'status check $check', expected, backend.status());
            if (reference != null && reference != backend) {
              _compare(
                result,
                'status check $check as command-line Git reads it',
                lines,
                reference.statusOf(root.path),
              );
            }
          case ExpectBlob(
            :final String path,
            :final Uint8List bytes,
            :final Uint8List staged,
          ):
            _bytes(result, 'HEAD:$path', bytes, backend.headBlob(path));
            _bytes(result, 'index:$path', staged, backend.indexBlob(path));
            if (reference != null && reference != backend) {
              _bytes(
                result,
                'HEAD:$path as command-line Git reads it',
                bytes,
                reference.blobOf(root.path, 'HEAD:$path'),
              );
              _bytes(
                result,
                'index:$path as command-line Git reads it',
                staged,
                reference.blobOf(root.path, ':$path'),
              );
            }
          case ExpectNotInHead(:final String path):
            if (backend.headBlob(path) != null) {
              result.problems.add('HEAD still has $path');
            }
            if (reference != null &&
                reference != backend &&
                reference.blobOf(root.path, 'HEAD:$path') != null) {
              result.problems.add('command-line Git sees $path in HEAD');
            }
        }
      } on Object catch (error) {
        result.problems.add('${step.runtimeType} threw: $error');
        break;
      }
    }
  } finally {
    try {
      backend.close();
    } on Object {
      // Nothing to report: the repository may not have opened.
    }
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // A library may still hold a file open on Windows; temp is cleared
      // later.
    }
  }
  return result;
}

void _compare(
  ScenarioResult result,
  String what,
  List<StatusLine> expected,
  List<StatusLine> actual,
) {
  if (expected.join('\n') != actual.join('\n')) {
    result.problems.add('$what: expected $expected, got $actual');
  }
}

void _bytes(
  ScenarioResult result,
  String what,
  Uint8List expected,
  Uint8List? actual,
) {
  if (actual == null) {
    result.problems.add('$what: missing');
  } else if (actual.length != expected.length ||
      !Iterable<int>.generate(expected.length)
          .every((int i) => actual[i] == expected[i])) {
    result.problems.add(
      '$what: ${actual.length} bytes differ from the ${expected.length} '
      'written',
    );
  }
}
