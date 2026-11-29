// Runs integration_test_network/credential_durability_harness.dart, a
// release build that kills itself after each credential write, until it
// reports DONE or a failure (M7).
//
//   dart run tools/run_credential_durability.dart windows <harness.exe>
//   dart run tools/run_credential_durability.dart android [<package>]
//
// Exit code 0 only when every step passed.
import 'dart:convert';
import 'dart:io';

const String _defaultPackage = 'io.github.artemsuvorov.plumo';
const int _maxLaunches = 12;

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln(
      'usage: run_credential_durability.dart windows <exe> | '
      'android [pkg]',
    );
    exit(64);
  }
  final bool ok = switch (args.first) {
    'windows' => await _windows(File(args[1]).absolute.path),
    'android' => await _android(args.length > 1 ? args[1] : _defaultPackage),
    _ => throw ArgumentError(args.first),
  };
  exit(ok ? 0 : 1);
}

bool? _verdict(Iterable<String> lines) {
  for (final String l in lines) {
    if (l.contains('PLUMO-DURABLE DONE PASS')) {
      return true;
    }
    if (l.contains('PLUMO-DURABLE FAIL')) {
      return false;
    }
  }
  return null;
}

Future<bool> _windows(String exe) async {
  final Directory state = Directory.systemTemp.createTempSync('plumo_durable_');
  try {
    for (int launch = 0; launch < _maxLaunches; launch++) {
      final ProcessResult r = await Process.run(exe, <String>[state.path]);
      final List<String> lines = LineSplitter.split('${r.stdout}')
          .where((String l) => l.contains('PLUMO-DURABLE'))
          .toList();
      stdout.writeln('launch $launch: exit ${r.exitCode} ${lines.join(' | ')}');
      final bool? done = _verdict(lines);
      if (done != null) {
        return done;
      }
    }
    stderr.writeln('not done after $_maxLaunches launches');
    return false;
  } finally {
    state.deleteSync(recursive: true);
  }
}

Future<ProcessResult> _adb(List<String> args) => Process.run('adb', args);

Future<bool> _android(String package) async {
  for (int launch = 0; launch < _maxLaunches; launch++) {
    await _adb(<String>['logcat', '-c']);
    await _adb(<String>[
      'shell',
      'am',
      'start',
      '-W',
      '-n',
      '$package/.MainActivity',
    ]);
    final DateTime until = DateTime.now().add(const Duration(minutes: 2));
    while (DateTime.now().isBefore(until)) {
      final ProcessResult r = await _adb(<String>['shell', 'pidof', package]);
      if ((r.stdout as String).trim().isEmpty) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    final ProcessResult log = await _adb(<String>[
      'logcat',
      '-d',
      '-v',
      'raw',
      '-s',
      'flutter',
    ]);
    final List<String> lines = LineSplitter.split(log.stdout as String)
        .where((String l) => l.contains('PLUMO-DURABLE'))
        .toList();
    stdout.writeln('launch $launch: ${lines.join(' | ')}');
    final bool? done = _verdict(lines);
    if (done != null) {
      return done;
    }
  }
  stderr.writeln('not done after $_maxLaunches launches');
  return false;
}
