/// One attempt to connect GitHub through the device flow (ADR-017, section
/// 1). A new code every attempt; polling never faster than GitHub's
/// interval; a countdown to the code's expiry; Cancel stops polling at
/// once. After approval the GitHub account is read (`GET /user`), for the
/// user to confirm before anything is linked.
library;

import 'dart:async';

import '../data/github_api.dart';
import '../data/github_oauth.dart';
import '../domain/github_failure.dart';
import '../domain/github_models.dart';

sealed class DeviceAuthorizationOutcome {
  const DeviceAuthorizationOutcome();
}

/// Approved on GitHub: the tokens and the account they act for, still to
/// be confirmed by the user and stored.
final class DeviceAuthorized extends DeviceAuthorizationOutcome {
  const DeviceAuthorized(this.tokens, this.user);

  final GitHubTokenPair tokens;
  final GitHubUser user;
}

final class DeviceAuthorizationCancelled extends DeviceAuthorizationOutcome {
  const DeviceAuthorizationCancelled();
}

final class DeviceAuthorizationDenied extends DeviceAuthorizationOutcome {
  const DeviceAuthorizationDenied();
}

final class DeviceAuthorizationExpired extends DeviceAuthorizationOutcome {
  const DeviceAuthorizationExpired();
}

/// Failed; [retry] says whether a new attempt may help (false for an app
/// configuration error).
final class DeviceAuthorizationFailed extends DeviceAuthorizationOutcome {
  const DeviceAuthorizationFailed(this.reason, {required this.retry});

  final String reason;
  final bool retry;
}

/// One attempt, as the UI drives it.
abstract interface class DeviceAuthorizationAttempt {
  /// Runs the attempt once; [onCode] receives the code to show.
  Future<DeviceAuthorizationOutcome> run({
    required void Function(DeviceCode code) onCode,
  });

  /// Stops the attempt: no poll is sent after this.
  void cancel();
}

final class DeviceAuthorization implements DeviceAuthorizationAttempt {
  DeviceAuthorization({
    required this.oauth,
    required this.api,
    DateTime Function()? now,
    Future<void> Function(Duration)? wait,
  }) : _now = now ?? DateTime.now,
       _wait = wait ?? Future<void>.delayed;

  final GitHubOAuth oauth;
  final GitHubApi api;
  final DateTime Function() _now;
  final Future<void> Function(Duration) _wait;

  final Completer<void> _cancelled = Completer<void>();
  bool _started = false;

  bool get isCancelled => _cancelled.isCompleted;

  @override
  void cancel() {
    if (!_cancelled.isCompleted) {
      _cancelled.complete();
    }
  }

  /// Runs the attempt once. [onCode] receives the code to show, only
  /// after GitHub issued it for this attempt.
  @override
  Future<DeviceAuthorizationOutcome> run({
    required void Function(DeviceCode code) onCode,
  }) async {
    if (_started) {
      throw StateError('A device authorization runs once; start a new one');
    }
    _started = true;
    final DeviceCode code;
    try {
      code = await oauth.requestCode();
    } on DeviceCodeRefused catch (e) {
      return DeviceAuthorizationFailed(e.reason, retry: !e.misconfigured);
    } on GitHubFailure catch (e) {
      return DeviceAuthorizationFailed(_reach(e), retry: true);
    }
    if (isCancelled) {
      return const DeviceAuthorizationCancelled();
    }
    onCode(code);
    Duration interval = code.interval;
    GitHubFailure? lastFailure;
    while (true) {
      await Future.any(<Future<void>>[_wait(interval), _cancelled.future]);
      if (isCancelled) {
        return const DeviceAuthorizationCancelled();
      }
      if (!_now().isBefore(code.expiresAt)) {
        return lastFailure == null
            ? const DeviceAuthorizationExpired()
            : DeviceAuthorizationFailed(_reach(lastFailure), retry: true);
      }
      final DevicePoll poll;
      try {
        poll = await oauth.poll(code);
      } on GitHubFailure catch (e) {
        // Transient: poll again at the next interval, until expiry.
        lastFailure = e;
        continue;
      }
      if (isCancelled) {
        // An approval that arrives after Cancel is not kept.
        return const DeviceAuthorizationCancelled();
      }
      lastFailure = null;
      switch (poll) {
        case DevicePending():
          continue;
        case DeviceSlowDown(interval: final Duration next):
          interval = next;
          continue;
        case DeviceGranted(:final GitHubTokenPair tokens):
          try {
            return DeviceAuthorized(tokens, await api.user(tokens.accessToken));
          } on GitHubFailure catch (e) {
            return DeviceAuthorizationFailed(_reach(e), retry: true);
          }
        case DeviceDenied():
          return const DeviceAuthorizationDenied();
        case DeviceExpired():
          return const DeviceAuthorizationExpired();
        case DeviceMisconfigured(:final String reason):
          return DeviceAuthorizationFailed(reason, retry: false);
        case DeviceFailed(:final String reason):
          return DeviceAuthorizationFailed(reason, retry: true);
      }
    }
  }

  static String _reach(GitHubFailure f) => switch (f.kind) {
    GitHubFailureKind.offline => 'GitHub could not be reached: no network.',
    GitHubFailureKind.connection => 'The connection to GitHub failed.',
    GitHubFailureKind.tls => "GitHub's certificate was not trusted.",
    GitHubFailureKind.rateLimited => 'GitHub asked Plumo to wait. Try later.',
    _ => 'GitHub refused the request.',
  };
}
