// M5 slice 7: crash recovery of a sync step, with failures injected at every
// durable transition, on ADR-015's layout (a Git directory that is bare on
// disk in app support, the vault attached as the working tree in memory),
// for both candidates.
//
// For each failure point: the sync step crashes there; the "restarted" app
// (new storage and repository objects) recovers; recovery runs again and
// must find nothing left. The result must be the same as an uninterrupted
// sync: the branch at a merge commit of both sides whose tree equals
// `git merge-tree --write-tree`, a clean working tree, no record, no
// anchor ref, and nothing Git-related in the vault. A second crash during
// recovery must also converge.
//
// External modification: a touched note changed by another program between
// the crash and recovery is never overwritten. Recovery rolls back what sync
// had applied, keeps the record as blocked with both versions, and leaves
// the repository at its start.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:git_backend/history_readers.dart';
import 'package:git_backend/merge_inputs.dart';
import 'package:git_backend/plumo_sync_hooks.dart';
import 'package:git_backend/sync_apply.dart';
import 'package:git_backend/sync_recovery.dart';
import 'package:git_backend/sync_repositories.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/links/data/file_link_offer_store.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';

import 'support/sandbox.dart';

const String vaultId = 'v7k2m9q4x1c8d5f3';
const String branch = 'refs/heads/vaults/$vaultId';
const String body =
    '# Title\n\nA paragraph long enough for rename detection to work.\n'
    'Another line, so the similarity score means something.\n'
    'And a third line for good measure.\n';

late Sandbox s;

/// Device A in ADR-015's layout, and device B (an ordinary clone) whose
/// one-sided changes A has fetched. A also has a local commit.
final class Fixture {
  Fixture(this.gitDir, this.vault, this.recordDir);
  final String gitDir;
  final String vault;
  final String recordDir;

  String g(List<String> args) => s.git(<String>[
    '--git-dir=$gitDir',
    '--work-tree=$vault',
    ...args,
  ], cwd: vault);

  String? get local => g(<String>['rev-parse', branch]).trim();
  String get remote =>
      g(<String>['rev-parse', 'refs/remotes/origin/vaults/$vaultId']).trim();
}

Fixture setUpFixture() {
  final String remote = p.join(s.dir('remote'), 'vault.git');
  s.git(<String>['init', '-q', '--bare', '-b', 'vaults/$vaultId', remote]);
  final String support = s.dir('support');
  final String gitDir = p.join(support, 'sync', 'b1.git');
  s.git(<String>['init', '-q', '--bare', '-b', 'vaults/$vaultId', gitDir]);
  final String vault = s.dir('Vault');
  final Fixture f = Fixture(
    gitDir,
    vault,
    p.join(support, 'sync', 'b1.record'),
  );
  write(vault, 'Note.md', 'note\n');
  write(vault, 'Plan.md', 'plan\n');
  write(vault, 'Gone.md', 'gone soon\n');
  write(vault, 'Ren.md', body);
  write(vault, 'Untouched.md', 'untouched\n');
  write(vault, '.plumo/vault.json', '{"format": 1, "vaultId": "$vaultId"}\n');
  f.g(<String>['add', '-A']);
  f.g(<String>['commit', '-qm', 'base']);
  f.g(<String>['remote', 'add', 'origin', remote]);
  f.g(<String>['push', '-q', 'origin', 'HEAD:$branch']);

  final String b = s.dir('deviceB');
  s.git(<String>['clone', '-q', '-b', 'vaults/$vaultId', remote, '.'], cwd: b);
  write(b, 'Plan.md', 'plan\nedited on B\n');
  s.git(<String>['rm', '-q', 'Gone.md'], cwd: b);
  Directory(p.join(b, 'Moved')).createSync();
  s.git(<String>['mv', 'Ren.md', 'Moved/Ren.md'], cwd: b);
  File(p.join(b, 'New.md')).writeAsBytesSync(<int>[
    0xEF,
    0xBB,
    0xBF,
    ...'# New\r\nfrom B\r\n'.codeUnits,
  ]);
  s.git(<String>['add', '-A'], cwd: b);
  s.git(<String>['commit', '-qm', 'B'], cwd: b);
  s.git(<String>['push', '-q', 'origin', 'HEAD:$branch'], cwd: b);

  write(vault, 'Note.md', 'note\nedited on A\n');
  f.g(<String>['commit', '-qam', 'A']);
  f.g(<String>[
    'fetch',
    '-q',
    'origin',
    '$branch:refs/remotes/origin/vaults/$vaultId',
  ]);
  return f;
}

SyncRepository repoFor(String candidate, Fixture f) => candidate == 'git2dart'
    ? Git2dartSyncRepo(gitDir: f.gitDir, workTree: f.vault)
    : GitDartSyncRepo(gitDir: f.gitDir, workTree: f.vault);

HistoryReader readerFor(String candidate, Fixture f) => candidate == 'git2dart'
    ? Git2dartHistory(f.gitDir)
    : GitDartHistory.at(f.gitDir);

