// M5 slice 8: Git off the UI isolate. One long-lived isolate per
// repository owns the library's repository objects (git2dart's native
// handles cannot be sent between isolates) and runs one command at a time.
//
// Lifecycle:
//   - serialized: the owning side keeps the queue and sends the next command
//     only after the previous one answered, so commands never overlap;
//   - cancellation: a queued command can be cancelled before it starts. A
//     running one can only be cancelled where the library checks: git_dart's
//     status asks a Cancellation, which here reads a flag in native memory
//     that the owning isolate sets (messages cannot arrive while a
//     synchronous call blocks the worker). git2dart's libgit2 calls cannot
//     be interrupted;
//   - shutdown: finishes the running command, cancels the queued ones,
//     closes the repository, and ends the isolate;
//   - isolate failure: if the isolate dies, the running and queued commands
//     fail with GitWorkerDied, and a new worker can open the repository
//     again.

import 'dart:async';
import 'dart:collection';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:git2dart/git2dart.dart' as g2;
import 'package:git_dart/git_dart.dart' as gd;

import 'git2dart_backend.dart';
import 'history_readers.dart';
import 'merge_inputs.dart';

enum GitBackendKind { git2dart, gitDart }

/// Commands are plain data, sent to the worker.
sealed class GitCommand {
  const GitCommand();
}

final class OpenRepo extends GitCommand {
  const OpenRepo(this.gitDir, this.workTree);
  final String gitDir;
  final String workTree;
}

/// Status of the working tree: the number of entries.
final class StatusCount extends GitCommand {
  const StatusCount();
}

/// Stages exactly [paths] from the working tree.
final class StagePaths extends GitCommand {
  const StagePaths(this.paths);
  final List<String> paths;
}

/// Commits the index on the current branch; returns the commit ID.
final class CommitIndex extends GitCommand {
  const CommitIndex(this.message);
  final String message;
}

/// Fetches `origin` (a configured remote); returns nothing.
final class FetchOrigin extends GitCommand {
  const FetchOrigin();
}

/// Builds the merge input between two refs; returns case counts.
final class BuildMergeInput extends GitCommand {
  const BuildMergeInput(this.localRef, this.remoteRef, this.vaultId);
  final String localRef;
  final String remoteRef;
  final String vaultId;
}

/// Blocks the worker for [ms] milliseconds, as a long native call would.
final class BlockFor extends GitCommand {
  const BlockFor(this.ms);
  final int ms;
}

/// Ends the worker abruptly, as a native crash would.
final class DieNow extends GitCommand {
  const DieNow();
}

/// Creates a Git directory that is bare on disk (ADR-015) and opens it
/// with [workTree] attached.
final class InitAndOpen extends GitCommand {
  const InitAndOpen(this.gitDir, this.workTree, this.branch);
  final String gitDir;
  final String workTree;
  final String branch;
}

final class AddRemote extends GitCommand {
  const AddRemote(this.name, this.url);
  final String name;
  final String url;
}

/// Pushes local [branch] to the same branch of `origin`.
final class PushBranch extends GitCommand {
  const PushBranch(this.branch);
  final String branch;
}

/// Points local [branch] at [remoteRef] and the index at its tree, leaving
/// the working tree alone (the fixture's second device).
final class AdoptRemoteBranch extends GitCommand {
  const AdoptRemoteBranch(this.remoteRef, this.branch);
  final String remoteRef;
  final String branch;
}

/// Clones [url] into [dir] over HTTPS with TLS verification, from the
/// worker isolate (checks native loading and certificates off the UI
/// isolate).
final class CloneTo extends GitCommand {
  const CloneTo(this.url, this.dir);
  final String url;
  final String dir;
}

/// The process's resident memory now, in bytes.
final class ResidentMemory extends GitCommand {
  const ResidentMemory();
}

final class CloseRepo extends GitCommand {
  const CloseRepo();
}

final class GitCancelled implements Exception {
  const GitCancelled(this.reason);
  final String reason;
  @override
  String toString() => 'GitCancelled($reason)';
}

final class GitWorkerDied implements Exception {
  const GitWorkerDied();
  @override
  String toString() => 'GitWorkerDied';
}

