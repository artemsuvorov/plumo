import 'dart:typed_data';

import '../../../core/serial_task_queue.dart';
import '../domain/vault_path.dart';
import '../domain/vault_storage.dart';

/// The single way to change one vault's files: every mutation goes through
/// this vault's write queue, so writes never interleave (see "Storage
/// implementation requirements" in `docs/04-architecture.md`).
///
/// Reads are not queued. Use [barrier] for a step that no write may
/// interleave with: a check followed by a mutation, or a sync snapshot.
class SerializedVaultStorage implements VaultStorage {
  SerializedVaultStorage(this._inner);

  final VaultStorage _inner;
  final SerialTaskQueue _writes = SerialTaskQueue();

  /// Runs [action] in its own slot of the write queue: it starts once every
  /// earlier write has finished, and no later write (or other barrier) starts
  /// until its future completes. Everything [action] does is therefore one
  /// exclusive step, so it can check a condition and then mutate without
  /// another queued write getting in between.
  ///
  /// [action] receives the unqueued storage; it must not call this object's
  /// mutating methods or [barrier], or it would wait on itself.
  ///
  /// The exclusion covers writes made through this object only. Reads are
  /// not queued and may observe a state between two steps of [action], and
  /// other programs can change the files at any time.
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
