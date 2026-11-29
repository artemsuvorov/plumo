/// The REST calls Plumo makes with a user access token (ADR-017, sections
/// 2, 3, and 8). Only what the app's three permissions allow: the user,
/// the installations and their repositories, repository creation, and
/// reading a vault's identity file. Never `/user/repos`, which lists
/// repositories the token cannot use (section 2).
library;

import 'dart:convert';
import 'dart:typed_data';

import '../../sync/domain/remote_scope.dart';
import '../domain/github_failure.dart';
import '../domain/github_models.dart';
import 'github_http.dart';

final class GitHubApi {
  GitHubApi(this._http, {GitHubEndpoints? endpoints})
    : endpoints = endpoints ?? GitHubEndpoints.github;

  final GitHubHttp _http;
  final GitHubEndpoints endpoints;

  /// Pages beyond this are not read: 100 per page, so 5,000 items.
  static const int _maxPages = 50;

  Uri _api(String path, [Map<String, String>? query]) => endpoints.api.replace(
    path: '${_trimmed(endpoints.api.path)}$path',
    queryParameters: query,
  );

  static String _trimmed(String p) =>
      p.endsWith('/') ? p.substring(0, p.length - 1) : p;

  Future<Map<String, Object?>> _get(Uri uri, String token) async {
    final GitHubReply reply = await _http.send('GET', uri, token: token);
    if (!reply.ok) {
      throw _http.failureOf(reply);
    }
    return reply.json;
  }

  /// `GET /user`: who the token acts for.
  Future<GitHubUser> user(String token) async =>
      _userOf(await _get(_api('/user'), token));

  /// `GET /user/installations`: the installations the token can use.
  Future<List<GitHubInstallation>> installations(String token) async {
    final List<GitHubInstallation> out = <GitHubInstallation>[];
    for (int page = 1; page <= _maxPages; page++) {
      final Map<String, Object?> body = await _get(
        _api('/user/installations', <String, String>{
          'per_page': '100',
          'page': '$page',
        }),
        token,
      );
      final List<Object?> items = _list(body, 'installations');
      out.addAll(items.map(_installationOf));
      if (items.length < 100) {
        break;
      }
    }
    return out;
  }

  /// `GET /user/installations/{id}/repositories`: what the token can
  /// reach through one installation.
  Future<List<GitHubRepository>> installationRepositories(
    String token,
    int installationId,
  ) async {
    final List<GitHubRepository> out = <GitHubRepository>[];
    for (int page = 1; page <= _maxPages; page++) {
      final Map<String, Object?> body = await _get(
        _api(
          '/user/installations/$installationId/repositories',
          <String, String>{'per_page': '100', 'page': '$page'},
        ),
        token,
      );
      final List<Object?> items = _list(body, 'repositories');
      out.addAll(items.map(_repositoryOf));
      if (items.length < 100) {
        break;
      }
    }
    return out;
  }

  /// `GET /repositories/{id}`: a repository by its immutable ID, which
  /// finds it again after a rename or a transfer (owner, 2026-11-29).
  Future<GitHubRepository> repository(String token, int id) async =>
      _repositoryOf(await _get(_api('/repositories/$id'), token));

  /// Creates an empty private repository: `POST /user/repos`, or `POST
  /// /orgs/{organization}/repos`. `private: true` is always sent, never
  /// left to a default, and a refusal never falls back to public (ADR-017,
  /// section 3).
  Future<GitHubRepository> createRepository(
    String token, {
    required String name,
    String? organization,
  }) async {
    final Uri uri = organization == null
        ? _api('/user/repos')
        : _api('/orgs/${Uri.encodeComponent(organization)}/repos');
    final GitHubReply reply = await _http.send(
      'POST',
      uri,
      token: token,
      json: <String, Object?>{
        'name': name,
        'private': true,
        'auto_init': false,
      },
    );
    if (reply.status != 201) {
      throw _http.failureOf(reply);
    }
    final GitHubRepository created = _repositoryOf(reply.json);
    if (!created.private) {
      // GitHub said yes but made it public: never accepted silently.
      throw GitHubFailure(
        GitHubFailureKind.malformed,
        'GitHub created ${created.fullName} without making it private',
      );
    }
    return created;
  }

