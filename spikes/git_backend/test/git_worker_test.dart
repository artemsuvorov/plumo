// M5 slice 8: the Git worker isolate's lifecycle, for both candidates, on
// ADR-015's layout (bare Git directory, vault attached in memory).

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git_backend/git_worker.dart';
import 'package:path/path.dart' as p;

import 'support/sandbox.dart';

late Sandbox s;

({String gitDir, String vault}) fixture({int untracked = 0, int modified = 0}) {
  final String gitDir = p.join(s.dir('support/sync'), 'b1.git');
  s.git(<String>['init', '-q', '--bare', '-b', 'main', gitDir]);
  final String vault = s.dir('Vault');
  write(vault, 'Note.md', 'note\n');
  for (int i = 0; i < modified; i++) {
    write(vault, 'Tracked ${i ~/ 100}/Note $i.md', 'note $i\n');
  }
  s.git(<String>[
    '--git-dir=$gitDir',
    '--work-tree=$vault',
    'add',
    '-A',
  ], cwd: vault);
  s.git(<String>[
    '--git-dir=$gitDir',
    '--work-tree=$vault',
    'commit',
    '-qm',
    'base',
  ], cwd: vault);
  for (int i = 0; i < modified; i++) {
    write(vault, 'Tracked ${i ~/ 100}/Note $i.md', 'note $i, edited\n');
  }
  for (int i = 0; i < untracked; i++) {
    write(vault, 'Folder ${i ~/ 100}/Note $i.md', 'note $i\n');
  }
  return (gitDir: gitDir, vault: vault);
}

/// The longest pause of a 5 ms timer on this isolate while [work] runs.
Future<Duration> longestPause(Future<void> Function() work) async {
  final Stopwatch clock = Stopwatch()..start();
  Duration last = Duration.zero, worst = Duration.zero;
  final Timer t = Timer.periodic(const Duration(milliseconds: 5), (_) {
    final Duration now = clock.elapsed;
    if (now - last > worst) {
      worst = now - last;
    }
    last = now;
  });
  await work();
  // A blocked isolate only notices the gap once it runs again.
  final Duration end = clock.elapsed - last;
  t.cancel();
  return end > worst ? end : worst;
}

