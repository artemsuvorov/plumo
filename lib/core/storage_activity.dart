import 'dart:async';

/// Whether Plumo is reading or writing its storage right now: note saves
/// and other vault writes, and writes to the app data. Background work
/// that should not compete with them, such as removing an old data folder
/// after a move, waits until nothing is in flight.
final class StorageActivity {
  StorageActivity();

  /// The app's one activity, which the storage layers report to.
  static final StorageActivity instance = StorageActivity();

  int _inFlight = 0;
  Completer<void>? _idle;

  /// Operations queued or running.
  int get inFlight => _inFlight;

  bool get isIdle => _inFlight == 0;

  /// Runs [operation], counted as in flight until it ends, however it
  /// ends.
  Future<T> track<T>(Future<T> Function() operation) async {
    _inFlight++;
    try {
      return await operation();
    } finally {
      _inFlight--;
      if (_inFlight == 0) {
        _idle?.complete();
        _idle = null;
      }
    }
  }

  /// Completes once nothing is in flight.
  Future<void> untilIdle() =>
      isIdle ? Future<void>.value() : (_idle ??= Completer<void>()).future;
}