final class GitCommandFailed implements Exception {
  const GitCommandFailed(this.message);
  final String message;
  @override
  String toString() => 'GitCommandFailed($message)';
}

/// A handle to cancel one command.
final class CancelToken {
  bool _cancelled = false;
  void Function()? _onCancel;
  bool get isCancelled => _cancelled;
  void cancel() {
    _cancelled = true;
    _onCancel?.call();
  }
}

final class _Job {
  _Job(this.command, this.token);
  final GitCommand command;
  final CancelToken? token;
  final Completer<Object?> done = Completer<Object?>();
  final Stopwatch clock = Stopwatch();
}

final class GitWorker {
  GitWorker._(this.kind, this._isolate, this._send, this._replies, this._flag);

  final GitBackendKind kind;
  final Isolate _isolate;
  final SendPort _send;
  final ReceivePort _replies;

  /// A flag in native memory, read by the worker during cancellable work.
  final Pointer<Int32> _flag;

  final Queue<_Job> _queue = Queue<_Job>();
  _Job? _running;
  bool _closing = false;
  bool _dead = false;

  /// Commands in the order they started, with how long each took.
  final List<({String command, Duration took})> history =
      <({String command, Duration took})>[];

  bool get isAlive => !_dead;

  static Future<GitWorker> spawn(GitBackendKind kind) async {
    final ReceivePort replies = ReceivePort();
    final Pointer<Int32> flag = calloc<Int32>();
    final Isolate isolate = await Isolate.spawn(
      _workerMain,
      (replies.sendPort, kind, flag.address),
      onExit: replies.sendPort,
      onError: replies.sendPort,
      errorsAreFatal: true,
    );
    // The worker's own port comes first; the rest is read below.
    final Completer<SendPort> ready = Completer<SendPort>();
    late final GitWorker worker;
    replies.listen((Object? message) {
      if (!ready.isCompleted && message is SendPort) {
        ready.complete(message);
        return;
      }
      worker._onReply(message);
    });
    final SendPort send = await ready.future;
    worker = GitWorker._(kind, isolate, send, replies, flag);
    return worker;
  }

  /// Queues [command]; answers when it has run, in order.
  Future<T> run<T>(GitCommand command, {CancelToken? cancel}) {
    if (_dead) {
      return Future<T>.error(const GitWorkerDied());
    }
    if (_closing) {
      return Future<T>.error(const GitCancelled('worker is shutting down'));
    }
    final _Job job = _Job(command, cancel);
    cancel?._onCancel = () => _cancel(job);
    _queue.add(job);
    _pump();
    return job.done.future.then((Object? v) => v as T);
  }

  void _cancel(_Job job) {
    if (_queue.remove(job)) {
      job.done.completeError(const GitCancelled('cancelled before it started'));
    } else if (identical(_running, job)) {
      // Running: tell the worker through native memory; only work that
      // checks (git_dart's status) stops.
      _flag.value = 1;
    }
  }

  void _pump() {
    if (_running != null || _queue.isEmpty || _dead) {
      return;
    }
    final _Job job = _running = _queue.removeFirst();
    _flag.value = 0;
    job.clock.start();
    _send.send(job.command);
  }

  void _onReply(Object? message) {
    if (message == null || message is List) {
      // onExit sends null; onError sends [error, stack].
      _die();
      return;
    }
    final _Job? job = _running;
    _running = null;
    if (job != null) {
      job.clock.stop();
      history.add((
        command: job.command.runtimeType.toString(),
        took: job.clock.elapsed,
      ));
      final (bool ok, Object? value) = message as (bool, Object?);
      if (ok) {
        job.done.complete(value);
      } else if (value == 'cancelled') {
        job.done.completeError(const GitCancelled('cancelled while running'));
      } else {
        job.done.completeError(GitCommandFailed('$value'));
      }
    }
    _pump();
  }

  void _die() {
    if (_dead) {
      return;
    }
    _dead = true;
    _running?.done.completeError(const GitWorkerDied());
    _running = null;
    while (_queue.isNotEmpty) {
      _queue.removeFirst().done.completeError(const GitWorkerDied());
    }
    _replies.close();
  }

