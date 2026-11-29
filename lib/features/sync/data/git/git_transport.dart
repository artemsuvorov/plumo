/// Fetch and push for one vault's repository, and how their failures are
/// told apart (ADR-014, sections 4, 6, and 7). Synchronous: it runs on the
/// repository's worker isolate.
///
/// TLS: no certificate callback is ever installed, so the platform's
/// verdict on a certificate stands (ADR-014, section 7).
library;

import 'package:git2dart/git2dart.dart' as g2;
import 'package:git2dart_binaries/git2dart_binaries.dart' as bin;

import '../../../../core/redaction.dart';
import '../../domain/history.dart';
import '../../domain/remote_transport.dart';
import 'git_vault_repository.dart';
import 'libgit2_direct.dart';

/// Thrown from a progress callback to stop a fetch. git2dart turns it into
/// libgit2's error return, and libgit2 stops at that callback.
final class _Cancel implements Exception {
  const _Cancel();
}

/// Fetches [target], and only it, from `origin`. [cancelled] is read at
/// each progress report; [onProgress] receives received and total objects.
FetchOutcome fetchTarget(
  GitVaultRepository repo,
  String target, {
  Credential? credential,
  required bool Function() cancelled,
  void Function(int received, int total)? onProgress,
}) {
  if (cancelled()) {
    return const FetchCancelled();
  }
  try {
    final g2.Remote remote = g2.Remote.lookup(
      repo: repo.handle,
      name: 'origin',
    );
    remote.fetch(
      refspecs: <String>[
        '+${GitRefs.target(target)}:${GitRefs.fetched(target)}',
      ],
      callbacks: g2.Callbacks(
        credentials: _credentials(credential),
        transferProgress: (g2.TransferProgress progress) {
          if (cancelled()) {
            throw const _Cancel();
          }
          onProgress?.call(progress.receivedObjects, progress.totalObjects);
        },
      ),
    );
    return Fetched(repo.revisionOf(GitRefs.fetched(target)));
  } on Object catch (error) {
    if (cancelled()) {
      return const FetchCancelled();
    }
    final TransportFailure failure = classifyFailure(error, credential);
    if (failure.kind == TransportFailureKind.notFound &&
        _missingRemoteRef(error)) {
      // The remote has no such target yet: nothing to integrate.
      return const Fetched(null);
    }
    return FetchFailed(failure);
  }
}

/// Pushes [target] to `origin`, never forced. The caller has already
/// decided that it may start: once this is called, it cannot be cancelled.
PushOutcome pushTarget(
  GitVaultRepository repo,
  String target, {
  Credential? credential,
}) {
  final String ref = GitRefs.target(target);
  final Map<String, String> statuses = <String, String>{};
  try {
    final g2.Remote remote = g2.Remote.lookup(
      repo: repo.handle,
      name: 'origin',
    );
    remote.push(
      refspecs: <String>['$ref:$ref'],
      callbacks: g2.Callbacks(
        credentials: _credentials(credential),
        pushUpdateReference: (String name, String message) {
          statuses[name] = message;
        },
      ),
    );
  } on Object catch (error) {
    final TransportFailure failure = classifyFailure(error, credential);
    if (_refusedBeforeSending(error)) {
      return PushRefused(failure.message);
    }
    // Started and failed: whether the remote took the update is unknown.
    return PushUncertain(failure);
  }
  final String? status = statuses[ref];
  if (status == null) {
    // Success without the remote's confirmation is not success (ADR-014,
    // section 6).
    return const PushUncertain(
      TransportFailure(
        TransportFailureKind.other,
        'the remote did not confirm the update',
      ),
    );
  }
  return status.isEmpty ? const PushSucceeded() : PushRefused(status);
}

g2.Credentials? _credentials(Credential? c) =>
    c == null ? null : g2.UserPass(username: c.user, password: c.secret);

String _textOf(Object error) => switch (error) {
  bin.LibGit2Error(:final String message) => message,
  Libgit2CallFailed(:final String message) => message,
  _ => error.toString(),
};

String? _classOf(Object error) => switch (error) {
  bin.LibGit2Error(:final bin.git_error_t errorClass) => errorClass.name,
  Libgit2CallFailed(:final String errorClass) => errorClass,
  _ => null,
};