void closeReader(HistoryReader r) => switch (r) {
  Git2dartHistory() => r.close(),
  GitDartHistory() => r.close(),
  _ => null,
};

ApplyPlan planFor(String candidate, Fixture f) {
  final HistoryReader r = readerFor(candidate, f);
  try {
    final MergeInput input = buildMergeInput(
      reader: r,
      vaultId: vaultId,
      local: r.revision(branch)!,
      remote: r.revision('refs/remotes/origin/vaults/$vaultId')!,
    );
    expect(input.diverged, isTrue);
    final ApplyPlan plan = planApply(input, r);
    expect(plan.deferred, isEmpty);
    return plan;
  } finally {
    closeReader(r);
  }
}

/// A runner as the app would have after starting: fresh objects.
({SyncRunner runner, SyncRepository repo}) boot(
  String candidate,
  Fixture f, {
  FailurePoint fail = _none,
}) {
  final SyncRepository repo = repoFor(candidate, f);
  final SerializedVaultStorage storage = SerializedVaultStorage(
    LocalVaultStorage(f.vault),
  );
  final String support = p.dirname(p.dirname(f.recordDir));
  return (
    runner: SyncRunner(
      storage: storage,
      repo: repo,
      records: SyncRecordStore(Directory(f.recordDir)),
      hooks: PlumoSyncHooks(
        storage: storage,
        journals: FileLinkUpdateJournals(
          Directory(p.join(support, 'link_updates')),
        ),
        offers: FileLinkOfferStore(Directory(p.join(support, 'link_offers'))),
        vault: 'v1',
      ),
      fail: fail,
    ),
    repo: repo,
  );
}

void _none(String _) {}

FailurePoint crashAt(String point) => (String here) {
  if (here == point) {
    throw SimulatedCrash(here);
  }
};

/// The end state of a sync that completed, crash or not.
void expectCompleted(Fixture f, String local, String remote) {
  final String head = f.g(<String>['rev-parse', branch]).trim();
  expect(
    f
        .g(<String>['rev-list', '--parents', '-n', '1', head])
        .trim()
        .split(' ')
        .skip(1),
    <String>[local, remote],
  );
  final String merged = f
      .g(<String>['merge-tree', '--write-tree', local, remote])
      .trim()
      .split('\n')
      .first;
  expect(f.g(<String>['rev-parse', '$head^{tree}']).trim(), merged);
  expect(lines(f.g(<String>['status', '--porcelain'])), isEmpty);
  expect(File(p.join(f.recordDir, 'record.json')).existsSync(), isFalse);
  expect(
    f.g(<String>['for-each-ref', '--format=%(refname)', 'refs/plumo/']).trim(),
    isEmpty,
  );
  expect(
    FileSystemEntity.typeSync(p.join(f.vault, '.git')),
    FileSystemEntityType.notFound,
  );
}

const List<String> points = <String>[
  'prepared',
  'applying:0',
  'applying:1',
  'applying:2',
  'applying:3',
  'applying:4',
  'applied',
  'commit created',
  'committed',
  'advanced',
  'recounted',
  'done',
];

