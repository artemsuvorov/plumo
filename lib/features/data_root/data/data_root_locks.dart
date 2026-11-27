/// The instance lock and the root locks (ADR-016, section 4): operating-
/// system locks, held through an open handle for as long as the lock is
/// held, and released by the operating system when the process ends,
/// however it ends.
///
/// A lock file's existence means nothing: only the lock does. Lock files
/// are opened for appending (never truncated), stay empty, and are never
/// deleted, because deleting one while another process opens it would
/// race. On Windows a locked file cannot even be read by another process.
///
/// Order, which the types enforce: the instance lock first, then the root
/// lock of the root in use, or for a root change the source's and then
/// the destination's. Every attempt is non-blocking, so nothing waits and
/// nothing deadlocks; a failed step releases what it took.
///
/// Within one process each lock is taken once. On Windows a second handle
/// could not take it either, but POSIX locks belong to the process and are
/// dropped when any handle to the file is closed, so a second attempt is
/// refused before a second handle exists.
///
/// Nothing protected is opened or changed: a root's folder is never
/// created, and an existing root must have its marker before its lock
/// file is created.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/data_root_records.dart';

// --- Outcomes ---------------------------------------------------------------

/// What an attempt to take a lock gave. Every failure leaves nothing held.
sealed class LockAttempt<T> {
  const LockAttempt();
}

/// The lock is held until released or until the process ends.
final class LockAcquired<T> extends LockAttempt<T> {
  const LockAcquired(this.lock);

  final T lock;

  @override
  String toString() => 'LockAcquired($lock)';
}

/// Another process holds the lock, or this one already does.
final class LockBusy<T> extends LockAttempt<T> {
  const LockBusy(this.path);

  /// The lock file, or the folder whose lock is held.
  final String path;

  @override
  String toString() => 'LockBusy($path)';
}

/// The folder is not there: a missing folder or drive, or a file where a
/// folder should be. Nothing was created.
final class LockUnavailable<T> extends LockAttempt<T> {
  const LockUnavailable(this.path, this.reason);

  final String path;

  /// For diagnostics, not for the user.
  final String reason;

  @override
  String toString() => 'LockUnavailable($path: $reason)';
}

/// The folder is there, but the lock file cannot be created or opened:
/// no permission, a read-only file or drive.
final class LockInaccessible<T> extends LockAttempt<T> {
  const LockInaccessible(this.path, this.reason);

  final String path;
  final String reason;

  @override
  String toString() => 'LockInaccessible($path: $reason)';
}

/// The folder has no marker, so it is not a data root, and no lock file
/// was created in it.
final class LockNotADataRoot<T> extends LockAttempt<T> {
  const LockNotADataRoot(this.path);

  final String path;

  @override
  String toString() => 'LockNotADataRoot($path)';
}

// --- Held locks -------------------------------------------------------------

/// A held lock: an open, locked handle.
sealed class HeldLock {
  HeldLock._(this.lockFile, this._handle, this._key);

  /// The lock file's path.
  final String lockFile;

  final RandomAccessFile _handle;
  final String _key;
  bool _released = false;

  bool get isHeld => !_released;

  /// Unlocks and closes the handle. Safe to call more than once.
  Future<void> release() async {
    if (_released) {
      return;
    }
    _released = true;
    _held.remove(_key);
    try {
      await _handle.unlock();
    } on FileSystemException {
      // Closing the handle releases the lock anyway.
    }
    await _handle.close();
  }
}

/// `instance.lock` beside the bootstrap: at most one Plumo per bootstrap.
final class InstanceLock extends HeldLock {
  InstanceLock._(super.lockFile, super.handle, super.key) : super._();

  final List<RootLock> _roots = <RootLock>[];

  /// The root locks taken under it that are still held.
  List<RootLock> get roots => <RootLock>[
    for (final RootLock root in _roots)
      if (root.isHeld) root,
  ];

