/// The worker isolate that owns one vault's repository (ADR-014, section
/// 4). git2dart's calls are synchronous FFI calls, and native handles
/// cannot cross isolates, so every Git call for a repository runs here,
/// never on the UI isolate. The client below implements Plumo's ports on
/// the caller's side.
///
/// - Commands are serialized by the client and run one at a time.
/// - Closing finishes the running command and fails the queued ones.
/// - If the worker dies, its command fails and the next one starts a new
///   worker, which opens the repository again.
/// - A fetch is cancelled through a flag in native memory, which the
///   worker reads at libgit2's progress callbacks while it is blocked in
///   native code. A push asks the client for permission right before it
///   starts; once granted, it cannot be cancelled (owner, 2026-11-28).
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:git2dart/git2dart.dart' as g2;

import '../../../../core/serial_task_queue.dart';
import '../../domain/history.dart';
import '../../domain/sync_backend.dart';
import '../../domain/remote_transport.dart';
import '../../domain/sync_repository.dart';
import 'git_transport.dart';
import 'git_vault_repository.dart';
import 'libgit2_direct.dart';

/// A command the worker could not run.
final class GitWorkerFailure implements Exception {
  const GitWorkerFailure(this.message);

  final String message;

  @override
  String toString() => 'GitWorkerFailure: $message';
}

/// The worker was closed, or died, before the command ran or finished.
final class GitWorkerUnavailable implements Exception {
  const GitWorkerUnavailable(this.reason);

  final String reason;

  @override
  String toString() => 'GitWorkerUnavailable: $reason';
}

/// Where one vault's repository is. Raw paths stay in the adapter and the
/// composition root (CLAUDE.md, "Important architecture cautions").
final class GitRepositoryLocation {
  const GitRepositoryLocation({
    required this.gitDir,
    required this.vaultRoot,
    required this.target,
  });

  final String gitDir;
  final String vaultRoot;
  final String target;
}

/// The client side: Plumo's ports over one worker.
final class GitWorker implements SyncBackend {
  GitWorker._(this.location, this._create, this._caBundle);

  final GitRepositoryLocation location;
  final bool _create;
  final String? _caBundle;

  final SerialTaskQueue _queue = SerialTaskQueue();
  final Pointer<Int32> _cancelFlag = calloc<Int32>();
  _Connection? _connection;
  bool _closed = false;
  bool _created = false;

  /// Opens the repository at [location] on a new worker. With [create],
  /// creates the bare Git directory first (ADR-015, section 1).
  /// [caBundle] is the CA certificate file libgit2 verifies TLS with on
  /// Android (ADR-014, section 7); null elsewhere.
  static Future<GitWorker> open(
    GitRepositoryLocation location, {
    bool create = false,
    String? caBundle,
  }) async {
    final GitWorker worker = GitWorker._(location, create, caBundle);
    await worker._queue.run(worker._ensureConnection);
    return worker;
  }

  Future<_Connection> _ensureConnection() async {
    final _Connection? current = _connection;
    if (current != null && !current.dead) {
      return current;
    }
    final _Connection c = await _Connection.spawn(
      _Start(
        location: location,
        create: _create && !_created,
        caBundle: _caBundle,
        cancelFlag: _cancelFlag.address,
      ),
    );
    _created = true;
    return _connection = c;
  }

  Future<T> _run<T>(_Command command) {
    if (_closed) {
      return Future<T>.error(const GitWorkerUnavailable('closed'));
    }
    return _queue.run(() async {
      if (_closed) {
        throw const GitWorkerUnavailable('closed');
      }
      final _Connection c = await _ensureConnection();
      return await c.call(command) as T;
    });
  }

  /// Whether the worker process is running now; for tests.
  bool get running => !(_connection?.dead ?? true);

  // -- HistoryReader and SyncRepository --------------------------------------

  @override
  Future<Revision?> revisionOf(String target) =>
      _run<Revision?>(_RevisionOf(target));

  @override
  Future<Revision?> mergeBase(Revision a, Revision b) =>
      _run<Revision?>(_MergeBase(a, b));

  @override
  Future<List<TreeChange>> diff(Revision from, Revision to) =>
      _run<List<TreeChange>>(_Diff(from, to));

  @override
  Future<Uint8List> content(String id) => _run<Uint8List>(_Content(id));

  @override
  Future<List<TreeFile>> filesOf(Revision revision) =>
      _run<List<TreeFile>>(_FilesOf(revision));

  @override
  Future<List<WorkingChange>> changes() =>
      _run<List<WorkingChange>>(const _Changes());

