/// GitHub's OAuth endpoints for a GitHub App without a client secret
/// (ADR-017, sections 1 and 6): the device flow and token refresh. Only the
/// client ID is sent; no client secret or private key exists in the app.
library;

import '../../../core/redaction.dart';
import '../domain/github_failure.dart';
import '../domain/github_models.dart';
import 'github_http.dart';

/// A code GitHub issued after the user pressed Connect.
final class DeviceCode {
  const DeviceCode({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.expiresAt,
    required this.interval,
  });

  /// Secret: whoever polls with it receives the token.
  final String deviceCode;

  /// What the user types on GitHub, such as `WDJB-MJHT`.
  final String userCode;

  /// Always exactly [GitHubEndpoints.verificationUri]; checked on receipt.
  final Uri verificationUri;

  final DateTime expiresAt;

  /// The least time between two polls.
  final Duration interval;

  @override
  String toString() =>
      'DeviceCode(<secret>, $userCode, $verificationUri, until $expiresAt)';
}

/// One poll's answer.
sealed class DevicePoll {
  const DevicePoll();
}

final class DevicePending extends DevicePoll {
  const DevicePending();
}

/// Poll less often from now on: GitHub's new interval.
final class DeviceSlowDown extends DevicePoll {
  const DeviceSlowDown(this.interval);

  final Duration interval;
}

final class DeviceGranted extends DevicePoll {
  const DeviceGranted(this.tokens);

  final GitHubTokenPair tokens;
}

final class DeviceDenied extends DevicePoll {
  const DeviceDenied();
}

final class DeviceExpired extends DevicePoll {
  const DeviceExpired();
}

/// The app's registration or configuration is wrong: device flow off,
/// unknown client, or tokens that do not expire. Retrying does not help.
final class DeviceMisconfigured extends DevicePoll {
  const DeviceMisconfigured(this.reason);

  final String reason;
}

/// Anything else, including an unknown error code: the attempt failed,
/// and a new attempt may work.
final class DeviceFailed extends DevicePoll {
  const DeviceFailed(this.reason);

  final String reason;
}

/// Refreshing was refused for good: the refresh token is expired, used,
/// or revoked (`bad_refresh_token`). The user connects again.
final class RefreshRejected implements Exception {
  const RefreshRejected(this.reason);

  final String reason;

  @override
  String toString() => 'RefreshRejected($reason)';
}

/// The answer to a device-code request that cannot be used.
final class DeviceCodeRefused implements Exception {
  const DeviceCodeRefused(this.reason, {this.misconfigured = false});

  final String reason;
  final bool misconfigured;

  @override
  String toString() => 'DeviceCodeRefused($reason)';
}

final class GitHubOAuth {
  GitHubOAuth(
    this._http, {
    required this.app,
    GitHubEndpoints? endpoints,
    DateTime Function()? now,
  }) : endpoints = endpoints ?? GitHubEndpoints.github,
       _now = now ?? DateTime.now;

  final GitHubHttp _http;
  final GitHubAppConfig app;
  final GitHubEndpoints endpoints;
  final DateTime Function() _now;

  /// The scope Plumo asks for (owner, 2026-11-29). GitHub Apps do not use
  /// OAuth scopes; refresh tokens come from the app's "Expire user
  /// authorization tokens" setting, and every grant is checked for one
  /// (ADR-017, section 1).
  static const String scope = 'offline_access';

  Uri _web(String path) => endpoints.web.replace(path: path);

  /// `POST /login/device/code`. Throws [DeviceCodeRefused] when the answer
  /// cannot be used, including a verification URI that is not exactly
  /// GitHub's; [GitHubFailure] when GitHub cannot be reached.
  Future<DeviceCode> requestCode() async {
    final GitHubReply reply = await _http.send(
      'POST',
      _web('/login/device/code'),
      form: <String, String>{'client_id': app.clientId, 'scope': scope},
      accept: 'application/json',
    );
    if (!reply.ok) {
      throw _http.failureOf(reply);
    }
    final Map<String, Object?> body = reply.json;
    final Object? error = body['error'];
    if (error is String) {
      throw DeviceCodeRefused(
        _describe(error),
        misconfigured: _misconfiguration.contains(error),
      );
    }
    final Object? deviceCode = body['device_code'];
    final Object? userCode = body['user_code'];
    final Object? uri = body['verification_uri'];
    final Object? expiresIn = body['expires_in'];
    final Object? interval = body['interval'];
    if (deviceCode is! String ||
        deviceCode.isEmpty ||
        userCode is! String ||
        userCode.isEmpty ||
        uri is! String ||
        expiresIn is! int) {
      throw const DeviceCodeRefused('GitHub sent an incomplete device code');
    }
    // Only GitHub's own page is ever shown or opened (ADR-017, section 1).
    if (uri != endpoints.verificationUri.toString()) {
      throw const DeviceCodeRefused(
        'GitHub sent an unexpected verification page, so Plumo stopped',
      );
    }
    return DeviceCode(
      deviceCode: deviceCode,
      userCode: userCode,
      verificationUri: endpoints.verificationUri,
      expiresAt: _now().add(Duration(seconds: expiresIn)),
      interval: Duration(
        seconds: interval is int && interval > 0 ? interval : 5,
      ),
    );
  }

