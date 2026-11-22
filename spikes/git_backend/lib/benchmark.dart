// M5 slice 8: the same workload for both candidates, through the Git
// worker, on the M4 corpus (2,000 or 5,000 notes), with no command-line
// Git, so it runs on Windows and Android alike.
//
// Two devices and a bare remote, all local (file transport): the network
// is not part of these numbers. Device A creates the vault's first commit
// and pushes it; device B fetches it; B and A then each change 50 notes,
// B pushes, A commits and fetches, and A builds the merge input.

import 'dart:io';

import 'package:path/path.dart' as p;

import 'corpus.dart';
import 'git_worker.dart';

const String benchBranch = 'vaults/bench';

/// Milliseconds per step, and resident memory (MB) after each.
final class BenchResult {
  BenchResult(this.backend, this.notes);
  final String backend;
  final int notes;
  final Map<String, int> ms = <String, int>{};
  final Map<String, int> rssMb = <String, int>{};
  Map<String, int> mergeCases = <String, int>{};

  @override
  String toString() =>
      '$backend $notes notes: ms $ms; rss MB $rssMb; merge $mergeCases';
}

void _writeCorpus(String root, List<CorpusNote> notes) {
  for (final CorpusNote n in notes) {
    final File f = File(p.joinAll(<String>[root, ...n.path.split('/')]));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(n.text);
  }
}

void _edit(String root, List<CorpusNote> notes, String by) {
  for (final CorpusNote n in notes) {
    File(p.joinAll(<String>[root, ...n.path.split('/')]))
        .writeAsStringSync('${n.text}\nEdited on $by.\n');
  }
}

Future<BenchResult> runBenchmark({
  required GitBackendKind kind,
  required int noteCount,
  required Directory work,
}) async {
  final BenchResult r = BenchResult(kind.name, noteCount);
  final List<CorpusNote> notes = generateCorpus(noteCount);
  final List<String> paths = <String>[for (final CorpusNote n in notes) n.path];
  final String vaultA = p.join(work.path, 'A');
  final String vaultB = p.join(work.path, 'B');
  final String remote = p.join(work.path, 'remote.git');
  _writeCorpus(vaultA, notes);

  final GitWorker a = await GitWorker.spawn(kind);
  final GitWorker b = await GitWorker.spawn(kind);
  final GitWorker rem = await GitWorker.spawn(kind);
  Future<T> timed<T>(String step, GitWorker w, GitCommand c) async {
    final Stopwatch t = Stopwatch()..start();
    final T v = await w.run<T>(c);
    r.ms[step] = t.elapsedMilliseconds;
    r.rssMb[step] = (await w.run<int>(const ResidentMemory())) ~/ (1 << 20);
    return v;
  }

  try {
    r.rssMb['start'] = (await a.run<int>(const ResidentMemory())) ~/ (1 << 20);
    // The remote needs no working tree; an empty folder stands in.
    Directory(p.join(work.path, 'unused')).createSync();
    await rem.run<void>(
      InitAndOpen(remote, p.join(work.path, 'unused'), benchBranch),
    );
    await rem.shutdown();
    await a.run<void>(
      InitAndOpen(p.join(work.path, 'A.git'), vaultA, benchBranch),
    );
    await timed<int>('stage all', a, StagePaths(paths));
    await timed<String>('first commit', a, const CommitIndex('base'));
    await timed<int>('status, clean', a, const StatusCount());
    await a.run<void>(AddRemote('origin', remote));
    await timed<void>('push all', a, const PushBranch(benchBranch));

    // Device B: the same notes on disk, history fetched.
    _writeCorpus(vaultB, notes);
    await b.run<void>(
      InitAndOpen(p.join(work.path, 'B.git'), vaultB, benchBranch),
    );
    await b.run<void>(AddRemote('origin', remote));
    await timed<void>('fetch all', b, const FetchOrigin());
    await b.run<void>(
      const AdoptRemoteBranch('refs/remotes/origin/$benchBranch', benchBranch),
    );
    final List<CorpusNote> fromB = notes.sublist(0, 50);
    _edit(vaultB, fromB, 'B');
    await b.run<int>(StagePaths(<String>[for (final n in fromB) n.path]));
    await b.run<String>(const CommitIndex('B'));
    await b.run<void>(const PushBranch(benchBranch));

    // Device A: its own 50 changes, then B's.
    final List<CorpusNote> fromA = notes.sublist(50, 100);
    _edit(vaultA, fromA, 'A');
    await timed<int>('status, 50 modified', a, const StatusCount());
    await timed<int>(
      'stage 50',
      a,
      StagePaths(<String>[for (final n in fromA) n.path]),
    );
    await timed<String>('commit 50', a, const CommitIndex('A'));
    await timed<void>('fetch 50', a, const FetchOrigin());
    r.mergeCases = await timed<Map<String, int>>(
      'merge input',
      a,
      const BuildMergeInput(
        'HEAD',
        'refs/remotes/origin/$benchBranch',
        'bench',
      ),
    );
    r.rssMb['peak'] = ProcessInfo.maxRss ~/ (1 << 20);
  } finally {
    await a.shutdown();
    await b.shutdown();
  }
  return r;
}
