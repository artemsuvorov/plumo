import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/sync/data/git/git_vault_repository.dart';

import '../../support/git_fixtures.dart';

void main() {
  test('staging 2000 notes in one folder is not quadratic', () {
    final ({String vault, String gitDir}) paths = vaultAndGitDir(
      tempFolder('timing'),
    );
    final GitVaultRepository repo = GitVaultRepository.create(
      gitDir: paths.gitDir,
      vaultRoot: paths.vault,
      target: 'vaults/timing',
    );
    addTearDown(repo.close);
    final List<String> notes = <String>[
      for (int i = 0; i < 2000; i++) 'n$i.md',
    ];
    for (final String n in notes) {
      writeText(paths.vault, n, '$n\n');
    }

    final Stopwatch watch = Stopwatch()..start();
    repo.stage(notes);
    watch.stop();

    // ignore: avoid_print
    print('PLUMO_STAGE_2000 ${watch.elapsedMilliseconds} ms');
    expect(repo.changes(), hasLength(2000), reason: 'staged, not recorded');
    // Catches quadratic staging (minutes), not a benchmark: 8.5 s locally.
    expect(watch.elapsed, lessThan(const Duration(seconds: 60)));
  });
}
