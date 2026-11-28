/// Finishing a completed move's cleanup while Plumo runs (ADR-016, section
/// 7, "Cleanup that cannot finish"): the old data folder could not be
/// removed yet, for example because another program holds one of its
/// files open. The move stays recorded with its leases, and this tries
/// again, waiting longer after each failed attempt, until the cleanup is
/// finished. Every start tries as well.
library;

import 'dart:async';
import 'dart:math';

import 'data_root_startup.dart';

final class CleanupRetrier {
  CleanupRetrier({
    required this.attempt,
    this.first = const Duration(seconds: 30),
    this.longest = const Duration(minutes: 30),
    this.busyRecheck = const Duration(seconds: 15),
    this.isBusy,
    this.onFinished,
  });

  /// One attempt, such as [AppStartup.retryCleanup].
  final Future<CleanupAttempt> Function() attempt;

  /// The wait before the first attempt; each failed one doubles it.
  final Duration first;

  /// The longest wait between attempts.
  final Duration longest;

  /// Whether Plumo is busy: not idle, or moving its data. An attempt due
  /// then is not made; whether Plumo has become idle is checked again
  /// after [busyRecheck], and the waits do not grow meanwhile.
  final bool Function()? isBusy;

  /// How soon a busy Plumo is checked again.
  final Duration busyRecheck;

  /// Told once how the cleanup ended: [CleanupAttempt.done],
  /// [CleanupAttempt.oldFolderLeft], or [CleanupAttempt.notNeeded].
  final void Function(CleanupAttempt result)? onFinished;

  Timer? _timer;
  Duration _wait = Duration.zero;
  bool _stopped = false;
  bool _finished = false;

  /// Attempts made so far.
  int get attempts => _attempts;
  int _attempts = 0;

  /// The wait before the next attempt, while one is scheduled.
  Duration? get nextWait => _timer == null ? null : _wait;

  bool get finished => _finished;

  /// Schedules the first attempt. Does nothing once started or stopped.
  void start() {
    if (_timer != null || _stopped || _finished) {
      return;
    }
    _schedule(first);
  }

  /// Stops trying, as when Plumo closes or moves its data again. The move
  /// stays recorded, and the next start tries again.
  void stop() {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
  }

  void _schedule(Duration wait) {
    _wait = wait;
    _timer = Timer(wait, () => unawaited(_run()));
  }

  Future<void> _run() async {
    _timer = null;
    if (_stopped) {
      return;
    }
    if (isBusy?.call() ?? false) {
      final Duration wait = _wait;
      _schedule(busyRecheck);
      // The wait an attempt failed with still decides the next one.
      _wait = wait;
      return;
    }
    _attempts++;
    final CleanupAttempt result;
    try {
      result = await attempt();
    } on Object {
      // An unexpected failure is one more failed attempt.
      if (!_stopped) {
        _schedule(_longer());
      }
      return;
    }
    if (_stopped) {
      return;
    }
    if (result == CleanupAttempt.pending) {
      _schedule(_longer());
      return;
    }
    _finished = true;
    onFinished?.call(result);
  }

  Duration _longer() => Duration(
    microseconds: min(_wait.inMicroseconds * 2, longest.inMicroseconds),
  );
}
