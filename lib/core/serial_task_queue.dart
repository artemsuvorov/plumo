import 'dart:async';

import 'storage_activity.dart';

/// Runs asynchronous tasks one at a time, in the order they were submitted.
///
/// A failing task does not affect later tasks: its error is delivered only to
/// its own caller.
class SerialTaskQueue {
  Future<void> _tail = Future<void>.value();

  /// Schedules [task] to run after every previously submitted task finishes.
  Future<T> run<T>(Future<T> Function() task) =>
      // Queued and running tasks are storage work in flight.
      StorageActivity.instance.track(() => _run(task));

  Future<T> _run<T>(Future<T> Function() task) {
    final Completer<T> result = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        result.complete(await task());
      } catch (error, stackTrace) {
        result.completeError(error, stackTrace);
      }
    });
    return result.future;
  }
}