  /// Finishes the running command, cancels the queued ones, closes the
  /// repository, and ends the isolate.
  Future<void> shutdown() async {
    if (_dead) {
      return;
    }
    _closing = true;
    while (_queue.isNotEmpty) {
      _queue.removeFirst().done.completeError(
        const GitCancelled('worker shut down'),
      );
    }
    final _Job? running = _running;
    if (running != null) {
      await running.done.future.then((_) {}, onError: (Object _) {});
    }
    final _Job close = _Job(const CloseRepo(), null);
    _queue.add(close);
    _closing = false;
    _pump();
    _closing = true;
    await close.done.future.then((_) {}, onError: (Object _) {});
    _isolate.kill(priority: Isolate.immediate);
    _die();
    calloc.free(_flag);
  }

  /// Kills the isolate from outside, as the OS or a crash would.
  void kill() => _isolate.kill(priority: Isolate.immediate);
}

// ---- the worker isolate ----------------------------------------------------

final class _NativeCancellation implements gd.Cancellation {
  _NativeCancellation(this._flag);
  final Pointer<Int32> _flag;
  @override
  bool get isCancelled => _flag.value != 0;
}

Future<void> _workerMain((SendPort, GitBackendKind, int) args) async {
  final (SendPort out, GitBackendKind kind, int flagAddress) = args;
  final Pointer<Int32> flag = Pointer<Int32>.fromAddress(flagAddress);
  final ReceivePort inbox = ReceivePort();
  out.send(inbox.sendPort);
  final _WorkerState state = _WorkerState(kind, _NativeCancellation(flag));
  await for (final Object? message in inbox) {
    final GitCommand command = message! as GitCommand;
    if (command is DieNow) {
      Isolate.exit();
    }
    try {
      final Object? result = await state.handle(command);
      out.send((true, result));
    } on gd.CancelledException {
      out.send((false, 'cancelled'));
    } on Object catch (error) {
      out.send((false, '$error'));
    }
    if (command is CloseRepo) {
      inbox.close();
    }
  }
}

final class _WorkerState {
  _WorkerState(this.kind, this.cancel);
  final GitBackendKind kind;
  final gd.Cancellation cancel;
  g2.Repository? _g2;
  gd.Repository? _gd;
  String? _gitDir;

