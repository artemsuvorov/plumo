/// One GitHub account's credentials on this device (ADR-017, sections 4
/// and 6): the only code that refreshes them.
///
/// - [prepare] is async: before each transfer, it makes sure the access
///   token is valid for at least [margin], refreshing when it is not.
/// - [credentialsFor] is synchronous and never waits (M6, clarifications):
///   it returns only what [prepare] left.
///
/// Refresh is serialized: callers in this process share one in-flight
/// refresh, and processes take the account's [AccountLock], then read the
/// record again, using another process's refresh when its generation
/// changed. The rotated pair is persisted as one entry before it is handed
/// out. A refresh whose outcome is unknown leaves a marker; the next
/// attempt tries the stored refresh token once, and a rejection then means
/// the rotation was interrupted and its pair lost: Reconnect required
/// (owner, 2026-11-29). No client secret is used anywhere.
library;

import '../../../core/redaction.dart';
import '../../sync/domain/remote_transport.dart';
import '../domain/credential_store.dart';
import '../domain/github_failure.dart';
import '../domain/github_models.dart';
import 'account_lock.dart';
import 'github_oauth.dart';

/// Why the account needs the device flow again.
enum ReconnectReason {
  /// No record on this device.
  noCredential,

  /// A record that could not be read, or a reset secure store.
  unreadable,

  /// The refresh token's six months ran out.
  refreshExpired,

  /// GitHub refused the refresh token with no refresh in progress: the
  /// authorization was revoked, or the token was used elsewhere.
  revokedOrUsedElsewhere,

  /// A refresh was interrupted after GitHub rotated the pair and before
  /// Plumo stored it.
  lostDuringRefresh,

  /// A fresh token was still refused.
  rejected,
}

sealed class CredentialPreparation {
  const CredentialPreparation();
}

/// A valid access token is held for [credentialsFor].
final class CredentialReady extends CredentialPreparation {
  const CredentialReady(this.accessToken);

  /// Secret.
  final String accessToken;

  @override
  String toString() => 'CredentialReady(<secret>)';
}

/// The device flow must run again; local data is unaffected.
final class CredentialReconnectRequired extends CredentialPreparation {
  const CredentialReconnectRequired(this.reason);

  final ReconnectReason reason;

  @override
  String toString() => 'CredentialReconnectRequired(${reason.name})';
}

/// Not now: GitHub or secure storage could not be reached. Nothing was
/// lost; a later attempt may work.
final class CredentialUnavailable extends CredentialPreparation {
  const CredentialUnavailable(
    this.message, {
    this.failure,
    this.unconfirmed = false,
  });

  final String message;
  final GitHubFailure? failure;

  /// A credential write was not confirmed: no stored token is used until
  /// the app restarts.
  final bool unconfirmed;

  @override
  String toString() => 'CredentialUnavailable($message)';
}

