/// Loads Plumo's patched libgit2 for tests on Windows. The app ships it in
/// place of git2dart_binaries' copy (windows/CMakeLists.txt); in `flutter
/// test` git2dart would load the package's copy instead. Windows hands an
/// already loaded module to any later load by the same name, so git2dart,
/// and Plumo's direct calls, then use this one.
library;

import 'dart:convert';
import 'dart:ffi';


import 'dart:io';

import 'package:path/path.dart' as p;

export 'package:plumo/features/sync/data/git/loaded_libgit2.dart'
    show loadedLibgit2Path;

bool _loaded = false;

void loadPatchedLibgit2() {
  if (_loaded) {
    return;
  }
  final String root = Directory.current.path;
  final String shipped = p.join(
    _packageRoot(root, 'git2dart_binaries'),
    'windows',
  );
  // libgit2's dependencies first, from the package, as git2dart loads them.
  for (final FileSystemEntity f
      in Directory(shipped).listSync()..sort(
        (FileSystemEntity a, FileSystemEntity b) => a.path.compareTo(b.path),
      )) {
    final String name = p.basename(f.path).toLowerCase();
    if (name.endsWith('.dll') &&
        (name.startsWith('libcrypto') || name.startsWith('libssl'))) {
      DynamicLibrary.open(f.path);
    }
  }
  DynamicLibrary.open(p.join(shipped, 'libssh2.dll'));
  DynamicLibrary.open(p.join(root, 'native', 'libgit2-windows', 'libgit2.dll'));
  _loaded = true;
}

String _packageRoot(String root, String package) {
  final Map<String, Object?> config = jsonDecode(
    File(p.join(root, '.dart_tool', 'package_config.json')).readAsStringSync(),
  ) as Map<String, Object?>;
  final Uri base = Uri.file(p.join(root, '.dart_tool', 'package_config.json'));
  for (final Object? entry in config['packages']! as List<Object?>) {
    final Map<String, Object?> e = entry! as Map<String, Object?>;
    if (e['name'] == package) {
      return base.resolve(e['rootUri']! as String).toFilePath();
    }
  }
  throw StateError('$package is not in the package config');
}
