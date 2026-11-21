// M5 slice 2 on a device: the same local-operation matrix as
// test/local_matrix_test.dart, for git2dart and git_dart, in app-private
// storage (ADR-007). There is no command-line Git on Android, so the
// expected states are the ones command-line Git confirmed on the Windows
// host; app storage is case-sensitive, so the case-sensitive variant of the
// case-only rename runs instead.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart';
import 'package:git_backend/git2dart_backend.dart';
import 'package:git_backend/git_dart_backend.dart';
import 'package:git_backend/known_problems.dart';
import 'package:git_backend/local_backend.dart';
import 'package:git_backend/matrix_runner.dart';
import 'package:git_backend/scenarios.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory parent;
  late bool caseInsensitive;

  setUpAll(() async {
    await PlatformSpecific.initialize();
    final Directory docs = await getApplicationDocumentsDirectory();
    parent = Directory('${docs.path}/m5_matrix')..createSync(recursive: true);
    caseInsensitive = fileSystemIgnoresCase(parent);
    // ignore: avoid_print
    print('PLUMO_M5 case-insensitive file system: $caseInsensitive');
  });

  final Map<String, LocalGitBackend Function()> candidates =
      <String, LocalGitBackend Function()>{
        'git2dart': Git2dartBackend.new,
        'git_dart': GitDartBackend.new,
      };

  for (final MapEntry<String, LocalGitBackend Function()> candidate
      in candidates.entries) {
    group(candidate.key, () {
      for (final Scenario scenario in scenarios()) {
        testWidgets(scenario.name, (WidgetTester tester) async {
          if (!scenario.when(caseInsensitive)) {
            return;
          }
          final ScenarioResult result = runScenario(
            backend: candidate.value(),
            scenario: scenario,
            parent: parent,
            caseInsensitive: caseInsensitive,
          );
          // ignore: avoid_print
          print('PLUMO_M5 $result');
          expect(
            result.problems,
            knownProblems[candidate.key]?[scenario.name] ?? isEmpty,
          );
        });
      }
    });
  }
}