final class GitHubCredentialProvider implements CredentialProvider {
  GitHubCredentialProvider({
    required this.userId,
    required this.credentials,
    required this.refresh,
    required this.lock,
    this.gitHost = 'github.com',
    this.margin = const Duration(minutes: 30),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final int userId;
  final GitHubCredentials credentials;

  /// GitHub's refresh ([GitHubOAuth.refresh]).
  final Future<GitHubTokenPair> Function(String refreshToken) refresh;
  final AccountLock lock;
  final String gitHost;

  /// How long an access token must stay valid when a transfer starts.
  final Duration margin;
  final DateTime Function() _now;

  /// User name for Git over HTTPS with a GitHub token (ADR-017, section 4).
  static const String gitUser = 'x-access-token';

  GitHubTokenPair? _held;
  Future<CredentialPreparation>? _inFlight;

  /// Makes a token valid for [margin] available; [force] refreshes even
  /// when the held one looks valid (after the remote refused it).
  Future<CredentialPreparation> prepare({bool force = false}) {
    final Future<CredentialPreparation>? running = _inFlight;
    if (running != null) {
      return running;
    }
    final Future<CredentialPreparation> next = _prepare(force)
        .whenComplete(() => _inFlight = null);
    return _inFlight = next;
  }

  /// Drops the held token, so the next [prepare] refreshes.
  void invalidate() => _held = null;

  @override
  Credential? credentialsFor(String remoteUrl) {
    final GitHubTokenPair? held = _held;
    final Uri? url = Uri.tryParse(remoteUrl);
    // A token read before an unconfirmed write came from the same store:
    // none is used until the app restarts.
    if (credentials.store.writesUnconfirmed) {
      _held = null;
      return null;
    }
    if (held == null ||
        url == null ||
        url.scheme != 'https' ||
        url.host != gitHost ||
        !_now().isBefore(held.accessExpiresAt)) {
      return null;
    }
    return Credential(user: gitUser, secret: held.accessToken);
  }

  Future<CredentialPreparation> _prepare(bool force) async {
    // Plain type tests rather than a switch with a late-assigned final:
    // Dart 3.14's AOT compiler crashed on that form here (linearscan.cc,
    // "unreachable code") when building release apps.
    try {
      final CredentialRead read = await credentials.load(userId);
      if (read is CredentialStoreUnavailable) {
        _held = null;
        return CredentialUnavailable(
          read.message,
          unconfirmed: read.unconfirmed,
        );
      }
      if (read is! CredentialFound) {
        _held = null;
        final bool unreadable = read is CredentialMissing && read.unreadable;
        return CredentialReconnectRequired(
          unreadable
              ? ReconnectReason.unreadable
              : ReconnectReason.noCredential,
        );
      }
      final GitHubCredentialRecord record = read.record;
      final RefreshMarker? marker = await credentials.marker(userId);
      final bool interrupted =
          marker != null && marker.generation == record.generation;
      if (!force && !interrupted && _validForMargin(record.tokens)) {
        return _ready(record.tokens);
      }
      return await lock.hold(userId, () => _refreshLocked(record, force));
    } on SecureStoreFailure catch (e) {
      _held = null;
      return CredentialUnavailable(
        e.message,
        unconfirmed: e is SecureStoreUnconfirmed,
      );
    }
  }

  Future<CredentialPreparation> _refreshLocked(
    GitHubCredentialRecord seen,
    bool force,
  ) async {
    // Another process may have refreshed while this one waited.
    final CredentialRead again = await credentials.load(userId);
    if (again is! CredentialFound) {
      _held = null;
      return again is CredentialStoreUnavailable
          ? CredentialUnavailable(again.message, unconfirmed: again.unconfirmed)
          : const CredentialReconnectRequired(ReconnectReason.unreadable);
    }
    GitHubCredentialRecord record = again.record;
    final RefreshMarker? marker = await credentials.marker(userId);
    if (marker != null && marker.generation != record.generation) {
      // A refresh that finished: its marker outlived it.
      await credentials.clearMarker(userId);
    }
    final bool interrupted =
        marker != null && marker.generation == record.generation;
    if (record.generation != seen.generation && !interrupted) {
      if (_validForMargin(record.tokens)) {
        return _ready(record.tokens);
      }
    } else if (!force && !interrupted && _validForMargin(record.tokens)) {
      return _ready(record.tokens);
    }
    if (!_now().isBefore(record.tokens.refreshExpiresAt)) {
      await credentials.forget(userId);
      _held = null;
      return const CredentialReconnectRequired(ReconnectReason.refreshExpired);
    }

    // From here the old pair may die at any moment: GitHub rotates it as
    // soon as it accepts the request.
    await credentials.setMarker(
      userId,
      RefreshMarker(generation: record.generation, startedAt: _now()),
    );
    final GitHubTokenPair fresh;
    try {
      fresh = await refresh(record.tokens.refreshToken);
    } on RefreshRejected {
      await credentials.forget(userId);
      _held = null;
      return CredentialReconnectRequired(
        interrupted
            ? ReconnectReason.lostDuringRefresh
            : ReconnectReason.revokedOrUsedElsewhere,
      );
    } on GitHubFailure catch (e) {
      // Unknown outcome: the marker stays, and the next attempt tries the
      // stored refresh token once.
      _held = null;
      return CredentialUnavailable(redactSecrets(e.message), failure: e);
    }
    record = GitHubCredentialRecord(
      userId: userId,
      tokens: fresh,
      generation: record.generation + 1,
    );
    try {
      await credentials.save(record);
    } on SecureStoreUnconfirmed catch (e) {
      // Persistence unconfirmed: the new pair may or may not be on disk, so
      // neither pair is trusted, nothing is deleted, and this process uses
      // no stored token until a restart reads the disk again (owner,
      // 2026-11-29). The marker stays: after the restart, a stored new pair
      // is used as it is, and a stored old pair is tried once, as for any
      // interrupted refresh.
      _held = null;
      return CredentialUnavailable(e.message, unconfirmed: true);
    } on SecureStoreFailure {
      // GitHub rotated, and the new pair could not be kept.
      _held = null;
      try {
        await credentials.forget(userId);
      } on SecureStoreFailure {
        // The marker stays; the next attempt ends the same way.
      }
      return const CredentialReconnectRequired(
        ReconnectReason.lostDuringRefresh,
      );
    }
    await credentials.clearMarker(userId);
    return _ready(fresh);
  }

  bool _validForMargin(GitHubTokenPair t) =>
      _now().add(margin).isBefore(t.accessExpiresAt);

  CredentialReady _ready(GitHubTokenPair t) {
    _held = t;
    return CredentialReady(t.accessToken);
  }
}
