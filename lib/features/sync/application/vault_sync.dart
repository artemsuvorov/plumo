import 'dart:async';
import 'dart:typed_data';

import '../../vaults/application/serialized_vault_storage.dart';
import '../../vaults/domain/vault_change.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/conflict_resolution.dart';
import '../domain/sync_hooks.dart';
import '../domain/sync_scope.dart';
import 'conflict_state.dart';
import '../domain/remote_transport.dart';
import '../domain/sync_binding.dart';
import '../domain/sync_record.dart';

import '../../vaults/domain/vault.dart';
import 'sync_step.dart';

/// What a vault's sync is doing now.
sealed class SyncActivity {
  const SyncActivity();
}

/// No step is running.
final class SyncIdle extends SyncActivity {
  const SyncIdle({
    this.last,
    this.unpublished = false,
    this.localChanges = false,
    this.times = SyncTimes.none,
    this.syncedBefore = false,
  });

  /// How the last step on this device in this session ended; null before
  /// the first.
  final SyncOutcome? last;

  /// This device recorded changes the remote may not have yet.
  final bool unpublished;

  /// Files here differ from what sync last recorded: edits no sync has
  /// taken yet (F3, owner, 2026-11-29), kept live as they are made.
  final bool localChanges;

  /// When this device last synced and last checked, across restarts.
  final SyncTimes times;

  /// The remote confirmed a revision of this binding at some point, even
  /// if no time was kept then (a vault synced before times were kept).
  final bool syncedBefore;

  /// Whether anything here is not on the remote yet.
  bool get notSynced => unpublished || localChanges;
}

/// A step is running.
final class SyncRunning extends SyncActivity {
  const SyncRunning({
    this.pushStarted = false,
    this.cancelRequested = false,
    this.checking = false,
  });

  /// Check now runs: it compares, and changes nothing.
  final bool checking;

  /// The native push has started: from now on it cannot be cancelled, and
  /// it runs to its own end (owner, 2026-11-25).
  final bool pushStarted;

  /// Cancel was asked for and took effect; the step stops at its next
  /// cancellation point.
  final bool cancelRequested;

  /// Whether Cancel can still take effect.
  bool get canCancel => !pushStarted && !cancelRequested;
}

/// What the sync status view drives: the activity and the user's actions.
abstract interface class SyncControls {
  SyncActivity get activity;
  Stream<SyncActivity> get changes;
  Future<SyncOutcome> sync({bool massDeletionConfirmed});

  /// Check now: compares both sides without changing anything.
  Future<SyncOutcome> check();
  bool cancel();
  Future<void> retryBlocked();

  /// Reconnect sync without history (ADR-015, section 4).
  Future<SyncOutcome> reconnect();

  /// Ends reconnect's review: removes [remove], keeps the other files.
  Future<void> finishReconnect(Set<String> remove);
}

