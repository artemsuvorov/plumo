// M5 slice 8: the benchmark of lib/benchmark.dart on the Windows host.
// Opt-in (PLUMO_M5_BENCH=1), and best run one backend and size per process
// (`--plain-name`), so that peak memory is that run's alone.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git_backend/benchmark.dart';
import 'package:git_backend/git_worker.dart';

void main() {
  final bool enabled = Platform.environment['PLUMO_M5_BENCH'] == '1';
  for (final GitBackendKind kind in GitBackendKind.values) {
    for (final int notes in <int>[2000, 5000]) {
      test(
        'bench ${kind.name} $notes',
        () async {
          final Directory work = Directory.systemTemp.createTempSync(
            'plumo_m5_bench_',
          );
          try {
            final BenchResult r = await runBenchmark(
              kind: kind,
              noteCount: notes,
              work: work,
            );
            // ignore: avoid_print
            print('PLUMO_M5_BENCH $r');
            expect(r.mergeCases, <String, int>{
              'localOnly': 50,
              'remoteOnly': 50,
            });
          } finally {
            try {
              work.deleteSync(recursive: true);
            } on FileSystemException {
              // Handles may still be open on Windows.
            }
          }
        },
        skip: !enabled,
        timeout: const Timeout(Duration(minutes: 20)),
      );
    }
  }
}
