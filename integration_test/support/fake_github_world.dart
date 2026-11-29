import 'dart:io';
import 'dart:typed_data';

import 'package:git2dart/git2dart.dart' as g2;
import 'package:path/path.dart' as p;
import 'package:plumo/features/github/domain/github_models.dart';

import '../../test/features/github/support/fake_github.dart';

/// One repository of the fake world: its REST identity, and the local bare
/// Git repository that stands in for its Git.
final class WorldRepo {
  WorldRepo(this.id, this.name, this.path, {this.private = true});

  final int id;
  String name;

  /// The bare repository's folder: its clone URL, on this device.
  String path;
  bool private;

  /// In Plumo's installation: listed and reachable through the API.
  bool accessible = true;

  /// Its Git still answers at [path].
  bool get gitReachable => Directory(path).existsSync();
}

/// A fake GitHub for the end-to-end suite (M7, 2026-11-30): one HTTP
/// server for the device flow, the REST API, and the installation, with
/// state that behaves like GitHub's (repositories created, listed, renamed,
/// removed from Plumo's access), and real local bare repositories for Git,
/// read back for branches and contents as GitHub would.
final class FakeGitHubWorld {
  FakeGitHubWorld._(this.gh, this.root);

  static Future<FakeGitHubWorld> start(String root) async {
    final FakeGitHubWorld w = FakeGitHubWorld._(await FakeGitHub.start(), root);
    w._serve();
    return w;
  }

  final FakeGitHub gh;
  final String root;

  static const int userId = 583231;
  static const String login = 'octocat';
  static const int installationId = 7;

  /// Whether Plumo is installed on the account.
  bool installed = true;

  /// Whether the next device-flow poll is approved (the user approved in
  /// the browser).
  bool approve = true;

  final Map<int, WorldRepo> repos = <int, WorldRepo>{};
  int _nextId = 100;
  int _tokens = 0;

  /// Real clone URLs are folders on this device: never set for github.com.
  GitHubEndpoints get endpoints => GitHubEndpoints(
    web: gh.endpoints.web,
    api: gh.endpoints.api,
    gitHost: gh.endpoints.gitHost,
    gitOnThisDevice: true,
  );

  /// A private repository, empty, in the installation.
  WorldRepo addRepository(String name, {bool private = true}) {
    final int id = _nextId++;
    final String path = p.join(root, 'github', '$id-$name.git');
    Directory(path).createSync(recursive: true);
    g2.Repository.initBasic(path: path, bare: true).free();
    final WorldRepo r = WorldRepo(id, name, path, private: private);
    repos[id] = r;
    _serveRepo(r);
    return r;
  }

  WorldRepo? byName(String name) => repos.values
      .where((WorldRepo r) => r.name.toLowerCase() == name.toLowerCase())
      .firstOrNull;

  /// The owner removes the repository from Plumo's access: the API no
  /// longer answers for it, and its Git refuses (here: is not there).
  void removeAccess(WorldRepo r) {
    r.accessible = false;
    final String hidden = '${r.path}.hidden';
    _leaveNotFound(r.path, hidden);
    r.path = hidden;
  }

  /// The owner renames the repository on GitHub: a new name and clone
  /// URL, the same immutable ID.
  void rename(WorldRepo r, String newName) {
    final String moved = p.join(root, 'github', '${r.id}-$newName.git');
    _leaveNotFound(r.path, moved);
    r
      ..name = newName
      ..path = moved;
  }

  /// Moves the bare repository at [from] to [to], and leaves an empty
  /// folder at [from]: Git there answers "not found", as GitHub's 404
  /// does over HTTPS, not "cannot resolve", which means offline.
  static void _leaveNotFound(String from, String to) {
    Directory(from).renameSync(to);
    Directory(from).createSync();
  }

  Map<String, Object?> _json(WorldRepo r) => <String, Object?>{
    'id': r.id,
    'name': r.name,
    'full_name': '$login/${r.name}',
    'private': r.private,
    'owner': <String, Object?>{'id': userId, 'login': login},
    'clone_url': r.path,
    'default_branch': null,
  };

  Map<String, Object?> _pair() {
    _tokens++;
    return <String, Object?>{
      'access_token': 'ghu_world$_tokens',
      'expires_in': 28800,
      'refresh_token': 'ghr_world$_tokens',
      'refresh_token_expires_in': 15897600,
      'token_type': 'bearer',
    };
  }

