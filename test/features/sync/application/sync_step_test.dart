import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/data/git/git_transport.dart';
import 'package:plumo/features/sync/data/git/git_vault_repository.dart';
import 'package:plumo/features/sync/domain/commit_messages.dart';
import 'package:plumo/features/sync/domain/history.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';
import 'package:plumo/features/sync/domain/sync_backend.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/sync_record.dart';
import 'package:plumo/features/sync/domain/sync_repository.dart';
import 'package:plumo/features/sync/domain/sync_scope.dart';

import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

/// Simulates the process ending at a named point (doc 18, "States").
final class _Crash implements Exception {
  const _Crash(this.point);
  final String point;

  @override
  String toString() => '_Crash($point)';
}

void main() {
  late SyncFixture fixture;
  late SyncDevice a;
  late SyncDevice b;

  Future<SyncBinding> bindingOf(SyncDevice d) async =>
      (await d.bindings.load()).bindings.single;

  /// Every synced file of [d]'s vault, with its bytes.
  Map<String, List<int>> synced(SyncDevice d) => <String, List<int>>{
    for (final String path in listing(d.folder))
      if (isSyncedPath(path) &&
          File(p.join(d.folder, path)).statSync().type ==
              FileSystemEntityType.file)
        path: File(p.join(d.folder, path)).readAsBytesSync(),
  };

  Future<SyncOutcome> sync(SyncDevice d, {bool confirm = false}) async =>
      d.step().run(await bindingOf(d), massDeletionConfirmed: confirm);

  Future<List<WorkingChange>> changesOf(SyncDevice d) async {
    final SyncBackend backend = await d.backends.open(await bindingOf(d));
    try {
      return <WorkingChange>[
        for (final WorkingChange c in await backend.changes())
          if (isSyncedPath(c.path)) c,
      ];
    } finally {
      await backend.close();
    }
  }

  setUp(() async {
    fixture = SyncFixture(tempFolder('step').path);
    a = fixture.device('a');
    for (int i = 0; i < 4; i++) {
      writeText(a.folder, 'n$i.md', 'note $i\nline two\nline three\n');
    }
    final SyncEnabled up = await a.enabler.enableWithUpload(
      vault: a.vault,
      storage: a.storage,
      remoteUrl: fixture.remote,
    ) as SyncEnabled;
    b = fixture.device('b');
    expect(
      await b.enabler.enableWithDownload(
        vault: b.vault,
        storage: b.storage,
        vaultId: up.binding.vaultId,
        remoteUrl: fixture.remote,
      ),
      isA<SyncEnabled>(),
    );
  });

  group('one-sided changes', () {
    test('an edit, an addition, and a deletion reach the other device byte '
        'for byte', () async {
      writeText(a.folder, 'n0.md', 'note 0, edited on A\r\n');
      writeText(a.folder, 'Ideas/New.md', 'new on A\n');
      deleteFile(a.folder, 'n3.md');

      final SyncOutcome sent = await sync(a);
      expect(sent, isA<SyncDone>());
      expect((sent as SyncDone).push, isA<PushSucceeded>());
      expect(sent.report, isNull, reason: 'nothing came in');

      final SyncOutcome received = await sync(b);
      final SyncReport report = (received as SyncDone).report!;
      expect(report.added, <String>['Ideas/New.md']);
      expect(report.changed, <String>['n0.md']);
      expect(report.deleted, <String>['n3.md']);
      expect(synced(b), synced(a));
      expect(await changesOf(b), isEmpty);
      // Open notes among them look at their files again.
      expect(
        b.hooks.changed,
        unorderedEquals(<String>['Ideas/New.md', 'n0.md', 'n3.md']),
      );
      expect((await bindingOf(b)).lastPushed, (await bindingOf(a)).lastPushed);
    });

    test('a rename arrives as a deletion and an addition', () async {
      File(p.join(a.folder, 'n1.md'))
          .renameSync(p.join(a.folder, 'Renamed.md'));
      await sync(a);

      await sync(b);

      expect(synced(b), synced(a));
      expect(File(p.join(b.folder, 'n1.md')).existsSync(), isFalse);
    });

    test('changes to different notes on both devices both arrive, and the '
        'vaults converge', () async {
      writeText(a.folder, 'n0.md', 'A changed n0\n');
      writeText(b.folder, 'n1.md', 'B changed n1\n');

      await sync(a);
      final SyncOutcome merged = await sync(b);
      expect((merged as SyncDone).push, isA<PushSucceeded>());
      expect(merged.report!.changed, <String>['n0.md']);
      await sync(a);

      expect(synced(a), synced(b));
      expect(
        File(p.join(a.folder, 'n1.md')).readAsStringSync(),
        'B changed n1\n',
      );
      // Convergence is by content, not by commit: both still say "done".
      expect(await sync(a), isA<SyncDone>());
      expect(await sync(b), isA<SyncDone>());
    });

    test('files that are not synced are never touched', () async {
      writeBytes(b.folder, 'photo.png', <int>[1, 2, 3]);
      writeText(a.folder, 'n0.md', 'edited\n');
      await sync(a);

      await sync(b);

      expect(File(p.join(b.folder, 'photo.png')).readAsBytesSync(), <int>[
        1,
        2,
        3,
      ]);
    });
  });

  group('merging (slice 7)', () {
    test('a note both devices edited in different lines merges, and both '
        'devices end with the same bytes', () async {
      writeText(a.folder, 'n0.md', 'note 0, A\nline two\nline three\n');
      writeText(b.folder, 'n0.md', 'note 0\nline two\nline three, B\n');
      await sync(a);

      final SyncReport report = ((await sync(b)) as SyncDone).report!;
      expect(report.changed, <String>['n0.md']);
      await sync(a);

      expect(
        File(p.join(a.folder, 'n0.md')).readAsStringSync(),
        'note 0, A\nline two\nline three, B\n',
      );
      expect(synced(a), synced(b));
    });

    test('the same edit on both devices needs no write', () async {
      writeText(a.folder, 'n0.md', 'same on both\n');
      writeText(b.folder, 'n0.md', 'same on both\n');
      await sync(a);

      final SyncOutcome outcome = await sync(b);

      expect((outcome as SyncDone).report, isNull);
      expect(synced(a), synced(b));
    });

    test('front matter the merge would break stops the step', () async {
      const String base = '---\na: 1\nx: 2\ny: 3\n---\nbody\n';
      writeText(a.folder, 'fm.md', base);
      await sync(a);
      await sync(b);
      writeText(
        a.folder,
        'fm.md',
        '---\na: 1\nstatus: A\nx: 2\ny: 3\n---\nbody\n',
      );
      writeText(
        b.folder,
        'fm.md',
        '---\na: 1\nx: 2\ny: 3\nstatus: B\n---\nbody\n',
      );
      await sync(a);
      final Map<String, List<int>> before = synced(b);

      final SyncOutcome outcome = await sync(b);

      expect(
        (outcome as SyncNotStarted).reason,
        SyncStopReason.changedOnBothSides,
      );
      expect(outcome.detail, <String>['fm.md']);
      expect(synced(b), before);
    });
  });

  test(
    'a note changed on both devices stops the step and changes nothing',
    () async {
      writeText(a.folder, 'n0.md', 'A\n');
      writeText(b.folder, 'n0.md', 'B\n');
      await sync(a);
      final Map<String, List<int>> before = synced(b);

      final SyncOutcome outcome = await sync(b);

      expect(
        (outcome as SyncNotStarted).reason,
        SyncStopReason.changedOnBothSides,
      );
      expect(outcome.detail, <String>['n0.md']);
      expect(synced(b), before);
      expect(
        await b.records.load((await bindingOf(b)).bindingId),
        isA<NoRecord>(),
      );
    },
  );

  group('the mass-deletion guard', () {
    test('asks before a local deletion of most notes is recorded', () async {
      for (final String n in <String>['n0.md', 'n1.md', 'n2.md']) {
        deleteFile(a.folder, n);
      }

      final SyncOutcome asked = await sync(a);
      expect((asked as SyncNeedsConfirmation).deletion.deleted, <String>[
        'n0.md',
        'n1.md',
        'n2.md',
      ]);
      expect(await changesOf(a), hasLength(3), reason: 'nothing recorded');

      expect(await sync(a, confirm: true), isA<SyncDone>());
    });

    test('asks before an incoming deletion of most notes is applied', () async {
      for (final String n in <String>['n0.md', 'n1.md', 'n2.md']) {
        deleteFile(a.folder, n);
      }
      await sync(a, confirm: true);

      final SyncOutcome asked = await sync(b);
      expect(asked, isA<SyncNeedsConfirmation>());
      expect(File(p.join(b.folder, 'n0.md')).existsSync(), isTrue);

      expect(await sync(b, confirm: true), isA<SyncDone>());
      expect(synced(b), synced(a));
    });
  });

  test('an unfinished link update stops sync, which changes nothing', () async {
    writeText(a.folder, 'n0.md', 'edited\n');
    await sync(a);
    b.hooks.blocking = 'a link update is unfinished';
    final Map<String, List<int>> before = synced(b);

    expect(await sync(b), isA<SyncWaiting>());
    expect(synced(b), before);

    b.hooks.blocking = null;
    expect(await sync(b), isA<SyncDone>());
  });

  test('open notes are saved before the snapshot', () async {
    await sync(a);
    expect(a.hooks.saves, 1);
  });

  test('relocation offers are reported, never applied', () async {
    writeText(a.folder, 'n0.md', 'edited\n');
    await sync(a);
    b.hooks.offers = <String, String>{'o1': '2 links to Plan'};

    final SyncReport report = ((await sync(b)) as SyncDone).report!;

    expect(report.offers, <String, String>{'o1': 'pending: 2 links to Plan'});
  });

  group('publishing', () {
    test('a refused push starts a new step from the remote', () async {
      writeText(b.folder, 'n1.md', 'B\n');
      final SyncBinding bound = await bindingOf(b);
      bool pushedByA = false;
      // A publishes between B's fetch and B's push: B's push is refused.
      final SyncStep step = b.step(
        fail: (String point) {
          if (pushedByA) {
            return;
          }
          pushedByA = true;
          writeText(a.folder, 'n0.md', 'A, meanwhile\n');
          _commitAndPushNow(a, bound.target);
        },
      );
      writeText(b.folder, 'n2.md', 'B, also n2\n');
      // B also needs something incoming for the hook to run: let A have
      // an earlier change.
      writeText(a.folder, 'n3.md', 'A earlier\n');
      await sync(a);

      final SyncOutcome outcome = await step.run(bound);

      expect((outcome as SyncDone).push, isA<PushSucceeded>());
      await sync(a);
      expect(synced(a), synced(b));
      expect(
        File(p.join(b.folder, 'n0.md')).readAsStringSync(),
        'A, meanwhile\n',
      );
    });

    test(
      'an uncertain push that landed is recognized after the fetch',
      () async {
        writeText(a.folder, 'n0.md', 'edited\n');
        await sync(a);
        final SyncBinding bound = await bindingOf(a);
        // As if the push of lastPushed had ended without a confirmation.
        await a.bindings.save(
          SyncBinding(
            bindingId: bound.bindingId,
            vault: bound.vault,
            vaultId: bound.vaultId,
            remoteUrl: bound.remoteUrl,
            firstRevision: bound.firstRevision,
            lastPushed: bound.firstRevision,
            uncertainPush: UncertainPush(
              expected: bound.firstRevision,
              intended: bound.lastPushed!,
            ),
          ),
        );

        expect(await sync(a), isA<SyncDone>());
        final SyncBinding after = await bindingOf(a);
        expect(after.uncertainPush, isNull);
        expect(after.lastPushed, bound.lastPushed);
      },
    );
  });

  group('interruption', () {
    /// Points a step passes on the receiving device, for one incoming
    /// edit, addition, and deletion (fast-forward or merge).
    const List<String> points = <String>[
      'prepared',
      'applying:0',
      'applying:1',
      'applied',
      'result created',
      'committed',
      'advanced',
      'recounted',
      'done',
    ];

    Future<void> incoming() async {
      writeText(a.folder, 'n0.md', 'A edited n0\n');
      writeText(a.folder, 'Added.md', 'added on A\n');
      deleteFile(a.folder, 'n3.md');
      await sync(a);
    }

    for (final bool merge in <bool>[false, true]) {
      for (final String point in points) {
        test('killed at "$point" (${merge ? 'merge' : 'fast-forward'}): '
            'recovery converges, nothing lost or duplicated', () async {
          await incoming();
          if (merge) {
            writeText(b.folder, 'n1.md', 'B edited n1\n');
          }
          final SyncBinding bound = await bindingOf(b);
          final SyncStep crashing = b.step(
            fail: (String at) {
              if (at == point) {
                throw _Crash(at);
              }
            },
          );

          await expectLater(crashing.run(bound), throwsA(isA<_Crash>()));

          // The next start: recovery first, then a normal sync.
          final SyncOutcome recovered = await b.step().recover(bound);
          expect(
            recovered,
            anyOf(isA<RecoveryCompleted>(), isA<NothingToRecover>()),
            reason: '$recovered',
          );
          expect(await sync(b), isA<SyncDone>());
          await sync(a);

          expect(synced(b), synced(a));
          expect(
            File(p.join(b.folder, 'n0.md')).readAsStringSync(),
            'A edited n0\n',
          );
          expect(File(p.join(b.folder, 'n3.md')).existsSync(), isFalse);
          if (merge) {
            expect(
              File(p.join(a.folder, 'n1.md')).readAsStringSync(),
              'B edited n1\n',
            );
          }
          expect(await changesOf(b), isEmpty);
          expect(await b.records.load(bound.bindingId), isA<NoRecord>());
        });
      }
    }

    test('a second crash during recovery converges too', () async {
      await incoming();
      final SyncBinding bound = await bindingOf(b);
      await expectLater(
        b
            .step(
              fail: (String at) {
                if (at == 'applying:0') throw _Crash(at);
              },
            )
            .run(bound),
        throwsA(isA<_Crash>()),
      );
      await expectLater(
        b
            .step(
              fail: (String at) {
                if (at == 'committed') throw _Crash(at);
              },
            )
            .recover(bound),
        throwsA(isA<_Crash>()),
      );

      expect(await b.step().recover(bound), isA<RecoveryCompleted>());
      expect(synced(b), synced(a));
    });

    test('another program\'s edit of a touched file rolls sync back and '
        'blocks; that edit is kept', () async {
      await incoming();
      final SyncBinding bound = await bindingOf(b);
      await expectLater(
        b
            .step(
              fail: (String at) {
                if (at == 'applying:1') throw _Crash(at);
              },
            )
            .run(bound),
        throwsA(isA<_Crash>()),
      );
      // Applied in order Added.md, n0.md, n3.md: Added.md is written.
      writeText(b.folder, 'Added.md', 'another program wrote this\n');

      final SyncOutcome blocked = await b.step().recover(bound);

      expect((blocked as SyncBlocked).paths, <String>['Added.md']);
      expect(
        File(p.join(b.folder, 'Added.md')).readAsStringSync(),
        'another program wrote this\n',
      );
      expect(
        File(p.join(b.folder, 'n0.md')).readAsStringSync(),
        'note 0\nline two\nline three\n',
        reason: 'sync\'s own write rolled back',
      );
      // A blocked record stops every later sync until the user acts.
      expect(await sync(b), isA<SyncBlocked>());
      await b.step().retryBlocked(bound);
      expect(await sync(b), isA<SyncNotStarted>(), reason: 'both changed');
    });

    test('an unreadable record is reported and kept, never guessed', () async {
      await incoming();
      final SyncBinding bound = await bindingOf(b);
      await expectLater(
        b
            .step(
              fail: (String at) {
                if (at == 'prepared') throw _Crash(at);
              },
            )
            .run(bound),
        throwsA(isA<_Crash>()),
      );
      final File record = File(
        p.join(
          b.records.folder.path,
          '${bound.bindingId}.record',
          'record.json',
        ),
      );
      record.writeAsStringSync('{"format":');

      expect(await b.step().recover(bound), isA<SyncRecoveryFailed>());
      expect(await sync(b), isA<SyncRecoveryFailed>());
      expect(record.readAsStringSync(), '{"format":');
    });

    test('a target moved by someone else is inconsistent, and nothing '
        'changes', () async {
      await incoming();
      final SyncBinding bound = await bindingOf(b);
      await expectLater(
        b
            .step(
              fail: (String at) {
                if (at == 'applied') throw _Crash(at);
              },
            )
            .run(bound),
        throwsA(isA<_Crash>()),
      );
      final GitVaultRepository repo = GitVaultRepository.open(
        gitDir: b.bindings.gitDirOf(bound.bindingId),
        vaultRoot: b.folder,
        target: bound.target,
      );
      final Revision tip = repo.revisionOf(bound.target)!;
      final Revision other = repo.commitIndex(
        parents: <Revision>[tip],
        anchor: 'other',
        message: 'someone else',
      );
      expect(repo.advance(bound.target, expected: tip, next: other), isTrue);
      repo.close();
      final Map<String, List<int>> before = synced(b);

      expect(await b.step().recover(bound), isA<SyncInconsistent>());
      expect(synced(b), before);
    });
  });
}

/// Records [d]'s changes and pushes them, synchronously, from inside a
/// failure hook of another device's step.
void _commitAndPushNow(SyncDevice d, String target) {
  final GitVaultRepository repo = GitVaultRepository.open(
    gitDir: d.bindings.gitDirOf(
      d.bindings.folder
          .listSync()
          .map((FileSystemEntity e) => p.basename(e.path))
          .firstWhere((String n) => n.endsWith('.binding.json'))
          .replaceAll('.binding.json', ''),
    ),
    vaultRoot: d.folder,
    target: target,
  );
  try {
    final Revision tip = repo.revisionOf(target)!;
    repo.stage(<String>[
      for (final WorkingChange c in repo.changes())
        if (isSyncedPath(c.path)) c.path,
    ]);
    final Revision next = repo.commitIndex(
      parents: <Revision>[tip],
      anchor: 'meanwhile',
      message: CommitMessages.sync,
    );
    repo.advance(target, expected: tip, next: next);
    repo.deleteRef(GitRefs.anchor('meanwhile'));
    expect(pushTarget(repo, target), isA<PushSucceeded>());
  } finally {
    repo.close();
  }
}