  /// Releases every root lock taken under it, the latest first, then
  /// itself: what a normal shutdown calls.
  @override
  Future<void> release() async {
    for (final RootLock root in _roots.reversed.toList()) {
      await root.release();
    }
    _roots.clear();
    await super.release();
  }

  @override
  String toString() => 'InstanceLock($lockFile)';
}

/// `plumo.lock` in a data root: at most one Plumo uses a root, also across
/// Windows accounts with different bootstraps.
final class RootLock extends HeldLock {
  RootLock._(this.root, super.lockFile, super.handle, super.key) : super._();

  /// The root's folder.
  final String root;

  @override
  String toString() => 'RootLock($root)';
}

/// The two root locks of a root change, taken in order.
final class MigrationLocks {
  const MigrationLocks(this.source, this.destination);

  final RootLock source;
  final RootLock destination;

  /// Releases the destination's lock, then the source's.
  Future<void> release() async {
    await destination.release();
    await source.release();
  }
}

/// The locks this process holds, by the lock file's normalized path.
final Map<String, HeldLock> _held = <String, HeldLock>{};

String _keyOf(String path) {
  final String normal = p.normalize(p.absolute(path));
  return Platform.isWindows ? normal.toLowerCase() : normal;
}

// --- Taking locks -----------------------------------------------------------

/// What a root lock is taken for.
enum RootKind {
  /// A root in use: its folder must hold the marker.
  existing,

  /// A new root, such as a move's destination, whose folder the caller
  /// created after its checks; it has no marker yet.
  created,
}

/// Takes the instance lock at [lockFile], before the bootstrap is read or
/// any application data is opened. Creates the lock file's folder (Plumo's
/// fixed folder beside the bootstrap) if it is missing, but never the
/// folder above it.
Future<LockAttempt<InstanceLock>> acquireInstanceLock(String lockFile) async {
  final Directory folder = File(lockFile).parent;
  final FileSystemEntityType parentType = await FileSystemEntity.type(
    folder.parent.path,
  );
  if (parentType != FileSystemEntityType.directory) {
    return LockUnavailable<InstanceLock>(folder.parent.path, 'no folder');
  }
  try {
    switch (await FileSystemEntity.type(folder.path)) {
      case FileSystemEntityType.notFound:
        await folder.create();
      case FileSystemEntityType.directory:
        break;
      default:
        return LockUnavailable<InstanceLock>(folder.path, 'not a folder');
    }
  } on FileSystemException catch (error) {
    return _openFailure<InstanceLock>(folder.path, error);
  }
  return _lock<InstanceLock>(
    lockFile,
    (RandomAccessFile handle, String key) =>
        InstanceLock._(lockFile, handle, key),
  );
}

/// Takes the root lock of [root] under [instance]. A missing folder is
/// never created. For [RootKind.existing] the folder must hold the
/// marker, or nothing is created in it.
Future<LockAttempt<RootLock>> acquireRootLock(
  InstanceLock instance,
  String root, {
  RootKind kind = RootKind.existing,
}) async {
  if (!instance.isHeld) {
    throw StateError('a root lock needs the instance lock');
  }
  switch (await FileSystemEntity.type(root)) {
    case FileSystemEntityType.notFound:
      return LockUnavailable<RootLock>(root, 'no folder');
    case FileSystemEntityType.directory:
      break;
    default:
      return LockUnavailable<RootLock>(root, 'not a folder');
  }
  if (kind == RootKind.existing &&
      await FileSystemEntity.type(p.join(root, DataRootFileNames.marker)) !=
          FileSystemEntityType.file) {
    return LockNotADataRoot<RootLock>(root);
  }
  final LockAttempt<RootLock> attempt = await _lock<RootLock>(
    p.join(root, DataRootFileNames.rootLock),
    (RandomAccessFile handle, String key) =>
        RootLock._(root, p.join(root, DataRootFileNames.rootLock), handle, key),
  );
  if (attempt is LockAcquired<RootLock>) {
    instance._roots.add(attempt.lock);
  }
  return attempt;
}

