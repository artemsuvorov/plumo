import 'dart:async';
import 'dart:typed_data';

import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

/// The index's view of the files: its reads wait while [paused] is set,
/// so a test can hold the index behind the files at a chosen point.
final class PausableReads implements VaultStorage {
  PausableReads(this._inner);

  final VaultStorage _inner;
  Completer<void>? paused;

  Future<void> _wait() async {
    final Completer<void>? gate = paused;
    if (gate != null) {
      await gate.future;
    }
  }

  @override
  Future<void> checkAccess() => _inner.checkAccess();

  @override
  Future<List<VaultEntry>> list(VaultPath directory) async {
    await _wait();
    return _inner.list(directory);
  }

  @override
  Future<VaultEntry?> stat(VaultPath path) async {
    await _wait();
    return _inner.stat(path);
  }

  @override
  Future<Uint8List> readBytes(VaultPath file) async {
    await _wait();
    return _inner.readBytes(file);
  }

  @override
  Future<String> readText(VaultPath file) async {
    await _wait();
    return _inner.readText(file);
  }

  @override
  Future<void> writeBytes(VaultPath f, List<int> b, {bool overwrite = true}) =>
      throw UnsupportedError('the index only reads');

  @override
  Future<void> writeText(VaultPath f, String t, {bool overwrite = true}) =>
      throw UnsupportedError('the index only reads');

  @override
  Future<void> createDirectory(VaultPath d) =>
      throw UnsupportedError('the index only reads');

  @override
  Future<void> move(VaultPath from, VaultPath to) =>
      throw UnsupportedError('the index only reads');

  @override
  Future<void> delete(VaultPath path, {bool recursive = false}) =>
      throw UnsupportedError('the index only reads');
}