void main() {
  setUp(() => s = Sandbox());
  tearDown(() => s.dispose());

  for (final GitBackendKind kind in GitBackendKind.values) {
    group(kind.name, () {
      test('opens and answers off the UI isolate', () async {
        final f = fixture();
        final GitWorker w = await GitWorker.spawn(kind);
        await w.run<void>(OpenRepo(f.gitDir, f.vault));
        write(f.vault, 'New.md', 'new\n');
        expect(await w.run<int>(const StatusCount()), 1);
        await w.shutdown();
      });

      test('the UI isolate keeps running while the worker is blocked', () async {
        final GitWorker w = await GitWorker.spawn(kind);
        final Duration inWorker = await longestPause(
          () => w.run<void>(const BlockFor(1500)),
        );
        // The same blocking call on this isolate, for comparison.
        final Duration here = await longestPause(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          sleep(const Duration(milliseconds: 1500));
        });
        // ignore: avoid_print
        print(
          'PLUMO_M5_WORKER ${kind.name} longest UI pause: worker '
          '${inWorker.inMilliseconds} ms, same isolate ${here.inMilliseconds} ms',
        );
        expect(inWorker, lessThan(const Duration(milliseconds: 250)));
        expect(here, greaterThan(const Duration(milliseconds: 1400)));
        await w.shutdown();
      });

      test('commands run one at a time, in order', () async {
        final f = fixture();
        final GitWorker w = await GitWorker.spawn(kind);
        await w.run<void>(OpenRepo(f.gitDir, f.vault));
        final List<String> finished = <String>[];
        await Future.wait(<Future<void>>[
          w.run<void>(const BlockFor(200)).then((_) => finished.add('block 1')),
          w.run<int>(const StatusCount()).then((_) => finished.add('status')),
          w.run<void>(const BlockFor(200)).then((_) => finished.add('block 2')),
        ]);
        expect(finished, <String>['block 1', 'status', 'block 2']);
        expect(w.history.map((e) => e.command).skip(1), <String>[
          'BlockFor',
          'StatusCount',
          'BlockFor',
        ]);
        await w.shutdown();
      });

      test(
        'a queued command can be cancelled; the worker carries on',
        () async {
          final f = fixture();
          final GitWorker w = await GitWorker.spawn(kind);
          await w.run<void>(OpenRepo(f.gitDir, f.vault));
          final CancelToken token = CancelToken();
          final Future<void> blocking = w.run<void>(const BlockFor(300));
          final Future<int> queued = w.run<int>(
            const StatusCount(),
            cancel: token,
          );
          token.cancel();
          await expectLater(queued, throwsA(isA<GitCancelled>()));
          await blocking;
          expect(await w.run<int>(const StatusCount()), 0);
          await w.shutdown();
        },
      );

      test('a running status: cancellable in git_dart only', () async {
        // git_dart checks for cancellation while it walks tracked files
        // (the hashing half), so the notes are tracked and modified.
        final f = fixture(modified: 2000);
        final GitWorker w = await GitWorker.spawn(kind);
        await w.run<void>(OpenRepo(f.gitDir, f.vault));
        final CancelToken token = CancelToken();
        final Future<int> status = w.run<int>(
          const StatusCount(),
          cancel: token,
        );
        // The command has been sent, so it is running from the owner's
        // side: cancelling now must go through the native-memory flag, which
        // the worker reads at its first check. (A fixed delay here was
        // flaky under load: the walk could finish first.)
        token.cancel();
        Object? outcome;
        try {
          outcome = await status;
        } on GitCancelled catch (e) {
          outcome = e;
        }
        // ignore: avoid_print
        print(
          'PLUMO_M5_WORKER ${kind.name} status cancelled while running: '
          '$outcome',
        );
        if (kind == GitBackendKind.gitDart) {
          expect(outcome, isA<GitCancelled>());
        } else {
          // libgit2's status runs to the end.
          expect(outcome, 2000);
        }
        expect(await w.run<int>(const StatusCount()), 2000);
        await w.shutdown();
      }, timeout: const Timeout(Duration(minutes: 3)));

      test(
        'shutdown finishes the running command and cancels the queued ones',
        () async {
          final f = fixture();
          final GitWorker w = await GitWorker.spawn(kind);
          await w.run<void>(OpenRepo(f.gitDir, f.vault));
          final Future<void> running = w.run<void>(const BlockFor(300));
          await Future<void>.delayed(const Duration(milliseconds: 20));
          final Future<int> queued = w.run<int>(const StatusCount());
          final Future<void> cancelled = expectLater(
            queued,
            throwsA(isA<GitCancelled>()),
          );
          final Future<void> closing = w.shutdown();
          await running;
          await cancelled;
          await closing;
          expect(w.isAlive, isFalse);
          await expectLater(
            w.run<int>(const StatusCount()),
            throwsA(isA<GitWorkerDied>()),
          );
        },
      );

      test(
        'a dying isolate fails its commands; a new worker reopens',
        () async {
          final f = fixture();
          final GitWorker w = await GitWorker.spawn(kind);
          await w.run<void>(OpenRepo(f.gitDir, f.vault));
          final Future<void> dies = w.run<void>(const DieNow());
          final Future<int> after = w.run<int>(const StatusCount());
          await expectLater(dies, throwsA(isA<GitWorkerDied>()));
          await expectLater(after, throwsA(isA<GitWorkerDied>()));
          expect(w.isAlive, isFalse);

          // Killed from outside while blocked in a long call.
          final GitWorker w2 = await GitWorker.spawn(kind);
          await w2.run<void>(OpenRepo(f.gitDir, f.vault));
          final Future<void> blocked = w2.run<void>(const BlockFor(2000));
          await Future<void>.delayed(const Duration(milliseconds: 50));
          w2.kill();
          await expectLater(blocked, throwsA(isA<GitWorkerDied>()));

          final GitWorker again = await GitWorker.spawn(kind);
          await again.run<void>(OpenRepo(f.gitDir, f.vault));
          expect(await again.run<int>(const StatusCount()), 0);
          await again.shutdown();
          expect(
            s.git(<String>['--git-dir=${f.gitDir}', 'fsck'], allowFail: true),
            isNot(startsWith('ERROR')),
          );
        },
      );
    });
  }
}
