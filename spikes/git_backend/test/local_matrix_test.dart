// M5 slice 2 on the Windows host: the local-operation matrix with
// command-line Git as the reference, then git2dart and git_dart.
//
// Each candidate is checked twice at every step: against the expected state,
// and by reading the repository it wrote with command-line Git.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git_backend/cli_git_backend.dart';
import 'package:git_backend/git2dart_backend.dart';
import 'package:git_backend/git_dart_backend.dart';
import 'package:git_backend/local_backend.dart';
import 'package:git_backend/matrix_runner.dart';
import 'package:git_backend/scenarios.dart';

/// git_dart 0.4.0's defects in the matrix, recorded in
/// docs/spikes/M5-git-backend.md and isolated in git_dart_findings_test.dart.
const Map<String, Map<String, List<String>>> _known =
    <String, Map<String, List<String>>>{
      'git_dart': <String, List<String>>{
        // core.ignorecase is not read.
        'case-only rename on a case-insensitive file system': <String>[
          'status check 1: expected [], got [?? note.md]',
        ],
        // An empty index is taken to mean nothing is staged.
        'status through add, commit, and later changes': <String>[
          'Commit threw: Bad state: nothing is staged',
        ],
      },
    };

void main() {
  late Directory temp;
  late CliGitBackend reference;
  late bool caseInsensitive;

  setUpAll(() {
    temp = Directory.systemTemp.createTempSync('plumo_m5_matrix_');
    final File empty = File('${temp.path}${Platform.pathSeparator}empty.cfg')
      ..writeAsStringSync('');
    reference = CliGitBackend(empty.path);
    caseInsensitive = fileSystemIgnoresCase(temp);
  });

  tearDownAll(() {
    try {
      temp.deleteSync(recursive: true);
    } on FileSystemException {
      // See matrix_runner.dart.
    }
  });

  final Map<String, LocalGitBackend Function()> candidates =
      <String, LocalGitBackend Function()>{
        'command-line Git (reference)': () => reference,
        'git2dart': Git2dartBackend.new,
        'git_dart': GitDartBackend.new,
      };

  for (final MapEntry<String, LocalGitBackend Function()> candidate
      in candidates.entries) {
    group(candidate.key, () {
      for (final Scenario scenario in scenarios()) {
        test(scenario.name, () {
          if (!scenario.when(caseInsensitive)) {
            markTestSkipped('not this file system');
            return;
          }
          final LocalGitBackend backend = candidate.value();
          final ScenarioResult result = runScenario(
            backend: backend,
            scenario: scenario,
            parent: temp,
            caseInsensitive: caseInsensitive,
            reference: reference,
          );
          // ignore: avoid_print
          print(result);
          // ignore: avoid_print
          print('  config written by init: ${backend.configWrittenByInit}');
          // Known defects are pinned exactly, so a change in either
          // direction (fixed, or failing differently) fails the test.
          expect(
            result.problems,
            _known[candidate.key]?[scenario.name] ?? isEmpty,
          );
        });
      }
    });
  }
}
