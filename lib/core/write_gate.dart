import 'dart:async';

import 'storage_activity.dart';

/// Thrown by a write after its store was closed for a data-root move
/// (ADR-016, section 1): nothing may change an area while it is copied.
final class StoreClosedForMove implements Exception {
  const StoreClosedForMove();

  @override
  String toString() => 'StoreClosedForMove';
}

/// Lets a store stop new writes and wait for the ones in flight, which is
/// what an area's prepare needs from a store that writes through.
final class WriteGate {
  bool _closed = false;
  int _active = 0;
  Completer<void>? _idle;

  bool get isClosed => _closed;

  /// Runs [write], unless the gate is closed: then throws
  /// [StoreClosedForMove] without running it.
  Future<T> run<T>(Future<T> Function() write) async {
    if (_closed) {
      throw const StoreClosedForMove();
    }
    _active++;
    try {
      return await StorageActivity.instance.track(write);
    } finally {
      _active--;
      if (_active == 0) {
        _idle?.complete();
        _idle = null;
      }
    }
  }

  /// Like [run] for a synchronous write; skipped, not thrown, when closed,
  /// for best-effort housekeeping such as sweeps.
  void runSyncIfOpen(void Function() write) {
    if (!_closed) {
      write();
    }
  }

  /// Stops new writes and completes when the writes in flight are done.
  /// Safe to call more than once.
  Future<void> close() {
    _closed = true;
    if (_active == 0) {
      return Future<void>.value();
    }
    return (_idle ??= Completer<void>()).future;
  }
}
