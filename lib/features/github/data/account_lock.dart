/// A per-account lock across Plumo processes (ADR-017, section 6): two
/// Plumo processes on one Windows user share Credential Manager, so only
/// one of them may refresh an account's tokens at a time. An operating-
/// system file lock, held through an open handle and released by the
/// system when the process ends, however it ends.
///
/// The lock files live in the system's temporary folder for this user, not
/// in the data root or a vault; they hold nothing, are never truncated, and
/// are never deleted. Within one process, callers are serialized before
/// they reach the file, because POSIX locks belong to the process.
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

abstract interface class AccountLock {
  /// Runs [body] while holding [userId]'s lock, waiting for it if another
  /// process holds it.
  Future<T> hold<T>(int userId, Future<T> Function() body);
}

final class FileAccountLock implements AccountLock {
  FileAccountLock({Directory? folder})
    : _folder =
          folder ?? Directory(p.join(Directory.systemTemp.path, 'Plumo-locks'));

  final Directory _folder;
  final Map<int, Future<void>> _tails = <int, Future<void>>{};

  @override
  Future<T> hold<T>(int userId, Future<T> Function() body) {
    final Future<void> previous = _tails[userId] ?? Future<void>.value();
    final Completer<void> done = Completer<void>();
    _tails[userId] = done.future;
    return previous.then((_) async {
      try {
        return await _locked(userId, body);
      } finally {
        done.complete();
        if (identical(_tails[userId], done.future)) {
          _tails.remove(userId)?.ignore();
        }
      }
    });
  }

  Future<T> _locked<T>(int userId, Future<T> Function() body) async {
    await _folder.create(recursive: true);
    final RandomAccessFile file = await File(
      p.join(_folder.path, 'github-$userId.lock'),
    ).open(mode: FileMode.append);
    try {
      await file.lock(FileLock.blockingExclusive);
      try {
        return await body();
      } finally {
        await file.unlock();
      }
    } finally {
      await file.close();
    }
  }
}
