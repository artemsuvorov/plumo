import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/sync/data/git/git_worker.dart';
import 'package:plumo/features/sync/domain/commit_messages.dart';
import 'package:plumo/features/sync/domain/history.dart';
import 'package:plumo/features/sync/domain/sync_repository.dart';

import '../../support/git_fixtures.dart';

const String target = 'vaults/worker-test';

void main() {
  late String vault;
  late GitRepositoryLocation location;

  setUp(() {
    final Directory root = tempFolder('worker');
    final ({String vault, String gitDir}) paths = vaultAndGitDir(root);
    vault = paths.vault;
    location = GitRepositoryLocation(
      gitDir: paths.gitDir,
      vaultRoot: vault,
      target: target,
    );
  });

  Future<GitWorker> start({bool create = true}) async {
    final GitWorker w = await GitWorker.open(location, create: create);
    addTearDown(w.close);
    return w;
  }

  Future<Revision> record(GitWorker w, Set<String> paths) async {
    final Revision? before = await w.revisionOf(target);
    final Revision next = await w.prepareResult(
      paths: paths,
      parents: <Revision>[?before],
      anchor: 'step',
      message: CommitMessages.sync,
    );
    expect(await w.advance(target, expected: before, next: next), isTrue);
    await w.dropAnchor('step');
    return next;
  }

  test('runs the ports on its own isolate', () async {
    final GitWorker w = await start();
    writeText(vault, 'Plan.md', 'one\n');
    writeText(vault, 'Ideas/Next.md', 'two\n');
    expect(await w.changes(), hasLength(2));

    final Revision first = await record(w, <String>{
      'Plan.md',
      'Ideas/Next.md',
    });
    writeText(vault, 'Plan.md', 'one, edited\n');
    final Revision second = await record(w, <String>{'Plan.md'});

    expect(await w.revisionOf(target), second);
    expect(await w.mergeBase(first, second), first);
    final List<TreeChange> changes = await w.diff(first, second);
    expect(changes.map((TreeChange c) => '$c'), <String>['M Plan.md']);
    expect(
      utf8.decode(await w.content(changes.single.newContent!)),
      'one, edited\n',
    );
    expect(await w.changes(), isEmpty);
  });

  test('runs commands one at a time, in order', () async {
    final GitWorker w = await start();
    writeText(vault, 'a.md', '1\n');

    // Sent together: each sees the one before it done.
    final Future<Revision> prepared = w.prepareResult(
      paths: <String>{'a.md'},
      parents: <Revision>[],
      anchor: 'step',
      message: CommitMessages.sync,
    );
    final Future<Revision?> anchored = w.revisionOf('refs/plumo/step');
    final Future<void> dropped = w.dropAnchor('step');
    final Future<Revision?> gone = w.revisionOf('refs/plumo/step');

    expect(await anchored, await prepared);
    await dropped;
    expect(await gone, isNull);
  });

  test('stages in batches with progress, and stops between batches', () async {
    final GitWorker w = await start();
    final List<String> paths = <String>[for (int i = 0; i < 25; i++) 'n$i.md'];
    for (final String path in paths) {
      writeText(vault, path, '$path\n');
    }
    final List<int> progress = <int>[];

    final bool done = await w.stageInBatches(
      paths,
      batchSize: 10,
      onProgress: (int staged, int total) => progress.add(staged),
    );
    expect(done, isTrue);
    expect(progress, <int>[10, 20, 25]);

    int batches = 0;
    final bool finished = await w.stageInBatches(
      paths,
      batchSize: 10,
      onProgress: (_, _) => batches++,
      cancelled: () => batches == 1,
    );
    expect(finished, isFalse);
    expect(batches, 1);
  });

  test(
    'closing finishes the running command and fails the queued ones',
    () async {
      final GitWorker w = await GitWorker.open(location, create: true);
      final Set<String> paths = <String>{
        for (int i = 0; i < 300; i++) 'n$i.md',
      };
      for (final String path in paths) {
        writeText(vault, path, '$path\n');
      }

      // A long command, in progress on the worker when close is called.
      final Future<Revision> running = w.prepareResult(
        paths: paths,
        parents: <Revision>[],
        anchor: 'step',
        message: CommitMessages.sync,
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final Future<List<WorkingChange>> queued = w.changes();
      final Future<void> closing = w.close();

      expect(await running, isA<Revision>());
      await expectLater(queued, throwsA(isA<GitWorkerUnavailable>()));
      await closing;
      await expectLater(w.changes(), throwsA(isA<GitWorkerUnavailable>()));
      expect(w.running, isFalse);
    },
  );

  test('a dead worker fails its command; the next one reopens', () async {
    final GitWorker w = await start();
    writeText(vault, 'a.md', '1\n');
    await record(w, <String>{'a.md'});

    w.killForTest();
    expect(w.running, isFalse);

    expect(await w.changes(), isEmpty, reason: 'a new worker, same history');
    expect(w.running, isTrue);
  });

  test('a repository that cannot be opened is a visible failure', () async {
    await expectLater(
      GitWorker.open(location),
      throwsA(isA<GitWorkerFailure>()),
      reason: 'no Git directory there yet',
    );
  });

  test('a failing command fails only itself', () async {
    final GitWorker w = await start();

    await expectLater(
      w.content('0000000000000000000000000000000000000000'),
      throwsA(isA<GitWorkerFailure>()),
    );
    expect(await w.changes(), isEmpty);
  });
}
