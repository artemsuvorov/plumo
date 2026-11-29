/// A [SecureStore] in one JSON file, shared by processes, for the
/// two-process and real-kill tests only. The app never stores credentials
/// in a file (owner, 2026-11-29); this stands in for Credential Manager,
/// which every process of one Windows user shares.
library;

import 'dart:convert';
import 'dart:io';

import 'package:plumo/features/github/domain/credential_store.dart';

final class FileSecureStore implements SecureStore {
  FileSecureStore(this.path);

  final String path;

  @override
  bool get writesUnconfirmed => false;

  /// Windows refuses to rename over, or read, a file another process is
  /// renaming at that moment; such a clash is retried.
  static T _retry<T>(T Function() body) {
    for (int attempt = 0; ; attempt++) {
      try {
        return body();
      } on FileSystemException {
        if (attempt == 50) {
          rethrow;
        }
        sleep(const Duration(milliseconds: 10));
      }
    }
  }

  Map<String, String> _load() => _retry(_loadOnce);

  Map<String, String> _loadOnce() {
    final File f = File(path);
    if (!f.existsSync()) {
      return <String, String>{};
    }
    return (jsonDecode(f.readAsStringSync()) as Map<String, Object?>)
        .cast<String, String>();
  }

  void _save(Map<String, String> entries) {
    final File tmp = File('$path.$pid.tmp');
    tmp.writeAsStringSync(jsonEncode(entries), flush: true);
    _retry(() => tmp.renameSync(path));
  }

  @override
  Future<String?> read(String name) async => _load()[name];

  @override
  Future<void> write(String name, String value) async =>
      _save(_load()..[name] = value);

  @override
  Future<void> delete(String name) async => _save(_load()..remove(name));
}