  /// Stages [paths] from disk in batches of [batchSize], one command each,
  /// so that progress is reported and [cancelled] takes effect between
  /// batches (ADR-014, section 4). Returns false when cancelled; batches
  /// already staged stay staged, and the caller resets them.
  @override
  Future<bool> stageInBatches(
    List<String> paths, {
    int batchSize = 500,
    void Function(int staged, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    for (int i = 0; i < paths.length; i += batchSize) {
      if (cancelled?.call() ?? false) {
        return false;
      }
      final List<String> batch = paths.sublist(
        i,
        i + batchSize > paths.length ? paths.length : i + batchSize,
      );
      await _run<void>(_Stage(batch));
      onProgress?.call(i + batch.length, paths.length);
    }
    return true;
  }

  @override
  Future<Revision> prepareResult({
    required Set<String> paths,
    required List<Revision> parents,
    required String anchor,
    required String message,
  }) =>
      _run<Revision>(_PrepareResult(paths.toList(), parents, anchor, message));

  @override
  Future<bool> advance(
    String target, {
    required Revision? expected,
    required Revision next,
  }) => _run<bool>(_Advance(target, expected, next));

  @override
  Future<void> discardPrepared(Set<String> paths, Revision revision) =>
      _run<void>(_ResetPaths(paths.toList(), revision));

  @override
  Future<void> dropAnchor(String anchor) =>
      _run<void>(_DeleteRef(GitRefs.anchor(anchor)));

  /// Points the repository's remote at [url]. Only test fixtures and
  /// integration harnesses call this in M6 (M6, decision 1).
  @override
  Future<void> setRemote(String url) => _run<void>(_SetRemote(url));

  // -- RemoteTransport -------------------------------------------------------

  @override
  Future<FetchOutcome> fetch(
    String target, {
    CredentialProvider credentials = const NoCredentials(),
    void Function(int received, int total)? onProgress,
    TransferCancellation? cancellation,
  }) {
    return _queue.run(() async {
      if (_closed) {
        throw const GitWorkerUnavailable('closed');
      }
      if (cancellation?.requested ?? false) {
        return const FetchCancelled();
      }
      final _Connection c = await _ensureConnection();
      _cancelFlag.value = 0;
      cancellation?.onCancel(() {
        if (!_closed) {
          _cancelFlag.value = 1;
        }
      });
      final Credential? credential = await _credentialOf(c, credentials);
      return await c.call(_Fetch(target, credential), onProgress: onProgress)
          as FetchOutcome;
    });
  }

  @override
  Future<PushOutcome> push(
    String target, {
    CredentialProvider credentials = const NoCredentials(),
    TransferCancellation? cancellation,
  }) {
    return _queue.run(() async {
      if (_closed) {
        throw const GitWorkerUnavailable('closed');
      }
      if (cancellation?.requested ?? false) {
        return const PushNotStarted();
      }
      final _Connection c = await _ensureConnection();
      final Credential? credential = await _credentialOf(c, credentials);
      return await c.call(
        _Push(target, credential),
        mayStart: () => cancellation?.startPush() ?? true,
      ) as PushOutcome;
    });
  }

  /// The credential for the remote, resolved here before the transfer, so
  /// that the native callback only hands over what is already held.
  Future<Credential?> _credentialOf(
    _Connection c,
    CredentialProvider credentials,
  ) async {
    if (credentials is NoCredentials) {
      return null;
    }
    final String? url = await c.call(const _RemoteUrl()) as String?;
    return url == null ? null : credentials.credentialsFor(url);
  }

  /// Finishes the running command, fails the queued ones, and stops the
  /// worker. Safe to call more than once.
  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    // Queued commands see _closed and fail; this runs after the running one.
    await _queue.run(() async {
      await _connection?.close();
      _connection = null;
    });
    calloc.free(_cancelFlag);
  }

  /// Ends the worker abruptly, as a crash would; for tests.
  void killForTest() => _connection?.kill();
}

// ---------------------------------------------------------------------------
// The connection to one worker isolate
// ---------------------------------------------------------------------------

final class _Connection {
  _Connection._(this._isolate, this._toWorker, this._fromWorker);

  final Isolate _isolate;
  final SendPort _toWorker;
  final ReceivePort _fromWorker;
  final Map<int, _Pending> _pending = <int, _Pending>{};
  int _next = 0;
  bool dead = false;