bool _missingRemoteRef(Object error) {
  final String t = _textOf(error).toLowerCase();
  return t.contains("couldn't find remote ref") ||
      t.contains('could not find remote ref') ||
      t.contains('no matching refspec') ||
      t.contains('remote ref') && t.contains('not found');
}

/// A refusal libgit2 reports itself, before it sends anything: the remote
/// is ahead (non-fast-forward). Nothing changed on the remote.
bool _refusedBeforeSending(Object error) {
  final String t = _textOf(error).toLowerCase();
  return t.contains('non-fastforwardable') ||
      t.contains('non-fast-forward') ||
      t.contains('cannot push because a reference that you are trying');
}

/// Tells failures apart, first by libgit2's error class, then by the text
/// with URLs and host names taken out, so that a name like "badssl.com"
/// does not read as TLS (ADR-014, section 6). A dropped connection is a
/// connection failure, not a certificate failure. [credential]'s secret is
/// taken out of the message.
TransportFailure classifyFailure(Object error, Credential? credential) {
  String message = _textOf(error);
  if (credential != null && credential.secret.isNotEmpty) {
    message = message.replaceAll(credential.secret, '<secret>');
  }
  message = redactSecrets(message);
  final String text = _scrubbed(message);
  final String? klass = _classOf(error);
  return TransportFailure(_kindOf(klass, text), message);
}

String _scrubbed(String message) => message
    .toLowerCase()
    .replaceAll(RegExp(r'[a-z]+://[^\s,;]+'), ' ')
    .replaceAll(RegExp(r"'[a-z0-9.-]+\.[a-z]{2,}'"), ' ')
    .replaceAll(RegExp(r'\b[a-z0-9-]+(\.[a-z0-9-]+)+\b'), ' ');

TransportFailureKind _kindOf(String? klass, String t) {
  final bool resolve =
      t.contains('failed to resolve') ||
      t.contains('could not be resolved') ||
      t.contains('host lookup') ||
      t.contains('no address associated') ||
      t.contains('no such host') ||
      t.contains('name or service not known') ||
      t.contains('temporary failure in name resolution');
  if (resolve) {
    return TransportFailureKind.offline;
  }
  final bool dropped =
      t.contains('connection reset') ||
      t.contains('connection refused') ||
      t.contains('connection was reset') ||
      t.contains('failed to connect') ||
      t.contains('timed out') ||
      t.contains('timeout') ||
      t.contains('unexpected eof') ||
      t.contains('early eof') ||
      t.contains('connection closed') ||
      t.contains('connection aborted') ||
      t.contains('connection was terminated') ||
      // WinHTTP, when the server closes the connection mid-response.
      t.contains('invalid or unrecognized response') ||
      // OpenSSL on Android, when a TLS read times out (EAGAIN).
      t.contains('try again');
  if (dropped) {
    return TransportFailureKind.connection;
  }
  if (klass == 'GIT_ERROR_SSL' ||
      t.contains('certificate') ||
      RegExp(r'\b(ssl|tls)\b').hasMatch(t)) {
    return TransportFailureKind.tls;
  }
  if (RegExp(r'\b40[13]\b').hasMatch(t) ||
      t.contains('authentication') ||
      t.contains('credentials') ||
      t.contains('unauthorized') ||
      t.contains('too many redirects or authentication replays')) {
    return TransportFailureKind.authentication;
  }
  if (RegExp(r'\b404\b').hasMatch(t) ||
      t.contains('not found') ||
      t.contains('does not exist') ||
      t.contains('could not find') ||
      t.contains("couldn't find") ||
      t.contains('not appear to be a git repository')) {
    return TransportFailureKind.notFound;
  }
  if (klass == 'GIT_ERROR_NET' || klass == 'GIT_ERROR_HTTP') {
    return TransportFailureKind.connection;
  }
  // WinHTTP's failures arrive as OS errors too; only file errors are disk.
  if (klass == 'GIT_ERROR_FILESYSTEM' ||
      t.contains('could not write') ||
      t.contains('failed to write') ||
      t.contains('no space left') ||
      t.contains('not enough space') ||
      t.contains('disk')) {
    return TransportFailureKind.disk;
  }
  if (klass == 'GIT_ERROR_OS') {
    return TransportFailureKind.connection;
  }
  return TransportFailureKind.other;
}

/// The revision a fetch brought, for tests and the worker.
Revision? fetchedRevision(GitVaultRepository repo, String target) =>
    repo.revisionOf(GitRefs.fetched(target));
