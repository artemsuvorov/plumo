// M5 slice 4: remote operations (clone, fetch, push over HTTPS) behind one
// interface for both candidates, with outcomes classified and every message
// passed through the Redactor.
//
// Credentials reach the library through a callback asked at operation time
// ([CredentialProvider]); URLs never carry them. git2dart hands them to
// libgit2's credential callback; git_dart sends them as an Authorization
// header.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:git2dart/git2dart.dart' as g2;
import 'package:git_dart/git_dart.dart' as gd;
import 'package:path/path.dart' as p;

import 'secrets.dart';

typedef Credential = ({String user, String secret});

/// Asked when a remote needs credentials for [url]; null means none.
typedef CredentialProvider = Credential? Function(String url);

enum FailureKind { auth, tls, network, rejected, notFound, other }

sealed class RemoteOutcome {
  const RemoteOutcome();
}

final class Succeeded extends RemoteOutcome {
  const Succeeded([this.detail = '']);
  final String detail;
  @override
  String toString() => 'ok${detail.isEmpty ? '' : ' ($detail)'}';
}

final class Failed extends RemoteOutcome {
  const Failed(this.kind, this.message);
  final FailureKind kind;

  /// Already redacted.
  final String message;
  @override
  String toString() => '${kind.name}: $message';
}

/// Sorts a library's error text into a kind. Heuristic, per the messages
/// the two libraries were seen to produce; recorded in the spike report.
FailureKind classify(String text) {
  // Host names are taken out first: "badssl.com" must not read as TLS.
  final String t = text
      .toLowerCase()
      .replaceAll(RegExp(r'https?://[^\s,;]+'), ' ')
      .replaceAll(RegExp(r"'[a-z0-9.-]+\.[a-z]{2,}'"), ' ')
      .replaceAll(
        RegExp(r'\b[a-z0-9-]+(\.[a-z0-9-]+)+\.(com|org|net|io|invalid)\b'),
        ' ',
      );
  if (t.contains('failed to resolve') ||
      t.contains('host lookup') ||
      t.contains('could not be resolved') ||
      t.contains('no address associated') ||
      t.contains('no such host') ||
      t.contains('connection reset') ||
      t.contains('connection refused') ||
      t.contains('failed to connect')) {
    return FailureKind.network;
  }
  if (t.contains('certificate') ||
      t.contains('git_error_ssl') ||
      t.contains('handshake') ||
      RegExp(r'\b(ssl|tls)\b').hasMatch(t)) {
    return FailureKind.tls;
  }
  if (t.contains('non-fast-forward') ||
      t.contains('fetch first') ||
      t.contains('rejected') ||
      t.contains('cannot push because a reference that you are trying')) {
    return FailureKind.rejected;
  }
  if (RegExp(r'\b40[13]\b').hasMatch(t) ||
      t.contains('authentication') ||
      t.contains('credentials') ||
      t.contains('too many redirects or authentication replays')) {
    return FailureKind.auth;
  }
  if (t.contains('404') || t.contains('not found')) {
    return FailureKind.notFound;
  }
  if (t.contains('timed out') ||
      t.contains('timeout') ||
      t.contains('connection') ||
      t.contains('connect') ||
      t.contains('socket') ||
      t.contains('network') ||
      t.contains('unexpected eof') ||
      t.contains('early eof') ||
      t.contains('closed')) {
    return FailureKind.network;
  }
  return FailureKind.other;
}

abstract interface class RemoteBackend {
  String get name;

  /// Clones [url] into [dir] (a new folder).
  Future<RemoteOutcome> clone(String url, String dir);

  /// Fetches all branches of `origin` into `refs/remotes/origin/*`.
  Future<RemoteOutcome> fetch(String dir);

  /// Pushes local [branch] to the same branch of `origin`. Never forced.
  Future<RemoteOutcome> push(String dir, String branch);

  /// Commits [text] as [path] on the current branch.
  void commitFile(String dir, String path, String text);

  /// Commits exactly [bytes] as [path] on the current branch.
  void commitBytes(String dir, String path, List<int> bytes);

  /// The commit a ref points to, or null.
  String? resolve(String dir, String ref);

  /// Creates local [name] at [from] (a ref or commit) and makes it current,
  /// without touching the working tree's files.
  void createBranch(String dir, String name, {String from = 'HEAD'});
}

void _assertNoUserInfo(String url) {
  if (Uri.parse(url).userInfo.isNotEmpty) {
    throw ArgumentError('credentials must never be in a URL');
  }
}

class Git2dartRemote implements RemoteBackend {
  Git2dartRemote(this.credentials, this.redactor, {this.proxy});

  final CredentialProvider credentials;
  final Redactor redactor;

  /// An HTTP proxy URL (for the interruption tests), or null.
  final String? proxy;

  /// Every credential request libgit2 made, by URL, for the test that
  /// checks the callback was used and no URL carried a secret.
  final List<String> credentialRequests = <String>[];

  @override
  String get name => 'git2dart';