  static Future<_Connection> spawn(_Start start) async {
    final ReceivePort port = ReceivePort();
    final Completer<SendPort> ready = Completer<SendPort>();
    final Isolate isolate = await Isolate.spawn(
      _workerMain,
      (port.sendPort, start),
      onExit: port.sendPort,
      onError: port.sendPort,
      debugName: 'git:${start.location.target}',
    );
    late final _Connection c;
    port.listen((Object? message) {
      if (!ready.isCompleted) {
        switch (message) {
          case final SendPort p:
            ready.complete(p);
          case _OpenFailed(:final String reason):
            ready.completeError(GitWorkerFailure(reason));
          default:
            ready.completeError(
              GitWorkerUnavailable('the worker ended while opening: $message'),
            );
        }
        return;
      }
      c._receive(message);
    });
    try {
      c = _Connection._(isolate, await ready.future, port);
    } on Object {
      port.close();
      isolate.kill(priority: Isolate.immediate);
      rethrow;
    }
    return c;
  }

  Future<Object?> call(
    _Command command, {
    void Function(int, int)? onProgress,
    bool Function()? mayStart,
  }) {
    if (dead) {
      return Future<Object?>.error(const GitWorkerUnavailable('died'));
    }
    final int id = _next++;
    final _Pending pending = _Pending(onProgress, mayStart);
    _pending[id] = pending;
    _toWorker.send((id, command));
    return pending.result.future;
  }

  void _receive(Object? message) {
    switch (message) {
      case (final int id, _Done(:final Object? value)):
        _pending.remove(id)?.result.complete(value);
      case (final int id, _Failed(:final String error)):
        _pending.remove(id)?.result.completeError(GitWorkerFailure(error));
      case (final int id, _Progress(:final int received, :final int total)):
        _pending[id]?.onProgress?.call(received, total);
      case (final int id, _MayStart()):
        _toWorker.send((id, _Answer(_pending[id]?.mayStart?.call() ?? true)));
      default:
        // onExit (null) or onError (a list): the worker is gone.
        _die('the worker ended: $message');
    }
  }

  void _die(String reason) {
    if (dead) {
      return;
    }
    dead = true;
    _fromWorker.close();
    for (final _Pending p in _pending.values) {
      p.result.completeError(GitWorkerUnavailable(reason));
    }
    _pending.clear();
  }

  Future<void> close() async {
    if (dead) {
      return;
    }
    await call(const _Close());
    _die('closed');
  }

  void kill() {
    _isolate.kill(priority: Isolate.immediate);
    _die('killed');
  }
}

final class _Pending {
  _Pending(this.onProgress, this.mayStart);

  final Completer<Object?> result = Completer<Object?>();
  final void Function(int, int)? onProgress;
  final bool Function()? mayStart;
}

// ---------------------------------------------------------------------------
// Messages
// ---------------------------------------------------------------------------

final class _Start {
  const _Start({
    required this.location,
    required this.create,
    required this.caBundle,
    required this.cancelFlag,
  });