/// Takes the source's and then the destination's root lock for a root
/// change, as migration and migration recovery do. If the destination's
/// cannot be taken, the source's is released again and the failure is
/// the destination's.
Future<LockAttempt<MigrationLocks>> acquireMigrationLocks(
  InstanceLock instance, {
  required String source,
  required String destination,
  RootKind destinationKind = RootKind.existing,
}) async {
  if (_keyOf(source) == _keyOf(destination)) {
    throw ArgumentError('a move needs two different roots');
  }
  final LockAttempt<RootLock> first = await acquireRootLock(instance, source);
  final RootLock sourceLock;
  switch (first) {
    case LockAcquired<RootLock>(:final RootLock lock):
      sourceLock = lock;
    default:
      return _recast(first);
  }
  final LockAttempt<RootLock> second = await acquireRootLock(
    instance,
    destination,
    kind: destinationKind,
  );
  switch (second) {
    case LockAcquired<RootLock>(:final RootLock lock):
      return LockAcquired<MigrationLocks>(MigrationLocks(sourceLock, lock));
    default:
      await sourceLock.release();
      return _recast(second);
  }
}

LockAttempt<MigrationLocks> _recast(LockAttempt<RootLock> failure) =>
    switch (failure) {
      LockBusy<RootLock>(:final String path) => LockBusy<MigrationLocks>(path),
      LockUnavailable<RootLock>(:final String path, :final String reason) =>
        LockUnavailable<MigrationLocks>(path, reason),
      LockInaccessible<RootLock>(:final String path, :final String reason) =>
        LockInaccessible<MigrationLocks>(path, reason),
      LockNotADataRoot<RootLock>(:final String path) =>
        LockNotADataRoot<MigrationLocks>(path),
      LockAcquired<RootLock>() => throw StateError('not a failure'),
    };

Future<LockAttempt<T>> _lock<T>(
  String lockFile,
  T Function(RandomAccessFile handle, String key) held,
) async {
  final String key = _keyOf(lockFile);
  if (_held.containsKey(key)) {
    return LockBusy<T>(lockFile);
  }
  final RandomAccessFile handle;
  try {
    // Append: creates an empty file if there is none, and never truncates
    // one, whoever holds it.
    handle = await File(lockFile).open(mode: FileMode.append);
  } on FileSystemException catch (error) {
    return _openFailure<T>(lockFile, error);
  }
  try {
    await handle.lock(FileLock.exclusive);
  } on FileSystemException catch (error) {
    // This process holds no lock on the file, so closing loses nothing.
    await handle.close();
    return _lockedElsewhere(error.osError?.errorCode)
        ? LockBusy<T>(lockFile)
        : LockInaccessible<T>(lockFile, _describe(error));
  }
  final T lock = held(handle, key);
  _held[key] = lock as HeldLock;
  return LockAcquired<T>(lock);
}

/// ERROR_SHARING_VIOLATION and ERROR_LOCK_VIOLATION on Windows; EACCES
/// and EAGAIN from `fcntl` elsewhere.
bool _lockedElsewhere(int? code) => Platform.isWindows
    ? code == 32 || code == 33
    : code == 11 || code == 13 || code == 35;

LockAttempt<T> _openFailure<T>(String path, FileSystemException error) {
  final int? code = error.osError?.errorCode;
  final bool missing = Platform.isWindows
      // FILE_NOT_FOUND, PATH_NOT_FOUND, INVALID_DRIVE, NOT_READY,
      // BAD_NETPATH, BAD_NET_NAME.
      ? <int>{2, 3, 15, 21, 53, 67}.contains(code)
      // ENOENT, ENOTDIR.
      : <int>{2, 20}.contains(code);
  if (Platform.isWindows && (code == 32 || code == 33)) {
    return LockBusy<T>(path);
  }
  return missing
      ? LockUnavailable<T>(path, _describe(error))
      : LockInaccessible<T>(path, _describe(error));
}

String _describe(FileSystemException error) {
  final OSError? os = error.osError;
  return os == null
      ? error.message
      : '${error.message} (${os.errorCode}: ${os.message.trim()})';
}