  void _serve() {
    gh.on(
      'POST',
      '/login/device/code',
      (_) => FakeReply(
        200,
        json: <String, Object?>{
          'device_code': 'dc-world',
          'user_code': 'WRLD-0001',
          'verification_uri': gh.endpoints.verificationUri.toString(),
          'expires_in': 900,
          'interval': 1,
        },
      ),
    );
    gh.on('POST', '/login/oauth/access_token', (FakeRequest r) {
      if (r.form['grant_type'] == 'refresh_token' || approve) {
        return FakeReply(200, json: _pair());
      }
      return const FakeReply(
        200,
        json: <String, Object?>{'error': 'authorization_pending'},
      );
    });
    gh.on(
      'GET',
      '/api/user',
      (_) => const FakeReply(
        200,
        json: <String, Object?>{'id': userId, 'login': login},
      ),
    );
    gh.on(
      'GET',
      '/api/user/installations',
      (_) => FakeReply(
        200,
        json: <String, Object?>{
          'installations': <Object?>[
            if (installed)
              <String, Object?>{
                'id': installationId,
                'account': <String, Object?>{
                  'id': userId,
                  'login': login,
                  'type': 'User',
                },
                'repository_selection': 'selected',
              },
          ],
        },
      ),
    );
    gh.on(
      'GET',
      '/api/user/installations/$installationId/repositories',
      (_) => FakeReply(
        200,
        json: <String, Object?>{
          'repositories': <Object?>[
            for (final WorldRepo r in repos.values)
              if (r.accessible) _json(r),
          ],
        },
      ),
    );
    gh.on('POST', '/api/user/repos', (FakeRequest req) {
      final Map<String, Object?> body = req.json! as Map<String, Object?>;
      final String name = body['name']! as String;
      if (byName(name) != null) {
        return const FakeReply(
          422,
          json: <String, Object?>{
            'message': 'Repository creation failed.',
            'errors': <Object?>[
              <String, Object?>{
                'message': 'name already exists on this account',
              },
            ],
          },
        );
      }
      return FakeReply(201, json: _json(addRepository(name)));
    });
  }

  void _serveRepo(WorldRepo r) {
    final String base = '/api/repositories/${r.id}';
    gh.on(
      'GET',
      base,
      (_) => r.accessible
          ? FakeReply(200, json: _json(r))
          : const FakeReply(
              404,
              json: <String, Object?>{'message': 'Not Found'},
            ),
    );
    gh.on('GET', '$base/branches', (_) {
      if (!r.accessible) {
        return const FakeReply(404);
      }
      final List<String> heads = _heads(r);
      return heads.isEmpty
          ? const FakeReply(404, json: <String, Object?>{'message': 'empty'})
          : FakeReply(
              200,
              json: <Object?>[
                for (final String h in heads) <String, Object?>{'name': h},
              ],
            );
    });
    gh.on('GET', '$base/contents/.plumo/vault.json', (FakeRequest req) {
      final Uint8List? bytes = r.accessible
          ? _file(r, req.query['ref'] ?? '', '.plumo/vault.json')
          : null;
      return bytes == null
          ? const FakeReply(404)
          : FakeReply(200, text: String.fromCharCodes(bytes));
    });
  }

  static List<String> _heads(WorldRepo r) {
    final g2.Repository repo = g2.Repository.openBare(r.path);
    try {
      return <String>[
        for (final String ref in repo.references)
          if (ref.startsWith('refs/heads/'))
            ref.substring('refs/heads/'.length),
      ];
    } finally {
      repo.free();
    }
  }

  static Uint8List? _file(WorldRepo r, String branch, String path) {
    final g2.Repository repo = g2.Repository.openBare(r.path);
    try {
      final String ref = 'refs/heads/$branch';
      if (!repo.references.contains(ref)) {
        return null;
      }
      final g2.Commit head = g2.Commit.lookup(
        repo: repo,
        oid: g2.Reference.lookup(repo: repo, name: ref).target,
      );
      return g2.Blob.lookup(repo: repo, oid: head.tree[path].oid).contentBytes;
    } on Object {
      return null;
    } finally {
      repo.free();
    }
  }

  Future<void> close() => gh.close();
}