/// The sync of one bound vault on this device: one step at a time, its
/// activity for the UI, and cancellation (doc 18). Every vault write goes
/// through the step, and so through the vault's serialized storage.
final class VaultSync implements SyncControls {
  VaultSync({
    required this.vault,
    required this.bindings,
    required this.records,
    required this._step,
    required this.storage,
    required this.hooks,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    // Live: an edit shows as not synced at once, without asking Git
    // (F3); a change sync cannot judge by its path is checked exactly.
    _watch = storage.changes.listen(_changed);
  }

  /// The vault's storage, the same its notes use.
  final SerializedVaultStorage storage;
  final SyncHooks hooks;

  final VaultId vault;
  final SyncBindingStore bindings;
  final SyncRecordStore records;
  final SyncStep Function() _step;

  // Synchronous, so that a push start is shown before the push runs on.
  final StreamController<SyncActivity> _changes =
      StreamController<SyncActivity>.broadcast(sync: true);
  SyncActivity _activity = const SyncIdle();
  TransferCancellation? _cancellation;
  Future<Object?> _queue = Future<Object?>.value();
  Future<SyncOutcome>? _running;
  bool _closed = false;
  late final StreamSubscription<VaultChange> _watch;
  final DateTime Function() _now;
  SyncTimes _times = SyncTimes.none;
  bool _timesLoaded = false;
  bool _syncedBefore = false;

  // What the idle state shows, kept so that a live change re-emits it.
  SyncOutcome? _last;
  bool _published = true;
  bool _local = false;
  Future<void>? _queuedCheck;

  void _idle({SyncOutcome? last, bool? unpublished, bool? local}) {
    _last = last ?? _last;
    _published = !(unpublished ?? !_published);
    _local = local ?? _local;
    _set(
      SyncIdle(
        last: _last,
        unpublished: !_published,
        localChanges: _local,
        times: _times,
        syncedBefore: _syncedBefore,
      ),
    );
  }

  Future<void> _loadTimes(SyncBinding b) async {
    _syncedBefore = b.lastPushed != null;
    if (_timesLoaded) {
      return;
    }
    _timesLoaded = true;
    try {
      _times = await records.times(b.bindingId);
    } on Object {
      _times = SyncTimes.none;
    }
  }

  /// Records when both sides were last compared, and synced; a failure
  /// to write is only a missing hint, never a sync failure.
  Future<void> _stamp(SyncBinding b, {required bool synced}) async {
    final DateTime at = _now().toUtc();
    _times = SyncTimes(syncedAt: synced ? at : _times.syncedAt, checkedAt: at);
    try {
      await records.saveTimes(b.bindingId, _times);
    } on Object {
      // Shown this session; lost at restart.
    }
  }

  void _changed(VaultChange change) {
    final List<String> paths = switch (change) {
      FileWritten(:final VaultPath path) ||
      FolderCreated(:final VaultPath path) ||
      EntryDeleted(:final VaultPath path) => <String>[path.toString()],
      EntryMoved(:final VaultPath from, :final VaultPath to) => <String>[
        from.toString(),
        to.toString(),
      ],
    };
    if (_closed || _activity is SyncRunning || paths.every(_ignored)) {
      // A step's own writes are judged when it ends.
      return;
    }
    if (!_local && paths.any(isSyncedPath)) {
      _idle(local: true);
    }
    if (change is! FileWritten) {
      // A folder deleted or moved may hold notes, or none: checked.
      unawaited(checkLocalChanges());
    }
  }

  /// Paths sync never takes and that hold nothing it takes: files it does
  /// not sync, and anything in a hidden folder but `.plumo/`.
  static bool _ignored(String path) {
    if (isSyncedPath(path)) {
      return false;
    }
    final List<String> s = path.split('/');
    if (s.any((String x) => x.startsWith('.'))) {
      return s.first != '.plumo';
    }
    return s.last.contains('.');
  }

  /// Compares the vault with what sync last recorded, exactly, on the
  /// history's worker and between steps: on attach, after each step, when
  /// the app returns to the foreground (another editor may have changed
  /// files), and after folders were deleted or moved. A check already
  /// queued is not queued again.
  Future<void> checkLocalChanges() {
    // A check that has not started yet reads the vault when it runs, so
    // it answers this request too.
    final Future<void>? queued = _queuedCheck;
    if (queued != null) {
      return queued;
    }
    if (_closed) {
      return Future<void>.value();
    }
    Future<void> run() async {
      try {
        await _serial(() async {
          _queuedCheck = null;
          final SyncBinding? b = await binding();
          if (b != null && _activity is SyncIdle) {
            _idle(local: await _localChanges(b));
          }
        });
      } on SyncStopped {
        // Closed meanwhile: nothing to show.
      }
    }

    return _queuedCheck = run();
  }

  Future<bool> _localChanges(SyncBinding b) async {
    try {
      return await _step().hasLocalChanges(b);
    } on Object {
      // When it cannot tell, it says what it last knew.
      return _local;
    }
  }

  @override
  SyncActivity get activity => _activity;
  @override
  Stream<SyncActivity> get changes => _changes.stream;

  void _set(SyncActivity a) {
    _activity = a;
    if (!_closed) {
      _changes.add(a);
    }
  }

  /// The vault's binding, or null when it is not bound on this device.
  Future<SyncBinding?> binding() async {
    for (final SyncBinding b in (await bindings.load()).bindings) {
      if (b.vault == vault) {
        return b;
      }
    }
    return null;
  }

  /// The report of the last step that integrated something, kept across
  /// restarts; null when there is none.
  Future<SyncReport?> lastReport() async {
    final SyncBinding? b = await binding();
    return b == null ? null : records.lastReport(b.bindingId);
  }

  /// The vault's conflict data now (ADR-018).
  Future<ConflictState> conflicts() => readConflictState(storage);

  /// This device's own version of each conflict its last report recorded,
  /// for labels by origin (owner, 2026-11-28).
  Future<Map<String, String>> localVersions() async =>
      (await lastReport())?.localVersions ?? const <String, String>{};

  /// A conflict object's bytes, checked against its hash, or null.
  Future<Uint8List?> conflictObject(String hash) =>
      readConflictObject(storage, hash);

  /// A vault file's bytes, or null when there is no such file.
  Future<Uint8List?> fileBytes(String path) async {
    final VaultPath p = VaultPath.parse(path);
    final VaultEntry? e = await storage.stat(p);
    return e == null || e.isDirectory ? null : storage.readBytes(p);
  }

  /// How many files of the vault sync leaves on this device: everything
  /// but Markdown notes with portable names and `.plumo/` (attachments are
  /// local-only until M10). Sync's own data under `.plumo/` is not counted.
  Future<int> localOnlyFiles() async {
    int count = 0;
    Future<void> walk(VaultPath folder) async {
      for (final VaultEntry e in await storage.list(folder)) {
        final String path = e.path.toString();
        if (e.isDirectory) {
          if (path != '.plumo') {
            await walk(e.path);
          }
        } else if (!isSyncedPath(path)) {
          count++;
        }
      }
    }

    await walk(VaultPath.root);
    return count;
  }

  /// Writes a removed version back (ADR-018, section 8): as a new note at
  /// [path], or over the note there. Open notes there look again.
  Future<void> restore(String path, Uint8List bytes) async {
    await storage.writeBytes(VaultPath.parse(path), bytes);
    await hooks.filesChanged(<String>[path]);
  }

  /// One work item at a time, in order.
  /// Work queued after [close] does not run: a data-root move may be
  /// under way, and nothing of sync may touch its area (ADR-016).
  Future<T> _serial<T>(Future<T> Function() work) {
    final Future<T> next = _queue.then((_) {
      if (_closed) {
        throw const SyncStopped();
      }
      return work();
    });
    _queue = next.then<Object?>((_) => null, onError: (Object _) => null);
    return next;
  }

  /// Runs one sync, or joins the one running. [massDeletionConfirmed] is
  /// the user's yes to the [SyncNeedsConfirmation] just shown.
  @override
  Future<SyncOutcome> sync({bool massDeletionConfirmed = false}) {
    final Future<SyncOutcome>? running = _running;
    if (running != null) {
      return running;
    }
    final Future<SyncOutcome> started = _serial(() async {
      final SyncBinding? b = await binding();
      if (b == null) {
        throw StateError('$vault is not bound');
      }
      final TransferCancellation c = _cancellation = TransferCancellation()
        ..onPushStart(() => _set(const SyncRunning(pushStarted: true)));
      _set(const SyncRunning());
      return _finish(
        () => _step().run(
          b,
          cancellation: c,
          massDeletionConfirmed: massDeletionConfirmed,
        ),
      );
    });
    _running = started;
    return started.whenComplete(() => _running = null);
  }

  /// Check now (owner, 2026-11-29): scans this device's files and fetches
  /// the remote's state; never pushes, merges, or changes a note. Joins a
  /// running sync instead of racing it.
  @override
  Future<SyncOutcome> check() {
    final Future<SyncOutcome>? running = _running;
    if (running != null) {
      return running;
    }
    return _serial(() async {
      final SyncBinding? b = await binding();
      if (b == null) {
        throw StateError('$vault is not bound');
      }
      await _loadTimes(b);
      final TransferCancellation c = _cancellation = TransferCancellation();
      _set(const SyncRunning(checking: true));
      SyncOutcome outcome;
      try {
        outcome = await _step().check(b, cancellation: c);
      } finally {
        _cancellation = null;
      }
      if (outcome is SyncChecked) {
        await _stamp(b, synced: false);
        _idle(
          last: outcome,
          unpublished: outcome.unpublished,
          local: outcome.localChanges,
        );
      } else {
        _idle(last: outcome);
      }
      return outcome;
    });
  }

  /// Asks the running step to stop. False when nothing can be cancelled
  /// now: no step runs, or its push has started.
  @override
  bool cancel() {
    final TransferCancellation? c = _cancellation;
    if (c == null || _activity is! SyncRunning || !c.cancel()) {
      return false;
    }
    _set(const SyncRunning(cancelRequested: true));
    return true;
  }

  /// Startup recovery (doc 18, "Recovery"): finishes or rolls back an
  /// interrupted step before anything else of this vault's sync runs.
  Future<SyncOutcome> recover() => _serial(() async {
    final SyncBinding? b = await binding();
    if (b == null) {
      return const NothingToRecover();
    }
    _set(const SyncRunning());
    return _finish(() => _step().recover(b));
  });

  /// Drops a blocked record so the next sync plans again (doc 18).
  @override
  Future<void> retryBlocked() => _serial(() async {
    final SyncBinding? b = await binding();
    if (b != null) {
      await _step().retryBlocked(b);
      _idle(unpublished: await _unpublished(b), local: await _localChanges(b));
    }
  });

  @override
  Future<SyncOutcome> reconnect() => _serial(() async {
    final SyncBinding? b = await binding();
    if (b == null) {
      throw StateError('$vault is not bound');
    }
    final TransferCancellation c = _cancellation = TransferCancellation()
      ..onPushStart(() => _set(const SyncRunning(pushStarted: true)));
    _set(const SyncRunning());
    return _finish(() => _step().reconnect(b, cancellation: c));
  });

  @override
  Future<void> finishReconnect(Set<String> remove) => _serial(() async {
    final SyncBinding? b = await binding();
    if (b != null) {
      await _step().finishReconnect(b, remove: remove);
      _idle(unpublished: await _unpublished(b), local: await _localChanges(b));
    }
  });

  /// Resolves the conflict [conflictId] with [choice] (ADR-018, section 7).
  Future<SyncOutcome> resolve(
    String conflictId,
    ResolutionChoice choice,
    Map<String, Uint8List?> outcome,
  ) => _serial(() async {
    final SyncBinding? b = await binding();
    if (b == null) {
      throw StateError('$vault is not bound');
    }
    _set(const SyncRunning());
    return _finish(
      () => _step().resolve(
        b,
        conflictId: conflictId,
        choice: choice,
        outcome: outcome,
      ),
    );
  });

  Future<SyncOutcome> _finish(Future<SyncOutcome> Function() run) async {
    SyncOutcome outcome;
    try {
      outcome = await run();
    } finally {
      _cancellation = null;
    }
    final SyncBinding? after = await binding();
    final bool unpublished = after != null && await _unpublished(after);
    final bool local = after != null && await _localChanges(after);
    if (after != null) {
      await _loadTimes(after);
      // Synced only when the step ended with both sides the same.
      if (outcome is SyncDone && !unpublished && !local) {
        await _stamp(after, synced: true);
      }
    }
    _idle(last: outcome, unpublished: unpublished, local: local);
    return outcome;
  }

  Future<bool> _unpublished(SyncBinding b) async {
    try {
      return await _step().hasUnpublished(b);
    } on Object {
      return false;
    }
  }

  /// Waits for the running step, then refuses new work: for a data-root
  /// move (ADR-016) and for closing the vault. A running push is never
  /// interrupted; a fetch is cancelled.
  Future<void> close() async {
    _cancellation?.cancel();
    final Future<Object?> idle = _queue;
    _closed = true;
    await _watch.cancel();
    await idle;
    await _changes.close();
  }
}

/// Sync of this vault was stopped ([VaultSync.close]): for a data-root
/// move, or because the vault closed. Nothing ran.
final class SyncStopped implements Exception {
  const SyncStopped();

  @override
  String toString() => 'SyncStopped';
}
