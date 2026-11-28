// Runs the sync real-kill matrix (M6, slice 12) against a release build of
// integration_test/sync_kill_harness.dart, relaunching it until it reports
// that every kill point was verified.
//
//   dart run tools/run_kill_matrix.dart windows <harness.exe>
//   dart run tools/run_kill_matrix.dart android [<package>]
//
// Windows: the harness keeps its state in a new temporary folder, which is
// kept and named when a point fails. Android: the harness keeps it in the
// app's support directory; the app's data is cleared first, and results are
// read from logcat. Exit code 0 only when every point passed.
import 'dart:convert';
import 'dart:io';

const String _defaultPackage = 'io.github.artemsuvorov.plumo';
const int _maxLaunches = 80;

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('usage: run_kill_matrix.dart windows <exe> | android [pkg]');
    exit(64);
  }
  final bool ok = switch (args.first) {
    'windows' => await _windows(File(args[1]).absolute.path),
    'android' => await _android(args.length > 1 ? args[1] : _defaultPackage),
    _ => throw ArgumentError(args.first),
  };
  exit(ok ? 0 : 1);
}

Future<bool> _windows(String exe) async {
  final Directory root = Directory.systemTemp.createTempSync('plumo_kill_');
  final File state = File('${root.path}${Platform.pathSeparator}state.json');
  for (int launch = 0; launch < _maxLaunches; launch++) {
    final Process process = await Process.start(exe, <String>[root.path]);
    final int code = await process.exitCode.timeout(
      const Duration(minutes: 3),
      onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    final Map<String, Object?> s =
        jsonDecode(state.readAsStringSync()) as Map<String, Object?>;
    stdout.writeln('launch $launch: exit $code, pending ${s['pending']}');
    if (s['error'] != null) {
      stderr.writeln('harness error: ${s['error']}');
      return false;
    }
    if (s['done'] == true) {
      return _report(
        (s['points']! as List<Object?>).cast<String>(),
        (s['results']! as Map<String, Object?>).cast<String, Object?>(),
        keep: root.path,
      );
    }
  }
  stderr.writeln(
    'not done after $_maxLaunches launches; state in ${root.path}',
  );
  return false;
}

Future<ProcessResult> _adb(List<String> args) => Process.run('adb', args);

Future<bool> _android(String package) async {
  await _adb(<String>['shell', 'pm', 'clear', package]);
  await _adb(<String>['logcat', '-c']);
  final List<String> lines = <String>[];
  for (int launch = 0; launch < _maxLaunches; launch++) {
    await _adb(<String>[
      'shell',
      'am',
      'start',
      '-W',
      '-n',
      '$package/.MainActivity',
    ]);
    // Wait for the process to end: killed at its point, or done.
    final DateTime until = DateTime.now().add(const Duration(minutes: 3));
    while (DateTime.now().isBefore(until)) {
      final ProcessResult r = await _adb(<String>['shell', 'pidof', package]);
      if ((r.stdout as String).trim().isEmpty) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    final ProcessResult log = await _adb(<String>[
      'logcat',
      '-d',
      '-v',
      'raw',
      '-s',
      'flutter',
    ]);
    lines
      ..clear()
      ..addAll(
        LineSplitter.split(log.stdout as String)
            .where((String l) => l.startsWith('PLUMO-KILL ')),
      );
    stdout.writeln('launch $launch: ${lines.isEmpty ? '-' : lines.last}');
    if (lines.any((String l) => l.startsWith('PLUMO-KILL ERROR'))) {
      stderr.writeln(lines.join('\n'));
      return false;
    }
    if (lines.any((String l) => l.startsWith('PLUMO-KILL DONE'))) {
      final List<String> points = <String>[
        for (final String l in lines)
          if (l.startsWith('PLUMO-KILL points '))
            ...l.substring('PLUMO-KILL points '.length).split(','),
      ];
      final Map<String, Object?> results = <String, Object?>{};
      // "PLUMO-KILL <point> <result>"; a point's name may hold spaces.
      for (final String l in lines) {
        final String rest = l.substring('PLUMO-KILL '.length);
        for (final String point in points) {
          if (rest.startsWith('$point ') && !rest.startsWith('points ')) {
            results[point] = rest.substring(point.length + 1);
          }
        }
      }
      return _report(points, results);
    }
  }
  stderr.writeln('not done after $_maxLaunches launches');
  return false;
}

bool _report(
  List<String> points,
  Map<String, Object?> results, {
  String? keep,
}) {
  int passed = 0;
  for (final String point in points) {
    final Object? r = results[point];
    if (r == 'PASS') {
      passed++;
    }
    stdout.writeln('  ${point.padRight(16)} ${r ?? 'NOT RUN'}');
  }
  stdout.writeln('$passed of ${points.length} kill points passed');
  if (passed == points.length && keep != null) {
    Directory(keep).deleteSync(recursive: true);
  } else if (keep != null) {
    stdout.writeln('state kept in $keep');
  }
  return passed == points.length;
}