  final GitRepositoryLocation location;
  final bool create;
  final String? caBundle;
  final int cancelFlag;
}

final class _OpenFailed {
  const _OpenFailed(this.reason);
  final String reason;
}

sealed class _Command {
  const _Command();
}

final class _RevisionOf extends _Command {
  const _RevisionOf(this.target);
  final String target;
}

final class _MergeBase extends _Command {
  const _MergeBase(this.a, this.b);
  final Revision a;
  final Revision b;
}

final class _Diff extends _Command {
  const _Diff(this.from, this.to);
  final Revision from;
  final Revision to;
}

final class _Content extends _Command {
  const _Content(this.id);
  final String id;
}

final class _FilesOf extends _Command {
  const _FilesOf(this.revision);
  final Revision revision;
}

final class _Changes extends _Command {
  const _Changes();
}

final class _Stage extends _Command {
  const _Stage(this.paths);
  final List<String> paths;
}

final class _PrepareResult extends _Command {
  const _PrepareResult(this.paths, this.parents, this.anchor, this.message);
  final List<String> paths;
  final List<Revision> parents;
  final String anchor;
  final String message;
}

final class _Advance extends _Command {
  const _Advance(this.target, this.expected, this.next);
  final String target;
  final Revision? expected;
  final Revision next;
}

final class _ResetPaths extends _Command {
  const _ResetPaths(this.paths, this.revision);
  final List<String> paths;
  final Revision? revision;
}

final class _DeleteRef extends _Command {
  const _DeleteRef(this.ref);
  final String ref;
}

final class _SetRemote extends _Command {
  const _SetRemote(this.url);
  final String url;
}

final class _RemoteUrl extends _Command {
  const _RemoteUrl();
}

final class _Fetch extends _Command {
  const _Fetch(this.target, this.credential);
  final String target;
  final Credential? credential;
}

final class _Push extends _Command {
  const _Push(this.target, this.credential);
  final String target;
  final Credential? credential;
}

final class _Close extends _Command {
  const _Close();
}

final class _Done {
  const _Done(this.value);
  final Object? value;
}

final class _Failed {
  const _Failed(this.error);
  final String error;
}

final class _Progress {
  const _Progress(this.received, this.total);
  final int received;
  final int total;
}

final class _MayStart {
  const _MayStart();
}

final class _Answer {
  const _Answer(this.start);
  final bool start;
}

// ---------------------------------------------------------------------------
// The worker isolate
// ---------------------------------------------------------------------------

Future<void> _workerMain((SendPort, _Start) args) async {
  final (SendPort out, _Start start) = args;
  final GitVaultRepository repo;
  try {
    ensureTransportTimeouts();
    if (start.caBundle != null) {
      g2.Libgit2.setSSLCertLocations(file: start.caBundle);
    }
    final GitRepositoryLocation l = start.location;
    repo = start.create
        ? GitVaultRepository.create(
            gitDir: l.gitDir,
            vaultRoot: l.vaultRoot,
            target: l.target,
          )
        : GitVaultRepository.open(
            gitDir: l.gitDir,
            vaultRoot: l.vaultRoot,
            target: l.target,
          );
  } on Object catch (error) {
    out.send(_OpenFailed('$error'));
    return;
  }

  final Pointer<Int32> cancelFlag = Pointer<Int32>.fromAddress(
    start.cancelFlag,
  );
  final ReceivePort inbox = ReceivePort();
  final Map<int, Completer<bool>> answers = <int, Completer<bool>>{};
  final StreamController<(int, _Command)> commands =
      StreamController<(int, _Command)>();
  inbox.listen((Object? message) {
    switch (message) {
      case (final int id, _Answer(:final bool start)):
        answers.remove(id)?.complete(start);
      case (final int id, final _Command c):
        commands.add((id, c));
    }
  });
  out.send(inbox.sendPort);

  // One command at a time, in order.
  await for (final (int id, _Command command) in commands.stream) {
    if (command is _Close) {
      repo.close();
      out.send((id, const _Done(null)));
      inbox.close();
      await commands.close();
      return;
    }
    try {
      final Object? value = switch (command) {
        _Push(:final String target, :final Credential? credential) =>
          await () async {
            final Completer<bool> answer = Completer<bool>();
            answers[id] = answer;
            out.send((id, const _MayStart()));
            if (!await answer.future) {
              return const PushNotStarted();
            }
            return pushTarget(repo, target, credential: credential);
          }(),
        _Fetch(:final String target, :final Credential? credential) =>
          fetchTarget(
            repo,
            target,
            credential: credential,
            cancelled: () => cancelFlag.value != 0,
            onProgress: (int received, int total) =>
                out.send((id, _Progress(received, total))),
          ),
        _ => _runLocal(repo, command),
      };
      out.send((id, _Done(value)));
    } on Object catch (error) {
      out.send((id, _Failed('$error')));
    }
  }
}

Object? _runLocal(GitVaultRepository repo, _Command command) {
  switch (command) {
    case _RevisionOf(:final String target):
      return repo.revisionOf(target);
    case _MergeBase(:final Revision a, :final Revision b):
      return repo.mergeBase(a, b);
    case _Diff(:final Revision from, :final Revision to):
      return repo.diff(from, to);
    case _Content(:final String id):
      return repo.content(id);
    case _FilesOf(:final Revision revision):
      return repo.filesOf(revision);
    case _Changes():
      return repo.changes();
    case _Stage(:final List<String> paths):
      repo.stage(paths);
      return null;
    case _PrepareResult(
      :final List<String> paths,
      :final List<Revision> parents,
      :final String anchor,
      :final String message,
    ):
      repo.stage(paths);
      return repo.commitIndex(
        parents: parents,
        anchor: anchor,
        message: message,
      );
    case _Advance(
      :final String target,
      :final Revision? expected,
      :final Revision next,
    ):
      return repo.advance(target, expected: expected, next: next);
    case _ResetPaths(:final List<String> paths, :final Revision? revision):
      repo.resetPaths(paths, revision);
      return null;
    case _DeleteRef(:final String ref):
      repo.deleteRef(ref);
      return null;
    case _SetRemote(:final String url):
      repo.setRemote(url);
      return null;
    case _RemoteUrl():
      return repo.remoteUrl();
    case _Fetch() || _Push() || _Close():
      throw StateError('not a local command');
  }
}
