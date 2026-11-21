// Helpers for the layout prototypes: a temp sandbox and command-line Git
// with system and global configuration switched off.

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

final class Sandbox {
  Sandbox() : root = Directory.systemTemp.createTempSync('plumo_m5_2a_') {
    _emptyConfig = File(p.join(root.path, 'empty.cfg'))..writeAsStringSync('');
  }

  final Directory root;
  late final File _emptyConfig;

  Map<String, String> get env => <String, String>{
    'GIT_CONFIG_NOSYSTEM': '1',
    'GIT_CONFIG_GLOBAL': _emptyConfig.path,
    'GIT_AUTHOR_NAME': 'Spike',
    'GIT_AUTHOR_EMAIL': 'spike@example.invalid',
    'GIT_COMMITTER_NAME': 'Spike',
    'GIT_COMMITTER_EMAIL': 'spike@example.invalid',
  };

  /// Command-line Git in [cwd] (the sandbox by default). Returns stdout, or
  /// `ERROR: <stderr>` when [allowFail].
  String git(List<String> args, {String? cwd, bool allowFail = false}) {
    final ProcessResult r = Process.runSync(
      'git',
      args,
      workingDirectory: cwd ?? root.path,
      environment: env,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (r.exitCode != 0 && !allowFail) {
      throw StateError('git ${args.join(' ')}: ${r.stderr}');
    }
    return r.exitCode == 0 ? r.stdout as String : 'ERROR: ${r.stderr}';
  }

  String dir(String name) =>
      (Directory(p.join(root.path, name))..createSync(recursive: true)).path;

  void dispose() {
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // A library may still hold a handle on Windows.
    }
  }
}

void write(String root, String path, String text) {
  final File f = File(p.joinAll(<String>[root, ...path.split('/')]));
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(text);
}

String read(String root, String path) =>
    File(p.joinAll(<String>[root, ...path.split('/')])).readAsStringSync();

bool exists(String root, String path) =>
    FileSystemEntity.typeSync(p.joinAll(<String>[root, ...path.split('/')])) !=
    FileSystemEntityType.notFound;

List<String> lines(String out) =>
    out.split('\n').where((String l) => l.isNotEmpty).toList()..sort();