  /// One `POST /login/oauth/access_token` with the device code. Network
  /// failures throw [GitHubFailure]; the caller waits and polls again.
  Future<DevicePoll> poll(DeviceCode code) async {
    final DateTime issued = _now();
    final GitHubReply reply = await _http.send(
      'POST',
      _web('/login/oauth/access_token'),
      form: <String, String>{
        'client_id': app.clientId,
        'device_code': code.deviceCode,
        'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
      },
      accept: 'application/json',
    );
    if (!reply.ok) {
      throw _http.failureOf(reply);
    }
    final Map<String, Object?> body = reply.json;
    final Object? error = body['error'];
    if (error is String) {
      return switch (error) {
        'authorization_pending' => const DevicePending(),
        'slow_down' => DeviceSlowDown(
          Duration(
            seconds: body['interval'] is int
                ? body['interval']! as int
                : code.interval.inSeconds + 5,
          ),
        ),
        'expired_token' || 'token_expired' => const DeviceExpired(),
        'access_denied' => const DeviceDenied(),
        _ when _misconfiguration.contains(error) => DeviceMisconfigured(
          _describe(error),
        ),
        _ => DeviceFailed(_describe(error)),
      };
    }
    final GitHubTokenPair? tokens = _tokensOf(body, issued);
    return tokens == null
        ? const DeviceMisconfigured(
            'GitHub issued a token that does not expire or cannot be '
            'refreshed. The GitHub App must have "Expire user authorization '
            'tokens" turned on. Nothing was stored.',
          )
        : DeviceGranted(tokens);
  }

  /// `POST /login/oauth/access_token` with the refresh token, without a
  /// client secret (device-flow tokens refresh without one, ADR-017,
  /// section 6). The old pair stops working once GitHub has answered.
  /// Throws [RefreshRejected] for good, [GitHubFailure] when the outcome is
  /// unknown (no answer, or an answer that was not read).
  Future<GitHubTokenPair> refresh(String refreshToken) async {
    final DateTime issued = _now();
    final GitHubReply reply = await _http.send(
      'POST',
      _web('/login/oauth/access_token'),
      form: <String, String>{
        'client_id': app.clientId,
        'grant_type': 'refresh_token',
        'refresh_token': refreshToken,
      },
      accept: 'application/json',
    );
    if (!reply.ok) {
      throw _http.failureOf(reply);
    }
    final Map<String, Object?> body = reply.json;
    final Object? error = body['error'];
    if (error is String) {
      if (error == 'bad_refresh_token' ||
          error == 'unauthorized' ||
          _misconfiguration.contains(error)) {
        throw RefreshRejected(_describe(error));
      }
      throw GitHubFailure(GitHubFailureKind.server, _describe(error));
    }
    final GitHubTokenPair? tokens = _tokensOf(body, issued);
    if (tokens == null) {
      throw const RefreshRejected(
        'GitHub refreshed without a new refresh token',
      );
    }
    return tokens;
  }

  /// A grant with both tokens and both expiries, or null: Plumo never
  /// keeps a token that does not expire (owner, 2026-11-29).
  static GitHubTokenPair? _tokensOf(Map<String, Object?> body, DateTime at) {
    final Object? access = body['access_token'];
    final Object? accessIn = body['expires_in'];
    final Object? refresh = body['refresh_token'];
    final Object? refreshIn = body['refresh_token_expires_in'];
    if (access is! String ||
        access.isEmpty ||
        refresh is! String ||
        refresh.isEmpty ||
        accessIn is! int ||
        refreshIn is! int ||
        accessIn <= 0 ||
        refreshIn <= 0) {
      return null;
    }
    return GitHubTokenPair(
      accessToken: access,
      accessExpiresAt: at.add(Duration(seconds: accessIn)),
      refreshToken: refresh,
      refreshExpiresAt: at.add(Duration(seconds: refreshIn)),
    );
  }

  static const Set<String> _misconfiguration = <String>{
    'device_flow_disabled',
    'incorrect_client_credentials',
    'unsupported_grant_type',
  };

  static String _describe(String error) => switch (error) {
    'device_flow_disabled' =>
      "The GitHub App does not allow device sign-in. Its registration's "
          '"Enable Device Flow" setting must be on.',
    'incorrect_client_credentials' =>
      "GitHub does not know this build's GitHub App.",
    'unsupported_grant_type' => 'GitHub refused the sign-in method.',
    'incorrect_device_code' => 'GitHub did not accept the code.',
    'unverified_user_email' =>
      'Your GitHub account has no verified email address. Verify it on '
          'GitHub, then connect again.',
    'bad_refresh_token' =>
      'The GitHub connection was revoked, expired, or used elsewhere.',
    _ => redactSecrets('GitHub answered "$error".'),
  };
}
