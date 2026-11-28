// The other process of the data-root lock and startup tests: another Plumo
// instance, as far as locks go (`data_root_lock_child.dart`).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// The Dart SDK that ships with Flutter, which runs the child script.
String dartExecutable() {
  final String exe = Platform.isWindows ? 'dart.exe' : 'dart';
  final String? root = Platform.environment['FLUTTER_ROOT'];
  final List<String> candidates = <String>[
    if (root != null) p.join(root, 'bin', 'cache', 'dart-sdk', 'bin', exe),
    // flutter_tester lives in <flutter>/bin/cache/artifacts/engine/<platform>.
    p.join(
      p.dirname(p.dirname(p.dirname(p.dirname(Platform.resolvedExecutable)))),
      'dart-sdk',
      'bin',
      exe,
    ),
  ];
  return candidates.firstWhere(
    (String path) => File(path).existsSync(),
    orElse: () => exe,
  );
}

/// Another process taking data-root locks (`test/support/
/// data_root_lock_child.dart`), as another Plumo instance would.
final class LockChild {
  LockChild._(this._process, this._lines);

  final Process _process;
  final StreamIterator<String> _lines;

  /// The outcome of each step it ran, in order.
  final List<String> outcomes = <String>[];

  static late String kernel;

  /// Compiles the child once per test file, into a temporary folder that
  /// is deleted afterwards. Call from setUpAll.
  static Future<void> compile() async {
    final Directory build = Directory.systemTemp.createTempSync(
      'plumo_lock_child_',
    );
    kernel = p.join(build.path, 'child.dill');
    final ProcessResult compiled = await Process.run(dartExecutable(), <String>[
      'compile',
      'kernel',
      'test/support/data_root_lock_child.dart',
      '-o',
      kernel,
    ]);
    expect(compiled.exitCode, 0, reason: '${compiled.stderr}');
    addTearDown(() => build.deleteSync(recursive: true));
  }

  static Future<LockChild> start(List<Map<String, Object?>> steps) async {
    final Process process = await Process.start(dartExecutable(), <String>[
      kernel,
      jsonEncode(<String, Object?>{'steps': steps}),
    ]);
    unawaited(process.stderr.transform(utf8.decoder).forEach(stderr.write));
    final LockChild child = LockChild._(
      process,
      StreamIterator<String>(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      ),
    );
    while (true) {
      if (!await child._lines.moveNext()) {
        throw StateError('the child ended before it was ready');
      }
      final Map<String, Object?> line =
          jsonDecode(child._lines.current) as Map<String, Object?>;
      if (line['event'] == 'ready') {
        return child;
      }
      child.outcomes.add(line['outcome']! as String);
    }
  }

  /// A normal shutdown: releases everything, then exits.
  Future<void> release() async {
    _process.stdin.writeln('release');
    await _process.stdin.flush();
    expect(await _process.exitCode, 0);
  }

  /// Exits without releasing: the operating system releases the locks.
  Future<void> exitWithoutRelease() async {
    _process.stdin.writeln('exit');
    await _process.stdin.flush();
    expect(await _process.exitCode, 0);
  }

  /// Terminates the process (TerminateProcess on Windows): no unwinding.
  /// Terminates the child, then waits until each of [released] can be
  /// locked again. Windows releases a terminated process's locks after a
  /// delay that "depends upon available system resources" (LockFileEx),
  /// so a busy machine may report them held for a moment longer.
  Future<void> kill({List<String> released = const <String>[]}) async {
    _process.kill(ProcessSignal.sigkill);
    await _process.exitCode;
    for (final String lockFile in released) {
      final DateTime giveUp = DateTime.now().add(const Duration(seconds: 5));
      while (true) {
        final RandomAccessFile handle = await File(lockFile)
            .open(mode: FileMode.append);
        try {
          await handle.lock(FileLock.exclusive);
          await handle.unlock();
          break;
        } on FileSystemException {
          if (DateTime.now().isAfter(giveUp)) {
            rethrow;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        } finally {
          await handle.close();
        }
      }
    }
  }
}

Map<String, Object?> instanceStep(String path) => <String, Object?>{
  'op': 'instance',
  'path': path,
};

Map<String, Object?> rootStep(String path, {String kind = 'existing'}) =>
    <String, Object?>{'op': 'root', 'path': path, 'kind': kind};

Map<String, Object?> migrationStep(
  String source,
  String destination, {
  String kind = 'existing',
}) => <String, Object?>{
  'op': 'migration',
  'source': source,
  'destination': destination,
  'kind': kind,
};