  /// The names of the repository's branches that hold a vault
  /// (`vaults/<vaultId>`, ADR-015, section 5).
  Future<List<String>> vaultBranches(
    String token,
    GitHubRepository repository,
  ) async {
    final List<String> out = <String>[];
    for (int page = 1; page <= _maxPages; page++) {
      final GitHubReply reply = await _http.send(
        'GET',
        _api('/repositories/${repository.id}/branches', <String, String>{
          'per_page': '100',
          'page': '$page',
        }),
        token: token,
      );
      if (reply.status == 404 && page == 1) {
        // An empty repository has no branches yet; GitHub says 404.
        return out;
      }
      if (!reply.ok) {
        throw _http.failureOf(reply);
      }
      final List<Object?> items = _jsonList(reply);
      for (final Object? b in items) {
        final Object? name = b is Map<String, Object?> ? b['name'] : null;
        if (name is String && name.startsWith('vaults/')) {
          out.add(name);
        }
      }
      if (items.length < 100) {
        break;
      }
    }
    return out;
  }

  /// The raw bytes of [path] on [ref], or null when it is not there.
  Future<Uint8List?> fileBytes(
    String token,
    GitHubRepository repository,
    String path, {
    required String ref,
  }) async {
    final GitHubReply reply = await _http.send(
      'GET',
      _api('/repositories/${repository.id}/contents/$path', <String, String>{
        'ref': ref,
      }),
      token: token,
      accept: 'application/vnd.github.raw+json',
    );
    if (reply.status == 404) {
      return null;
    }
    if (!reply.ok) {
      throw _http.failureOf(reply);
    }
    return reply.body;
  }

  List<Object?> _jsonList(GitHubReply reply) {
    final Object? decoded;
    try {
      decoded = reply.text.isEmpty ? null : jsonDecode(reply.text);
    } on FormatException {
      throw const GitHubFailure(
        GitHubFailureKind.malformed,
        'GitHub replied with something that is not a JSON list',
      );
    }
    if (decoded is List<Object?>) {
      return decoded;
    }
    throw const GitHubFailure(
      GitHubFailureKind.malformed,
      'GitHub replied with something that is not a JSON list',
    );
  }

  static List<Object?> _list(Map<String, Object?> body, String key) {
    final Object? v = body[key];
    if (v is List<Object?>) {
      return v;
    }
    throw GitHubFailure(
      GitHubFailureKind.malformed,
      'GitHub replied without "$key"',
    );
  }

  static GitHubUser _userOf(Object? json) {
    final Map<String, Object?> m = _map(json);
    return GitHubUser(id: _int(m, 'id'), login: _string(m, 'login'));
  }

  static GitHubInstallation _installationOf(Object? json) {
    final Map<String, Object?> m = _map(json);
    final Map<String, Object?> account = _map(m['account']);
    return GitHubInstallation(
      id: _int(m, 'id'),
      accountId: _int(account, 'id'),
      accountLogin: _string(account, 'login'),
      organization: account['type'] == 'Organization',
      allRepositories: m['repository_selection'] == 'all',
    );
  }

  GitHubRepository _repositoryOf(Object? json) {
    final Map<String, Object?> m = _map(json);
    final Map<String, Object?> owner = _map(m['owner']);
    final String clone = _string(m, 'clone_url');
    final Uri? url = Uri.tryParse(clone);
    final bool usable = endpoints.gitOnThisDevice
        ? isRemoteOnThisDevice(clone)
        : url != null &&
              url.scheme == endpoints.web.scheme &&
              url.host == endpoints.gitHost &&
              url.userInfo.isEmpty;
    if (!usable) {
      throw GitHubFailure(
        GitHubFailureKind.malformed,
        'GitHub gave a clone URL Plumo does not use',
      );
    }
    final Object? branch = m['default_branch'];
    return GitHubRepository(
      id: _int(m, 'id'),
      ownerId: _int(owner, 'id'),
      ownerLogin: _string(owner, 'login'),
      name: _string(m, 'name'),
      private: m['private'] == true,
      cloneUrl: clone,
      defaultBranch: branch is String ? branch : null,
    );
  }

  static Map<String, Object?> _map(Object? v) {
    if (v is Map<String, Object?>) {
      return v;
    }
    throw const GitHubFailure(
      GitHubFailureKind.malformed,
      'GitHub replied with an unexpected shape',
    );
  }

  static int _int(Map<String, Object?> m, String key) {
    final Object? v = m[key];
    if (v is int) {
      return v;
    }
    throw GitHubFailure(GitHubFailureKind.malformed, 'GitHub sent no "$key"');
  }

  static String _string(Map<String, Object?> m, String key) {
    final Object? v = m[key];
    if (v is String && v.isNotEmpty) {
      return v;
    }
    throw GitHubFailure(GitHubFailureKind.malformed, 'GitHub sent no "$key"');
  }
}
