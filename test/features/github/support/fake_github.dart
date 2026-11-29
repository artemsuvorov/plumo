/// A fake GitHub on this device (M7, slice 2): one HTTP server that plays
/// both github.com (device flow, token refresh) and api.github.com, with
/// handlers set per test and every request recorded.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:plumo/features/github/domain/github_models.dart';

final class FakeRequest {
  FakeRequest(this.method, this.path, this.query, this.headers, this.body);

  final String method;
  final String path;
  final Map<String, String> query;
  final Map<String, String> headers;
  final String body;

  /// The body as a form.
  Map<String, String> get form => Uri.splitQueryString(body);

  /// The body as JSON.
  Object? get json => jsonDecode(body);

  String? get bearer {
    final String? a = headers['authorization'];
    return a != null && a.startsWith('Bearer ') ? a.substring(7) : null;
  }
}

final class FakeReply {
  const FakeReply(
    this.status, {
    this.json,
    this.text,
    this.headers = const <String, String>{},
    this.hang = false,
  });

  final int status;
  final Object? json;
  final String? text;
  final Map<String, String> headers;

  /// Never answers.
  final bool hang;
}

typedef FakeHandler = FutureOr<FakeReply> Function(FakeRequest request);

final class FakeGitHub {
  FakeGitHub._(this._server);

  static Future<FakeGitHub> start() async =>
      FakeGitHub._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0))
        .._listen();

  final HttpServer _server;
  final Map<String, FakeHandler> _handlers = <String, FakeHandler>{};
  final List<FakeRequest> requests = <FakeRequest>[];

  int get port => _server.port;

  /// Endpoints pointing at this server; clone URLs use [gitHost].
  GitHubEndpoints get endpoints => GitHubEndpoints(
    web: Uri.parse('http://127.0.0.1:$port'),
    api: Uri.parse('http://127.0.0.1:$port/api'),
    gitHost: '127.0.0.1',
  );

  /// Handles `METHOD path` (the API's paths start with `/api`).
  void on(String method, String path, FakeHandler handler) =>
      _handlers['$method $path'] = handler;

  List<FakeRequest> to(String method, String path) => <FakeRequest>[
    for (final FakeRequest r in requests)
      if (r.method == method && r.path == path) r,
  ];

  void _listen() {
    _server.listen((HttpRequest request) async {
      final String body = await utf8.decoder.bind(request).join();
      final Map<String, String> headers = <String, String>{};
      request.headers.forEach((String name, List<String> values) {
        headers[name.toLowerCase()] = values.join(', ');
      });
      final FakeRequest r = FakeRequest(
        request.method,
        request.uri.path,
        request.uri.queryParameters,
        headers,
        body,
      );
      requests.add(r);
      final FakeHandler? handler = _handlers['${r.method} ${r.path}'];
      final FakeReply reply = handler == null
          ? const FakeReply(
              404,
              json: <String, Object?>{'message': 'Not Found'},
            )
          : await handler(r);
      if (reply.hang) {
        return; // Never answered; closed with the server.
      }
      request.response.statusCode = reply.status;
      reply.headers.forEach(request.response.headers.set);
      if (reply.json != null) {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(reply.json));
      } else if (reply.text != null) {
        request.response.write(reply.text);
      }
      await request.response.close();
    });
  }

  Future<void> close() => _server.close(force: true);

  /// A repository as the API returns it, cloned from this server.
  Map<String, Object?> repositoryJson({
    required int id,
    String owner = 'octo',
    int ownerId = 1,
    required String name,
    bool private = true,
    String? defaultBranch,
  }) => <String, Object?>{
    'id': id,
    'name': name,
    'full_name': '$owner/$name',
    'private': private,
    'owner': <String, Object?>{'id': ownerId, 'login': owner},
    'clone_url': 'http://127.0.0.1:$port/$owner/$name.git',
    'default_branch': defaultBranch,
  };
}