  Future<Object?> handle(GitCommand c) async {
    switch (c) {
      case OpenRepo(:final String gitDir, :final String workTree):
        _gitDir = gitDir;
        if (kind == GitBackendKind.git2dart) {
          _g2 = g2.Repository.open(gitDir)..setWorkdir(path: workTree);
        } else {
          _gd = gd.Repository.at(gitDir, workTree: workTree)
            ..hooks = gd.HookRunner.none;
        }
        return null;
      case StatusCount():
        if (kind == GitBackendKind.git2dart) {
          return rawStatus(_g2!, StatusOptionsMode.explicitFlags).length;
        }
        return _gd!
            .status(collapseUntrackedDirectories: false, cancel: cancel)
            .entries
            .length;
      case StagePaths(:final List<String> paths):
        if (kind == GitBackendKind.git2dart) {
          final g2.Index index = _g2!.index;
          paths.forEach(index.add);
          index.write();
        } else {
          paths.forEach(_gd!.stage);
        }
        return paths.length;
      case CommitIndex(:final String message):
        if (kind == GitBackendKind.git2dart) {
          final g2.Repository r = _g2!;
          final g2.Signature who = g2.Signature.create(
            name: 'Plumo Spike',
            email: 'spike@example.invalid',
          );
          return g2.Commit.create(
            repo: r,
            updateRef: 'HEAD',
            author: who,
            committer: who,
            message: message,
            tree: g2.Tree.lookup(repo: r, oid: r.index.writeTree()),
            parents: r.isBranchUnborn
                ? <g2.Commit>[]
                : <g2.Commit>[g2.Commit.lookup(repo: r, oid: r.head.target)],
          ).sha;
        }
        return _gd!
            .commitIndex(
              message: message,
              noVerify: true,
              author: gd.Identity(
                name: 'Plumo Spike',
                email: 'spike@example.invalid',
                seconds: DateTime.now().millisecondsSinceEpoch ~/ 1000,
                timezone: '+0000',
              ),
            )
            .hex;
      case FetchOrigin():
        if (kind == GitBackendKind.git2dart) {
          g2.Remote.lookup(repo: _g2!, name: 'origin').fetch();
        } else {
          final gd.Repository r = _gd!;
          await gd.fetch(r, r.remotes.named('origin')!);
        }
        return null;
      case BuildMergeInput(
        :final String localRef,
        :final String remoteRef,
        :final String vaultId,
      ):
        final HistoryReader reader = kind == GitBackendKind.git2dart
            ? Git2dartHistory(_gitDir!)
            : GitDartHistory.at(_gitDir!);
        try {
          final MergeInput m = buildMergeInput(
            reader: reader,
            vaultId: vaultId,
            local: reader.revision(localRef)!,
            remote: reader.revision(remoteRef)!,
          );
          final Map<String, int> counts = <String, int>{};
          for (final FileInput f in m.files) {
            counts[f.kind.name] = (counts[f.kind.name] ?? 0) + 1;
          }
          return counts;
        } finally {
          switch (reader) {
            case Git2dartHistory():
              reader.close();
            case GitDartHistory():
              reader.close();
          }
        }
      case BlockFor(:final int ms):
        sleep(Duration(milliseconds: ms));
        return null;
      case DieNow():
        return null;
      case InitAndOpen(
        :final String gitDir,
        :final String workTree,
        :final String branch,
      ):
        _gitDir = gitDir;
        if (kind == GitBackendKind.git2dart) {
          g2.Repository.init(
            path: gitDir,
            bare: true,
            initialHead: branch,
          ).free();
          _g2 = g2.Repository.open(gitDir)..setWorkdir(path: workTree);
        } else {
          gd.Repository.init(gitDir, bare: true, defaultBranch: branch).close();
          _gd = gd.Repository.at(gitDir, workTree: workTree)
            ..hooks = gd.HookRunner.none;
        }
        return null;
      case AddRemote(:final String name, :final String url):
        if (kind == GitBackendKind.git2dart) {
          g2.Remote.create(repo: _g2!, name: name, url: url);
        } else {
          _gd!.remotes.add(name, url);
          _gd!.reloadConfig();
        }
        return null;
      case PushBranch(:final String branch):
        if (kind == GitBackendKind.git2dart) {
          g2.Remote.lookup(
            repo: _g2!,
            name: 'origin',
          ).push(refspecs: <String>['refs/heads/$branch:refs/heads/$branch']);
        } else {
          final gd.Repository r = _gd!;
          final gd.PushResult res = await gd.push(
            r,
            r.remotes.named('origin')!,
            branches: <String>[branch],
            noVerify: true,
          );
          if (!res.ok) {
            throw StateError('push refused: ${res.rejected}');
          }
        }
        return null;
      case AdoptRemoteBranch(:final String remoteRef, :final String branch):
        if (kind == GitBackendKind.git2dart) {
          final g2.Repository r = _g2!;
          final g2.Commit c =
              g2.RevParse.single(repo: r, spec: remoteRef) as g2.Commit;
          g2.Reference.create(
            repo: r,
            name: 'refs/heads/$branch',
            target: c.oid,
            force: true,
          ).free();
          final g2.Index index = r.index;
          index.readTree(c.tree);
          index.write();
        } else {
          final gd.Repository r = _gd!;
          final gd.ObjectId id = r.resolve(remoteRef)!;
          r.refs.write('refs/heads/$branch', id);
          gd.reset(r, id);
        }
        return null;
      case CloneTo(:final String url, :final String dir):
        if (kind == GitBackendKind.git2dart) {
          g2.Repository.clone(url: url, localPath: dir).free();
        } else {
          await gd.clone(url, dir);
        }
        return null;
      case ResidentMemory():
        return ProcessInfo.currentRss;
      case CloseRepo():
        _g2?.free();
        _gd?.close();
        _g2 = null;
        _gd = null;
        return null;
    }
  }
}