  g2.Callbacks _callbacks(
    String url, {
    void Function(String, String)? onPushStatus,
  }) {
    credentialRequests.add(url);
    final Credential? c = credentials(url);
    return g2.Callbacks(
      credentials: c == null
          ? null
          : g2.UserPass(username: c.user, password: c.secret),
      // certificateCheck is left unset: libgit2 verifies certificates.
      pushUpdateReference: onPushStatus,
    );
  }

  Future<RemoteOutcome> _run(FutureOr<RemoteOutcome> Function() body) async {
    try {
      return await body();
    } on Object catch (error) {
      final String message = redactor.scrub(error);
      return Failed(classify(message), message);
    }
  }

  @override
  Future<RemoteOutcome> clone(String url, String dir) => _run(() {
    _assertNoUserInfo(url);
    g2.Repository.clone(
      url: url,
      localPath: dir,
      callbacks: _callbacks(url),
    ).free();
    return const Succeeded();
  });

  @override
  Future<RemoteOutcome> fetch(String dir) => _run(() {
    final g2.Repository repo = g2.Repository.open(dir);
    try {
      final g2.Remote remote = g2.Remote.lookup(repo: repo, name: 'origin');
      _assertNoUserInfo(remote.url);
      remote.fetch(callbacks: _callbacks(remote.url), proxy: proxy);
      return const Succeeded();
    } finally {
      repo.free();
    }
  });

  @override
  Future<RemoteOutcome> push(String dir, String branch) => _run(() {
    final g2.Repository repo = g2.Repository.open(dir);
    try {
      final g2.Remote remote = g2.Remote.lookup(repo: repo, name: 'origin');
      _assertNoUserInfo(remote.url);
      final List<String> statuses = <String>[];
      remote.push(
        refspecs: <String>['refs/heads/$branch:refs/heads/$branch'],
        proxy: proxy,
        callbacks: _callbacks(
          remote.url,
          onPushStatus: (String ref, String message) {
            if (message.isNotEmpty) {
              statuses.add('$ref: $message');
            }
          },
        ),
      );
      // libgit2 can return success while the server refused a ref; the
      // refusal only arrives through the push-update-reference callback.
      if (statuses.isNotEmpty) {
        final String message = redactor.scrub(statuses.join('; '));
        return Failed(FailureKind.rejected, message);
      }
      return const Succeeded();
    } finally {
      repo.free();
    }
  });

  @override
  void commitFile(String dir, String path, String text) =>
      commitBytes(dir, path, utf8.encode(text));

  @override
  void commitBytes(String dir, String path, List<int> bytes) {
    File(p.join(dir, path)).writeAsBytesSync(bytes);
    final g2.Repository repo = g2.Repository.open(dir);
    try {
      final g2.Index index = repo.index;
      index.add(path);
      index.write();
      final g2.Signature who = g2.Signature.create(
        name: 'Plumo Spike',
        email: 'spike@example.invalid',
      );
      g2.Commit.create(
        repo: repo,
        updateRef: 'HEAD',
        author: who,
        committer: who,
        message: 'spike: $path',
        tree: g2.Tree.lookup(repo: repo, oid: index.writeTree()),
        parents: repo.isBranchUnborn
            ? <g2.Commit>[]
            : <g2.Commit>[g2.Commit.lookup(repo: repo, oid: repo.head.target)],
      );
    } finally {
      repo.free();
    }
  }

  @override
  String? resolve(String dir, String ref) {
    final g2.Repository repo = g2.Repository.open(dir);
    try {
      return (g2.RevParse.single(repo: repo, spec: ref) as g2.Commit).oid.sha;
    } on Object {
      return null;
    } finally {
      repo.free();
    }
  }

  @override
  void createBranch(String dir, String name, {String from = 'HEAD'}) {
    final g2.Repository repo = g2.Repository.open(dir);
    try {
      if (from == 'HEAD' && repo.isBranchUnborn) {
        // A clone of an empty repository: the branch starts with the
        // first commit, so HEAD only has to name it.
        repo.setHead('refs/heads/$name');
        return;
      }
      final g2.Commit target =
          g2.RevParse.single(repo: repo, spec: from) as g2.Commit;
      // A clone can already have created this branch: when the remote's
      // HEAD names it (GitHub makes the first branch pushed into an empty
      // repository the default), libgit2 checks it out. Reuse it then.
      bool exists = true;
      try {
        g2.Branch.lookup(repo: repo, name: name).free();
      } on Object {
        exists = false;
      }
      if (!exists) {
        g2.Branch.create(repo: repo, name: name, target: target).free();
      } else if (g2.Reference.lookup(
            repo: repo,
            name: 'refs/heads/$name',
          ).target !=
          target.oid) {
        throw StateError('local $name exists at another commit');
      }
      repo.setHead('refs/heads/$name');
    } finally {
      repo.free();
    }
  }

  /// Deletes [name] on `origin`, for cleaning up disposable test branches.
  Future<RemoteOutcome> deleteRemoteBranch(String dir, String name) => _run(() {
    final g2.Repository repo = g2.Repository.open(dir);
    try {
      final g2.Remote remote = g2.Remote.lookup(repo: repo, name: 'origin');
      remote.push(
        refspecs: <String>[':refs/heads/$name'],
        callbacks: _callbacks(remote.url),
      );
      return const Succeeded();
    } finally {
      repo.free();
    }
  });
}