void main() {
  setUp(() => s = Sandbox());
  tearDown(() => s.dispose());

  for (final String candidate in <String>['git2dart', 'git_dart']) {
    group(candidate, () {
      test('uninterrupted sync step', () async {
        final Fixture f = setUpFixture();
        final String local = f.local!, remote = f.remote;
        final ApplyPlan plan = planFor(candidate, f);
        final b = boot(candidate, f);
        final SyncResult r = await b.runner.run(
          syncId: 's1',
          branch: branch,
          local: local,
          remote: remote,
          plan: plan,
        );
        b.repo.close();
        expect(r, isA<SyncCompleted>());
        expectCompleted(f, local, remote);
      });

      for (final String point in points) {
        test('crash at "$point", then recovery, then recovery again', () async {
          final Fixture f = setUpFixture();
          final String local = f.local!, remote = f.remote;
          final ApplyPlan plan = planFor(candidate, f);
          final b = boot(candidate, f, fail: crashAt(point));
          Object? crash;
          try {
            await b.runner.run(
              syncId: 's1',
              branch: branch,
              local: local,
              remote: remote,
              plan: plan,
            );
          } on SimulatedCrash catch (e) {
            crash = e;
          } finally {
            b.repo.close();
          }
          expect(crash, isNotNull);

          final after = boot(candidate, f);
          final SyncResult first = await after.runner.recover();
          final SyncResult second = await after.runner.recover();
          after.repo.close();
          // ignore: avoid_print
          print('PLUMO_M5_RECOVERY $candidate "$point": $first, then $second');
          expect(
            first,
            point == 'done' ? isA<NothingToRecover>() : isA<SyncCompleted>(),
          );
          expect(second, isA<NothingToRecover>());
          expectCompleted(f, local, remote);
        });
      }

      test('a second crash during recovery still converges', () async {
        final Fixture f = setUpFixture();
        final String local = f.local!, remote = f.remote;
        final ApplyPlan plan = planFor(candidate, f);
        final b = boot(candidate, f, fail: crashAt('applying:1'));
        await expectLater(
          b.runner.run(
            syncId: 's1',
            branch: branch,
            local: local,
            remote: remote,
            plan: plan,
          ),
          throwsA(isA<SimulatedCrash>()),
        );
        b.repo.close();
        final again = boot(candidate, f, fail: crashAt('applying:1'));
        await expectLater(
          again.runner.recover(),
          throwsA(isA<SimulatedCrash>()),
        );
        again.repo.close();
        final last = boot(candidate, f);
        expect(await last.runner.recover(), isA<SyncCompleted>());
        last.repo.close();
        expectCompleted(f, local, remote);
      });

      test(
        'external edit of an applied note after the commit was created',
        () async {
          final Fixture f = setUpFixture();
          final String local = f.local!, remote = f.remote;
          final ApplyPlan plan = planFor(candidate, f);
          final b = boot(candidate, f, fail: crashAt('committed'));
          await expectLater(
            b.runner.run(
              syncId: 's1',
              branch: branch,
              local: local,
              remote: remote,
              plan: plan,
            ),
            throwsA(isA<SimulatedCrash>()),
          );
          b.repo.close();
          // Everything was applied, staged, and committed (anchored), but the
          // branch did not move. Another program now edits Plan.md, which
          // sync had already written.
          write(f.vault, 'Plan.md', 'plan\nedited in another program\n');
          final after = boot(candidate, f);
          final SyncResult r = await after.runner.recover();
          after.repo.close();
          expect(r, isA<SyncBlocked>());
          expect((r as SyncBlocked).paths, <String>['Plan.md']);
          expect(read(f.vault, 'Plan.md'), 'plan\nedited in another program\n');
          expect(f.g(<String>['rev-parse', branch]).trim(), local);
          // The index is back at the start for every touched path, so only the
          // other program's edit shows, unstaged; the anchor is gone.
          expect(lines(f.g(<String>['status', '--porcelain'])), <String>[
            ' M Plan.md',
          ]);
          expect(
            f.g(<String>[
              'for-each-ref',
              '--format=%(refname)',
              'refs/plumo/',
            ]).trim(),
            isEmpty,
          );
        },
      );

      test('an external edit after the crash is never overwritten', () async {
        final Fixture f = setUpFixture();
        final String local = f.local!, remote = f.remote;
        final ApplyPlan plan = planFor(candidate, f);
        final b = boot(candidate, f, fail: crashAt('applying:1'));
        await expectLater(
          b.runner.run(
            syncId: 's1',
            branch: branch,
            local: local,
            remote: remote,
            plan: plan,
          ),
          throwsA(isA<SimulatedCrash>()),
        );
        b.repo.close();
        // Gone.md and Plan.md were applied; Ren.md was not yet. Another
        // editor now changes Ren.md.
        write(f.vault, 'Ren.md', '$body\nEdited in another program.\n');

        final after = boot(candidate, f);
        final SyncResult r = await after.runner.recover();
        final SyncResult again = await after.runner.recover();
        after.repo.close();
        // ignore: avoid_print
        print('PLUMO_M5_RECOVERY $candidate external edit: $r, then $again');
        expect(r, isA<SyncBlocked>());
        expect((r as SyncBlocked).paths, <String>['Ren.md']);
        expect(again, isA<SyncBlocked>());
        // The other program's edit is intact.
        expect(read(f.vault, 'Ren.md'), '$body\nEdited in another program.\n');
        // What sync had applied is back to the original.
        expect(read(f.vault, 'Plan.md'), 'plan\n');
        expect(read(f.vault, 'Gone.md'), 'gone soon\n');
        expect(exists(f.vault, 'New.md'), isFalse);
        expect(exists(f.vault, 'Moved/Ren.md'), isFalse);
        // The repository is at its start; only the external edit shows.
        expect(f.g(<String>['rev-parse', branch]).trim(), local);
        expect(lines(f.g(<String>['status', '--porcelain'])), <String>[
          ' M Ren.md',
        ]);
        // Both versions of the blocked note are kept with the record.
        final SyncRecord? kept = SyncRecordStore(Directory(f.recordDir)).load();
        expect(kept!.state, RecordState.blocked);
        final TouchedPath ren = kept.paths.firstWhere(
          (TouchedPath t) => t.path == 'Ren.md',
        );
        expect(String.fromCharCodes(ren.original!), body);
        final TouchedPath moved = kept.paths.firstWhere(
          (TouchedPath t) => t.path == 'Moved/Ren.md',
        );
        expect(String.fromCharCodes(moved.incoming!), body);
        // A new sync refuses to start while the record is there.
        final next = boot(candidate, f);
        await expectLater(
          next.runner.run(
            syncId: 's2',
            branch: branch,
            local: local,
            remote: remote,
            plan: plan,
          ),
          throwsStateError,
        );
        next.repo.close();
        expect(Uint8List.fromList(ren.original!).length, body.length);
      });
    });
  }
}
