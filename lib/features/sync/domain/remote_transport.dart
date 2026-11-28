/// Moving a vault's sync target to and from its remote (ADR-014, sections
/// 1, 4, and 6; doc 18, "Publishing"). Provider-neutral: no Git terms.
library;

import 'history.dart';

/// What a remote asks for. Held in memory only; never in a URL, a log, a
/// file, or a message (ADR-017, section 8).
final class Credential {
  const Credential({required this.user, required this.secret});

  final String user;
  final String secret;

  @override
  String toString() => 'Credential($user, <secret>)';
}

/// Supplies credentials for a remote. It answers at once, from what it
/// already holds: it never waits for the UI, the network, or other
/// unbounded work, because no transport timeout bounds it (M6,
/// "Cancellation, transport timeouts, and deadlines"). M6 ships no
/// provider that holds a secret.
abstract interface class CredentialProvider {
  Credential? credentialsFor(String remoteUrl);
}

/// The provider for remotes that need no credentials, such as the local
/// bare remotes of M6's tests.
final class NoCredentials implements CredentialProvider {
  const NoCredentials();

  @override
  Credential? credentialsFor(String remoteUrl) => null;
}

/// Why a transfer failed, told apart for the user (doc 16; ADR-014,
/// section 6).
enum TransportFailureKind {
  /// No network, or the remote's host could not be found.
  offline,

  /// The connection could not be made, was dropped, or timed out.
  connection,

  /// The remote refused the credentials, or asked for some and got none.
  authentication,

  /// The remote's certificate was refused (verification is never off).
  tls,

  /// The remote does not have what was asked for.
  notFound,

  /// A local file could not be read or written.
  disk,

  /// Anything not recognized.
  other,
}

final class TransportFailure {
  const TransportFailure(this.kind, this.message);

  final TransportFailureKind kind;

  /// What happened, with credentials taken out. For logs and details,
  /// not as the user's message.
  final String message;

  @override
  String toString() => '${kind.name}: $message';
}

sealed class FetchOutcome {
  const FetchOutcome();
}

/// The remote's revision of the target, now available locally; null when
/// the remote has no such target yet.
final class Fetched extends FetchOutcome {
  const Fetched(this.remote);

  final Revision? remote;

  @override
  String toString() => 'Fetched($remote)';
}

/// Cancelled by the user; nothing local changed.
final class FetchCancelled extends FetchOutcome {
  const FetchCancelled();

  @override
  String toString() => 'FetchCancelled';
}

/// Failed; nothing local changed.
final class FetchFailed extends FetchOutcome {
  const FetchFailed(this.failure);

  final TransportFailure failure;

  @override
  String toString() => 'FetchFailed($failure)';
}

/// The outcome of a push. Only [PushSucceeded] means the remote holds the
/// pushed revision; only [PushNotStarted] means it certainly does not.
sealed class PushOutcome {
  const PushOutcome();
}

/// The remote confirmed that the target now names the pushed revision.
final class PushSucceeded extends PushOutcome {
  const PushSucceeded();

  @override
  String toString() => 'PushSucceeded';
}

/// The remote refused the update, for example because it moved on. A
/// push is never forced: the next step fetches and integrates.
final class PushRefused extends PushOutcome {
  const PushRefused(this.reason);

  final String reason;

  @override
  String toString() => 'PushRefused($reason)';
}

/// The push started, and then failed or ended without the remote's
/// confirmation: whether the remote took the update is unknown. The caller
/// records this and fetches before any retry; it never retries blindly
/// (owner, 2026-11-28).
final class PushUncertain extends PushOutcome {
  const PushUncertain(this.failure);

  final TransportFailure failure;

  @override
  String toString() => 'PushUncertain($failure)';
}

/// Nothing was sent: cancelled before the push started, or it could not
/// start.
final class PushNotStarted extends PushOutcome {
  const PushNotStarted({this.failure});

  /// Null when cancelled.
  final TransportFailure? failure;

  bool get cancelled => failure == null;

  @override
  String toString() => 'PushNotStarted(${failure ?? 'cancelled'})';
}

/// Cancels a fetch, or a push that has not started yet (owner,
/// 2026-11-28). One per transfer. It lives on the caller's isolate, so the
/// caller and the transport see one order of events.
final class TransferCancellation {
  bool _requested = false;
  bool _started = false;
  final List<void Function()> _listeners = <void Function()>[];
  final List<void Function()> _pushListeners = <void Function()>[];

  /// Whether the caller asked to cancel.
  bool get requested => _requested;

  /// Whether a push has started, so cancelling no longer applies.
  bool get pushStarted => _started;

  /// Asks to cancel: false once a push has started, true otherwise. A
  /// fetch stops at libgit2's next progress report.
  bool cancel() {
    if (_started) {
      return false;
    }
    if (!_requested) {
      _requested = true;
      for (final void Function() listener in List.of(_listeners)) {
        listener();
      }
    }
    return true;
  }

  /// For the transport: called right before a push starts. False when the
  /// caller has cancelled, and the push must not start; true otherwise,
  /// and from then on [cancel] has no effect.
  bool startPush() {
    if (_requested) {
      return false;
    }
    _started = true;
    for (final void Function() listener in List.of(_pushListeners)) {
      listener();
    }
    return true;
  }

  /// [listener] runs when a push starts, from which point [cancel] has no
  /// effect: for showing Cancel as unavailable.
  void onPushStart(void Function() listener) => _pushListeners.add(listener);

  /// For the transport: [listener] runs when [cancel] takes effect.
  void onCancel(void Function() listener) => _listeners.add(listener);
}

abstract interface class RemoteTransport {
  /// Brings the remote's revision of [target], and only that target, into
  /// local history. [onProgress] receives received and total object
  /// counts. [cancellation] stops it at libgit2's next progress report.
  Future<FetchOutcome> fetch(
    String target, {
    CredentialProvider credentials = const NoCredentials(),
    void Function(int received, int total)? onProgress,
    TransferCancellation? cancellation,
  });

  /// Sends [target] to the remote, never forced. [cancellation] applies
  /// only until the push starts.
  Future<PushOutcome> push(
    String target, {
    CredentialProvider credentials = const NoCredentials(),
    TransferCancellation? cancellation,
  });
}