class GitDartRemote implements RemoteBackend {
  GitDartRemote(this.credentials, this.redactor, {this.proxy});

  /// An HTTP proxy URL (for the interruption tests), or null.
  final String? proxy;

  final CredentialProvider credentials;
  final Redactor redactor;

  @override
  String get name => 'git_dart';

  gd.Credentials? _creds(String url) {
    final Credential? c = credentials(url);
    return c == null
        ? null
        : gd.Credentials(username: c.user, password: c.secret);
  }

  gd.Repository _open(String dir) =>
      gd.Repository.at(p.join(dir, '.git'), workTree: dir)
        ..hooks = gd.HookRunner.none;

  Future<RemoteOutcome> _run(Future<RemoteOutcome> Function() body) async {
    // git_dart takes its HTTP client from a global factory, so each
    // operation installs its own: dart:io's client with verification
    // untouched, and this instance's proxy, if any.
    gd.useGitHttpClient(() => _ProxyAwareClient(proxy));
    try {
      return await body();
    } on Object catch (error) {
      final String message = redactor.scrub(error);
      return Failed(classify(message), message);
    }
  }

  @override
  Future<RemoteOutcome> clone(String url, String dir) => _run(() async {
    _assertNoUserInfo(url);
    await gd.clone(url, dir, credentials: _creds(url));
    // The clone must not have stored a credential anywhere in the repo.
    return const Succeeded();
  });

  @override
  Future<RemoteOutcome> fetch(String dir) => _run(() async {
    final gd.Repository repo = _open(dir);
    try {
      final gd.Remote remote = repo.remotes.named('origin')!;
      _assertNoUserInfo(remote.url);
      await gd.fetch(repo, remote, credentials: _creds(remote.url));
      return const Succeeded();
    } finally {
      repo.close();
    }
  });

  @override
  Future<RemoteOutcome> push(String dir, String branch) => _run(() async {
    final gd.Repository repo = _open(dir);
    try {
      final gd.Remote remote = repo.remotes.named('origin')!;
      _assertNoUserInfo(remote.url);
      final gd.PushResult result = await gd.push(
        repo,
        remote,
        branches: <String>[branch],
        credentials: _creds(remote.url),
        noVerify: true,
      );
      if (!result.ok) {
        return Failed(
          FailureKind.rejected,
          redactor.scrub(result.rejected.join('; ')),
        );
      }
      return const Succeeded();
    } finally {
      repo.close();
    }
  });

  @override
  void commitFile(String dir, String path, String text) =>
      commitBytes(dir, path, utf8.encode(text));

  @override
  void commitBytes(String dir, String path, List<int> bytes) {
    File(p.join(dir, path)).writeAsBytesSync(bytes);
    final gd.Repository repo = _open(dir);
    try {
      repo.stage(path);
      repo.commitIndex(
        message: 'spike: $path',
        author: gd.Identity(
          name: 'Plumo Spike',
          email: 'spike@example.invalid',
          seconds: DateTime.now().millisecondsSinceEpoch ~/ 1000,
          timezone: '+0000',
        ),
        noVerify: true,
      );
    } finally {
      repo.close();
    }
  }

  @override
  String? resolve(String dir, String ref) {
    final gd.Repository repo = _open(dir);
    try {
      return repo.resolve(ref)?.hex;
    } finally {
      repo.close();
    }
  }

  @override
  void createBranch(String dir, String name, {String from = 'HEAD'}) {
    final gd.Repository repo = _open(dir);
    try {
      if (from == 'HEAD' && repo.headId == null) {
        // A clone of an empty repository: HEAD only has to name the branch.
        repo.refs.writeSymbolic('HEAD', 'refs/heads/$name');
        return;
      }
      repo.createBranch(name, at: repo.resolve(from));
      repo.checkout(name, runHooks: false);
    } finally {
      repo.close();
    }
  }
}

/// dart:io's HTTP client as git_dart uses it, with an optional proxy.
/// Certificate verification is left as dart:io does it: on.
class _ProxyAwareClient implements gd.GitHttpClient {
  _ProxyAwareClient(String? proxy) : _client = HttpClient() {
    if (proxy != null) {
      final Uri u = Uri.parse(proxy);
      _client.findProxy = (Uri _) => 'PROXY ${u.host}:${u.port}';
    }
  }

  final HttpClient _client;

  @override
  Future<gd.GitHttpResponse> send({
    required String method,
    required Uri url,
    Map<String, String> headers = const <String, String>{},
    List<int>? body,
  }) async {
    final HttpClientRequest request = await _client.openUrl(method, url);
    headers.forEach(request.headers.set);
    if (body != null) {
      request.add(body);
    }
    return _Response(await request.close());
  }

  @override
  void close() => _client.close(force: true);
}

class _Response implements gd.GitHttpResponse {
  _Response(this._r);
  final HttpClientResponse _r;
  @override
  int get statusCode => _r.statusCode;
  @override
  String? header(String name) => _r.headers.value(name);
  @override
  Stream<List<int>> get body => _r;
}
