// A separate process for the data-root lock tests: another Plumo instance,
// as far as locks go. Pure Dart (no Flutter), so it runs from the Dart SDK.
//
// Argument: JSON `{"steps": [...]}`, each step one of
//   {"op": "instance", "path": <lock file>}
//   {"op": "root", "path": <root>, "kind": "existing" | "created"}
//   {"op": "migration", "source": <root>, "destination": <root>,
//    "kind": "existing" | "created"}
// It prints one JSON line per step, `{"outcome": ..., "path": ...}`,
// stopping at the first failure, then `{"event": "ready"}`. Then it holds
// what it took and reads commands from stdin:
//   release  releases everything (a normal shutdown) and exits 0;
//   exit     exits 0 without releasing anything;
// and it is killed by the test (TerminateProcess on Windows) otherwise.

import 'dart:convert';
import 'dart:io';

import 'package:plumo/features/data_root/data/data_root_locks.dart';

String _outcome(LockAttempt<Object?> attempt) => switch (attempt) {
  LockAcquired() => 'acquired',
  LockBusy() => 'busy',
  LockUnavailable() => 'unavailable',
  LockInaccessible() => 'inaccessible',
  LockNotADataRoot() => 'notADataRoot',
};

RootKind _kind(Object? name) =>
    name == 'created' ? RootKind.created : RootKind.existing;

Future<void> main(List<String> args) async {
  final Map<String, Object?> config =
      jsonDecode(args.single) as Map<String, Object?>;
  InstanceLock? instance;
  for (final Object? raw in config['steps']! as List<Object?>) {
    final Map<String, Object?> step = raw! as Map<String, Object?>;
    final LockAttempt<Object?> attempt;
    switch (step['op']) {
      case 'instance':
        final LockAttempt<InstanceLock> taken = await acquireInstanceLock(
          step['path']! as String,
        );
        if (taken is LockAcquired<InstanceLock>) {
          instance = taken.lock;
        }
        attempt = taken;
      case 'root':
        attempt = await acquireRootLock(
          instance!,
          step['path']! as String,
          kind: _kind(step['kind']),
        );
      case 'migration':
        attempt = await acquireMigrationLocks(
          instance!,
          source: step['source']! as String,
          destination: step['destination']! as String,
          destinationKind: _kind(step['kind']),
        );
      default:
        throw ArgumentError('unknown step ${step['op']}');
    }
    stdout.writeln(jsonEncode(<String, Object?>{'outcome': _outcome(attempt)}));
    if (attempt is! LockAcquired) {
      break;
    }
  }
  stdout.writeln(jsonEncode(<String, Object?>{'event': 'ready'}));
  await stdout.flush();

  await for (final String line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    switch (line.trim()) {
      case 'release':
        await instance?.release();
        stdout.writeln(jsonEncode(<String, Object?>{'event': 'released'}));
        await stdout.flush();
        exit(0);
      case 'exit':
        exit(0);
    }
  }
  exit(0);
}
