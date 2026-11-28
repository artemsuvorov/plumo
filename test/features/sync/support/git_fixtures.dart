/// Temporary vaults and Git directories for the Git adapter's tests.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// A new temporary folder, deleted after the test.
Directory tempFolder(String tag) {
  final Directory d = Directory.systemTemp.createTempSync('plumo_${tag}_');
  addTearDown(() {
    if (d.existsSync()) {
      d.deleteSync(recursive: true);
    }
  });
  return d;
}

/// A vault folder and a Git directory beside it, as the sync area keeps
/// them apart (ADR-015, section 1).
({String vault, String gitDir}) vaultAndGitDir(
  Directory root, {
  String vaultName = 'Garden',
  String gitName = 'binding.git',
}) {
  final Directory vault = Directory(p.join(root.path, vaultName))
    ..createSync(recursive: true);
  return (vault: vault.path, gitDir: p.join(root.path, 'sync', gitName));
}

/// Writes [bytes] at [path] (with `/` separators) under [root].
void writeBytes(String root, String path, List<int> bytes) {
  final File f = File(p.joinAll(<String>[root, ...path.split('/')]));
  f.parent.createSync(recursive: true);
  f.writeAsBytesSync(bytes);
}

void writeText(String root, String path, String text) =>
    writeBytes(root, path, utf8.encode(text));

void deleteFile(String root, String path) =>
    File(p.joinAll(<String>[root, ...path.split('/')])).deleteSync();

/// Every entry under [root], relative, sorted: to show nothing was written.
List<String> listing(String root) => <String>[
  for (final FileSystemEntity e in Directory(root).listSync(recursive: true))
    p.relative(e.path, from: root).replaceAll(r'\', '/'),
]..sort();
