/// HTTPS to GitHub through `dart:io` (M7, slice 2). TLS verification is
/// the platform's and is never turned off: no `badCertificateCallback`.
/// Redirects are not followed, so a token is never sent to another host.
/// Every failure is a [GitHubFailure] with its text redacted.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../../core/redaction.dart';
import '../domain/github_failure.dart';

final class GitHubReply {
  const GitHubReply(this.status, this.headers, this.body);

  final int status;

  /// Lower-case names; repeated values joined with `, `.
  final Map<String, String> headers;
  final Uint8List body;

  String get text => utf8.decode(body, allowMalformed: true);

  bool get ok => status >= 200 && status < 300;

  /// The body as a JSON object.
  Map<String, Object?> get json {
    try {
      final Object? decoded = jsonDecode(text);
      if (decoded is Map<String, Object?>) {
        return decoded;
      }
    } on FormatException {
      // Below.
    }
    throw const GitHubFailure(
      GitHubFailureKind.malformed,
      'GitHub replied with something that is not a JSON object',
    );
  }
}

/// A socket failure as offline (no name resolution, no route) or as a
/// connection failure.
GitHubFailure socketFailure(SocketException e) {
  final String text = '$e'.toLowerCase();
  final bool offline =
      text.contains('failed host lookup') ||
      text.contains('no address associated') ||
      text.contains('network is unreachable');
  return GitHubFailure(
    offline ? GitHubFailureKind.offline : GitHubFailureKind.connection,
    redactSecrets('$e'),
  );
}

final class GitHubHttp {
  GitHubHttp({
    HttpClient? client,
    this.timeout = const Duration(seconds: 30),
    DateTime Function()? now,
  }) : _client = client ?? HttpClient(),
       _now = now ?? DateTime.now {
    _client
      ..connectionTimeout = timeout
      ..idleTimeout = const Duration(seconds: 15)
      ..userAgent = 'Plumo';
  }

  final HttpClient _client;
  final DateTime Function() _now;

  /// Bounds connecting and each whole request.
  final Duration timeout;

  /// Sends a request. [form] is sent as `application/x-www-form-urlencoded`,
  /// [json] as JSON; [token] as a bearer token. [accept] defaults to
  /// GitHub's JSON. Network failures throw [GitHubFailure]; HTTP statuses
  /// are returned as they are, for [failureOf] or the caller.
  Future<GitHubReply> send(
    String method,
    Uri uri, {
    String? token,
    Map<String, String>? form,
    Object? json,
    String accept = 'application/vnd.github+json',
  }) async {
    try {
      return await _send(
        method,
        uri,
        token,
        form,
        json,
        accept,
      ).timeout(timeout);
    } on GitHubFailure {
      rethrow;
    } on TimeoutException {
      throw GitHubFailure(
        GitHubFailureKind.connection,
        'No answer from ${uri.host} within ${timeout.inSeconds} s',
      );
    } on HandshakeException catch (e) {
      throw GitHubFailure(GitHubFailureKind.tls, redactSecrets('$e'));
    } on TlsException catch (e) {
      throw GitHubFailure(GitHubFailureKind.tls, redactSecrets('$e'));
    } on SocketException catch (e) {
      throw socketFailure(e);
    } on HttpException catch (e) {
      throw GitHubFailure(GitHubFailureKind.connection, redactSecrets('$e'));
    } on IOException catch (e) {
      throw GitHubFailure(GitHubFailureKind.connection, redactSecrets('$e'));
    }
  }

  Future<GitHubReply> _send(
    String method,
    Uri uri,
    String? token,
    Map<String, String>? form,
    Object? json,
    String accept,
  ) async {
    final HttpClientRequest request = await _client.openUrl(method, uri);
    request
      ..followRedirects = false
      ..persistentConnection = true;
    request.headers
      ..set(HttpHeaders.acceptHeader, accept)
      ..set('X-GitHub-Api-Version', '2022-11-28');
    if (token != null) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    if (form != null) {
      request.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
        charset: 'utf-8',
      );
      request.write(
        form.entries
            .map(
              (MapEntry<String, String> e) =>
                  '${Uri.encodeQueryComponent(e.key)}='
                  '${Uri.encodeQueryComponent(e.value)}',
            )
            .join('&'),
      );
    } else if (json != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(json));
    }
    final HttpClientResponse response = await request.close();
    final BytesBuilder bytes = BytesBuilder(copy: false);
    await for (final List<int> chunk in response) {
      bytes.add(chunk);
    }
    final Map<String, String> headers = <String, String>{};
    response.headers.forEach((String name, List<String> values) {
      headers[name.toLowerCase()] = values.join(', ');
    });
    return GitHubReply(response.statusCode, headers, bytes.takeBytes());
  }

  /// The failure an unsuccessful [reply] means.
  GitHubFailure failureOf(GitHubReply reply) {
    final int status = reply.status;
    final String message = redactSecrets(_messageOf(reply));
    final Map<String, String> h = reply.headers;
    if (status == 401) {
      return GitHubFailure(
        GitHubFailureKind.unauthorized,
        message,
        status: status,
      );
    }
    final DateTime? retryAt = _retryAt(h);
    if (status == 429 ||
        (status == 403 &&
            (h['x-ratelimit-remaining'] == '0' ||
                h.containsKey('retry-after')))) {
      return GitHubFailure(
        GitHubFailureKind.rateLimited,
        message,
        status: status,
        retryAt: retryAt,
      );
    }
    if (status == 403 && h.containsKey('x-github-sso')) {
      return GitHubFailure(
        GitHubFailureKind.ssoRequired,
        message,
        status: status,
      );
    }
    if (status == 403) {
      final String accepted = h['x-accepted-github-permissions'] ?? '';
      return GitHubFailure(
        GitHubFailureKind.forbidden,
        message,
        status: status,
        acceptedPermissions: <String>[
          for (final String a in accepted.split(';'))
            if (a.trim().isNotEmpty) a.trim(),
        ],
      );
    }
    if (status == 404 || status == 410) {
      return GitHubFailure(GitHubFailureKind.notFound, message, status: status);
    }
    if (status == 422) {
      return GitHubFailure(
        GitHubFailureKind.validation,
        message,
        status: status,
      );
    }
    return GitHubFailure(GitHubFailureKind.server, message, status: status);
  }

  DateTime? _retryAt(Map<String, String> h) {
    final int? after = int.tryParse(h['retry-after'] ?? '');
    if (after != null) {
      return _now().add(Duration(seconds: after));
    }
    final int? reset = int.tryParse(h['x-ratelimit-reset'] ?? '');
    if (reset != null && h['x-ratelimit-remaining'] == '0') {
      return DateTime.fromMillisecondsSinceEpoch(reset * 1000, isUtc: true);
    }
    return null;
  }

  static String _messageOf(GitHubReply reply) {
    try {
      final Object? body = jsonDecode(reply.text);
      if (body is Map<String, Object?>) {
        final List<String> parts = <String>[
          if (body['message'] is String) body['message']! as String,
          if (body['errors'] is List<Object?>)
            for (final Object? e in body['errors']! as List<Object?>)
              if (e is Map<String, Object?> && e['message'] is String)
                e['message']! as String,
        ];
        if (parts.isNotEmpty) {
          return 'HTTP ${reply.status}: ${parts.join('; ')}';
        }
      }
    } on FormatException {
      // Not JSON.
    }
    return 'HTTP ${reply.status}';
  }

  void close() => _client.close(force: true);
}
