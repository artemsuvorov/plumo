import 'dart:typed_data';

import '../../../core/serial_task_queue.dart';
import '../domain/vault_path.dart';
import '../domain/vault_storage.dart';

/// The single way to change one vault's files: every mutation goes through
/// this vault's write queue, so writes never interleave (see "Storage
/// implementation requirements" in `docs/04-architecture.md`).
///
/// Reads are not queued. Use [barrier] when a read must see a state that no
/// write can change halfway through, such as a future sync snapshot.
class SerializedVaultStorage implements VaultStorage {
  SerializedVaultStorage(this._inner);

  final VaultStorage _inner;
  final SerialTaskQueue _writes = SerialTaskQueue();

  /// Runs [action] once every queued write has finished, and holds back new
  /// writes until it completes. [action] receives the unqueued storage; it
  /// must not call this object's mutating methods, or it would wait on itself.
  Future<T> barrier<T>(Future<T> Function(VaultStorage storage) action) {
    return _writes.run(() => action(_inner));
  }

  @override
  Future<void> checkAccess() => _inner.checkAccess();

  @override
  Future<List<VaultEntry>> list(VaultPath directory) => _inner.list(directory);

  @override
  Future<VaultEntry?> stat(VaultPath path) => _inner.stat(path);

  @override
  Future<Uint8List> readBytes(VaultPath file) => _inner.readBytes(file);

  @override
  Future<String> readText(VaultPath file) => _inner.readText(file);

  @override
  Future<void> writeBytes(
    VaultPath file,
    List<int> bytes, {
    bool overwrite = true,
  }) {
    return _writes.run(
      () => _inner.writeBytes(file, bytes, overwrite: overwrite),
    );
  }

  @override
  Future<void> writeText(VaultPath file, String text, {bool overwrite = true}) {
    return _writes.run(
      () => _inner.writeText(file, text, overwrite: overwrite),
    );
  }

  @override
  Future<void> createDirectory(VaultPath directory) {
    return _writes.run(() => _inner.createDirectory(directory));
  }

  @override
  Future<void> move(VaultPath from, VaultPath to) {
    return _writes.run(() => _inner.move(from, to));
  }

  @override
  Future<void> delete(VaultPath path, {bool recursive = false}) {
    return _writes.run(() => _inner.delete(path, recursive: recursive));
  }
}
