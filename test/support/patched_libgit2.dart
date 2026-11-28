/// Loads Plumo's patched libgit2 for tests on Windows. The app ships it in
/// place of git2dart_binaries' copy (windows/CMakeLists.txt); in `flutter
/// test` git2dart would load the package's copy instead. Windows hands an
/// already loaded module to any later load by the same name, so git2dart,
/// and Plumo's direct calls, then use this one.
library;

import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'dart:io';

import 'package:path/path.dart' as p;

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

typedef _GetModuleHandleNative = Pointer<Void> Function(Pointer<Utf16>);
typedef _GetModuleHandle = Pointer<Void> Function(Pointer<Utf16>);
typedef _GetModuleFileNameNative = Uint32 Function(
  Pointer<Void>,
  Pointer<Utf16>,
  Uint32,
);
typedef _GetModuleFileName = int Function(Pointer<Void>, Pointer<Utf16>, int);

/// The file of the `libgit2.dll` loaded in this process, on Windows.
String loadedLibgit2Path() {
  final DynamicLibrary kernel32 = DynamicLibrary.open('kernel32.dll');
  final _GetModuleHandle handleOf = kernel32
      .lookupFunction<_GetModuleHandleNative, _GetModuleHandle>(
        'GetModuleHandleW',
      );
  final _GetModuleFileName fileOf = kernel32
      .lookupFunction<_GetModuleFileNameNative, _GetModuleFileName>(
        'GetModuleFileNameW',
      );
  return using((Arena arena) {
    final Pointer<Void> module = handleOf(
      'libgit2.dll'.toNativeUtf16(allocator: arena),
    );
    if (module == nullptr) {
      throw StateError('libgit2.dll is not loaded');
    }
    final Pointer<Utf16> buffer = arena<Uint16>(1024).cast<Utf16>();
    final int length = fileOf(module, buffer, 1024);
    return buffer.toDartString(length: length);
  });
}
