/// One sync step and its recovery (doc 18, "The step" and "Recovery").
/// Provider-neutral: it reaches the history only through [SyncBackend],
/// Plumo's state only through [SyncHooks], and the vault only through
/// Plumo's serialized storage.
///
/// A note both devices modified goes through the merge engine (slice 7).
/// Any other change on both sides, or a merge that needs the user, stops
/// the step before its record, changing nothing, until conflict data
/// (slice 8).
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../vaults/application/serialized_vault_storage.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/commit_messages.dart';
import '../domain/conflict_data.dart';
import '../domain/conflict_resolution.dart';
import '../domain/history.dart';
import '../domain/mass_deletion.dart';
import '../domain/remote_access.dart';
import '../domain/merge/three_way_merge.dart';
import '../domain/remote_transport.dart';
import '../domain/sync_backend.dart';
import '../domain/sync_binding.dart';
import '../domain/sync_hooks.dart';
import '../domain/sync_record.dart';
import '../domain/sync_repository.dart';
import '../domain/sync_scope.dart';
import 'conflict_state.dart';
import 'merge_front_matter.dart';
import 'sync_safety.dart';

/// Called at each named crash point; tests throw from it to simulate a
/// process killed there (doc 18, "States").
typedef FailurePoint = void Function(String point);

void _noFailure(String _) {}

/// Why a step changed nothing.
enum SyncStopReason {
  /// The binding is not ready: see [SyncNotStarted.detail].
  notReady,

  /// The history was set aside or reset; only recovery may run (slice 11).
  historyNotIntact,

  /// The target has no revision yet.
  noHistory,

  /// The two histories share no base: the reconnect flow (slice 11).
  noCommonHistory,

  /// A note changed on both sides; merging is slice 7.
  changedOnBothSides,

  /// A touched file changed between the plan and the apply; the next sync
  /// starts from the new state.
  changedMeanwhile,

  /// Reconnect sync left files on one side only for the user to keep or
  /// remove; nothing is published until then (ADR-015, section 4).
  reconnectReview,

  /// The remote cannot be reached now: see [SyncNotStarted.detail], a
  /// [RemoteAccessBlocked] (M7).
  remoteAccess,
}

sealed class SyncOutcome {
  const SyncOutcome();
}

/// Check now (owner, 2026-11-29): this device's files and the remote were
/// compared. Nothing was pushed, merged, recorded, or written to the vault;
/// only the remote's revision was fetched into the history.
final class SyncChecked extends SyncOutcome {
  const SyncChecked({
    required this.localChanges,
    required this.unpublished,
    required this.incoming,
    this.remoteMissing = false,
  });

  /// Files here differ from what sync last recorded.
  final bool localChanges;

  /// This device recorded revisions the remote does not have yet.
  final bool unpublished;

  /// The remote has revisions this device does not have yet.
  final bool incoming;

  /// The remote no longer holds the vault it held.
  final bool remoteMissing;

  /// Both sides hold the same notes.
  bool get inSync =>
      !localChanges && !unpublished && !incoming && !remoteMissing;

  @override
  String toString() =>
      'SyncChecked(local: $localChanges, unpublished: $unpublished, '
      'incoming: $incoming${remoteMissing ? ', remote missing' : ''})';
}

/// The step finished: integrated what came in (if anything) and published.
final class SyncDone extends SyncOutcome {
  const SyncDone({this.report, this.push});

  /// What the integration did; null when nothing came in.
  final SyncReport? report;

  /// The publish, when there was something to send.
  final PushOutcome? push;

  @override
  String toString() => 'SyncDone($report, $push)';
}

final class SyncNotStarted extends SyncOutcome {
  const SyncNotStarted(this.reason, [this.detail]);
  final SyncStopReason reason;
  final Object? detail;

  @override
  String toString() => 'SyncNotStarted(${reason.name}, $detail)';
}

/// More than half of the tracked notes would be deleted: stops before
/// anything changes and asks (ADR-015, section 3).
final class SyncNeedsConfirmation extends SyncOutcome {
  const SyncNeedsConfirmation(this.deletion);
  final MassDeletion deletion;

  @override
  String toString() => 'SyncNeedsConfirmation($deletion)';
}

/// An unfinished link update; nothing changes until it is finished or
/// undone (doc 18, recovery rule 5).
final class SyncWaiting extends SyncOutcome {
  const SyncWaiting(this.reason);
  final String reason;

  @override
  String toString() => 'SyncWaiting($reason)';
}

/// Why a blocked record blocks.
enum BlockReason {
  /// Another program changed files the step touched.
  changedElsewhere,

  /// A conflict's copy name is held by another file (ADR-018, section 3):
  /// nothing was written, and the step waits until the name is free.
  copyNameTaken,
}

/// A blocked record stops every sync of the vault until the user acts:
/// another program changed files the step touched (sync's own writes were
/// rolled back, and the record keeps both versions), or a conflict copy's
/// name is taken (nothing was written).
final class SyncBlocked extends SyncOutcome {
  const SyncBlocked(this.paths, {this.reason = BlockReason.changedElsewhere});
  final List<String> paths;
  final BlockReason reason;

  @override
  String toString() => 'SyncBlocked(${reason.name}, $paths)';
}

/// The target moved by something other than this step (doc 18, rule 3).
final class SyncInconsistent extends SyncOutcome {
  const SyncInconsistent(this.reason);
  final String reason;

  @override
  String toString() => 'SyncInconsistent($reason)';
}

/// "Interrupted sync could not be recovered automatically" (doc 18, rule
/// 2): the record is kept for diagnosis, nothing changes.
final class SyncRecoveryFailed extends SyncOutcome {
  const SyncRecoveryFailed(this.reason);
  final String reason;

  @override
  String toString() => 'SyncRecoveryFailed($reason)';
}

final class SyncTransportFailed extends SyncOutcome {
  const SyncTransportFailed(this.failure, {this.diagnosis});
  final TransportFailure failure;

  /// What the provider said about the refusal (M7); null when it could
  /// not tell.
  final RemoteDiagnosis? diagnosis;

  @override
  String toString() => 'SyncTransportFailed($failure)';
}

/// Reconnect sync without history integrated the remote (ADR-015,
/// section 4) and published nothing: [review] lists the files on one side
/// only, for the user to keep or remove; then a sync publishes.
final class SyncReconnected extends SyncOutcome {
  const SyncReconnected(this.report, this.review);

  /// What the integration wrote: the remote's files that were missing here,
  /// and conflict data for every file that differs.
  final SyncReport? report;
  final List<String> review;

  @override
  String toString() => 'SyncReconnected($review)';
}

final class SyncCancelled extends SyncOutcome {
  const SyncCancelled();

  @override
  String toString() => 'SyncCancelled';
}

/// Recovery found no record.
final class NothingToRecover extends SyncOutcome {
  const NothingToRecover();

  @override
  String toString() => 'NothingToRecover';
}

/// Recovery finished an interrupted step.
final class RecoveryCompleted extends SyncOutcome {
  const RecoveryCompleted(this.report);
  final SyncReport report;

  @override
  String toString() => 'RecoveryCompleted($report)';
}

/// The bytes a step needs, SHA-256 to bytes.
typedef _Versions = Map<String, Uint8List>;

final class SyncStep {
  SyncStep({
    required this.bindings,
    required this.records,
    required this.backends,
    required this.safety,
    required this.storage,
    required this.hooks,
    this.fail = _noFailure,
    this.frontMatter = mergedFrontMatterAccepted,
    this.access = const LocalRemoteAccess(),
    Random? random,
  }) : _random = random ?? Random.secure();

  final SyncBindingStore bindings;
  final SyncRecordStore records;
  final SyncBackends backends;
  final SyncSafety safety;

  /// The bound vault's storage; every vault write goes through it.
  final SerializedVaultStorage storage;
  final SyncHooks hooks;
  final FailurePoint fail;

  /// The front-matter rule for merged notes (doc 16).
  final FrontMatterCheck frontMatter;

  /// Credentials for each transfer, prepared before it (M7).
  final RemoteAccess access;
  final Random _random;

  static const String _localAnchor = 'local';

  /// How many refused pushes start a new step before giving up for now.
  static const int maxPublishRounds = 3;

  String _newStepId() => List<String>.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  static Revision _rev(String id) => Revision(id, DateTime.utc(1970));

  // -------------------------------------------------------------------------
  // The step
  // -------------------------------------------------------------------------

  /// One sync of [binding]: preflight, local changes, fetch, integration,
  /// publish. [massDeletionConfirmed] is the user's explicit yes to a
  /// [SyncNeedsConfirmation] shown for the same change.
  Future<SyncOutcome> run(
    SyncBinding binding, {
    TransferCancellation? cancellation,
    bool massDeletionConfirmed = false,
  }) async {
    // 1. Preflight.
    final BindingReadiness ready = await safety.readiness(binding);
    if (ready is! BindingReady) {
      return SyncNotStarted(SyncStopReason.notReady, ready);
    }
    if (binding.historySetAside != null) {
      return const SyncNotStarted(SyncStopReason.historyNotIntact);
    }
    if (binding.reconnectReview case final List<String> review) {
      return SyncNotStarted(SyncStopReason.reconnectReview, review);
    }
    switch (await records.load(binding.bindingId)) {
      case RecordUnreadable(:final String reason):
        return SyncRecoveryFailed(reason);
      case RecordFound():
        final SyncOutcome recovered = await recover(binding);
        if (recovered is! RecoveryCompleted) {
          return recovered;
        }
      case NoRecord():
        break;
    }
    final HistoryState history = await safety.history(binding);
    if (history is! HistoryIntact) {
      return SyncNotStarted(SyncStopReason.historyNotIntact, history);
    }
    final String? early = await hooks.blocker();
    if (early != null) {
      return SyncWaiting(early);
    }
    await hooks.saveOpenNotes();

    final SyncBackend backend = await backends.open(binding);
    try {
      SyncBinding current = binding;
      SyncReport? report;
      for (int round = 0; round < maxPublishRounds; round++) {
        // 2. Local changes, outside the record.
        final SyncOutcome? local = await _recordLocal(
          current,
          backend,
          massDeletionConfirmed,
        );
        if (local != null) {
          return local;
        }
        // 3. Fetch, and settle an uncertain push from before.
        final Object fetchedOrStop = await _fetchWithAccess(
          current,
          backend,
          current.target,
          cancellation,
        );
        if (fetchedOrStop is SyncOutcome) {
          return fetchedOrStop;
        }
        final FetchOutcome fetched = fetchedOrStop as FetchOutcome;
        final Revision? remote;
        switch (fetched) {
          case Fetched(remote: final Revision? r):
            remote = r;
          case FetchCancelled():
            return const SyncCancelled();
          case FetchFailed(:final TransportFailure failure):
            return SyncTransportFailed(failure);
        }
        current = await _settleUncertain(current, remote);

        // 4–10. Integrate what came in.
        final Object? integrated = await _integrate(
          current,
          backend,
          remote,
          massDeletionConfirmed,
        );
        if (integrated is SyncOutcome) {
          return integrated;
        }
        report = (integrated as SyncReport?) ?? report;

        // 11. Publish.
        final PushOutcome? push = await _publish(
          current,
          backend,
          remote,
          cancellation,
        );
        current = (await _bindingOf(current)) ?? current;
        if (push is PushRefused) {
          continue; // The remote moved on: a new step from it.
        }
        return SyncDone(report: report, push: push);
      }
      return SyncDone(report: report, push: const PushRefused('retry later'));
    } finally {
      await backend.close();
    }
  }

  Future<SyncBinding?> _bindingOf(SyncBinding b) async {
    for (final SyncBinding x in (await bindings.load()).bindings) {
      if (x.bindingId == b.bindingId) {
        return x;
      }
    }
    return null;
  }

  /// Records this device's changes to synced paths as a revision on the
  /// target, in one exclusive step after the journal check, so that a
  /// half-applied link update is never recorded.
  Future<SyncOutcome?> _recordLocal(
    SyncBinding binding,
    SyncBackend backend,
    bool massDeletionConfirmed,
  ) {
    return storage.barrier<SyncOutcome?>((VaultStorage s) async {
      final String? blocked = await hooks.blocker();
      if (blocked != null) {
        return SyncWaiting(blocked);
      }
      final Revision? tip = await backend.revisionOf(binding.target);
      if (tip == null) {
        return const SyncNotStarted(SyncStopReason.noHistory);
      }
      final List<WorkingChange> changes = <WorkingChange>[
        for (final WorkingChange c in await backend.changes())
          if (isSyncedPath(c.path)) c,
      ];
      if (changes.isEmpty) {
        return null;
      }
      final List<TreeFile> tracked = await backend.filesOf(tip);
      final List<String> deleted = <String>[
        for (final WorkingChange c in changes)
          if (c.kind == WorkingChangeKind.deleted) c.path,
      ];
      MassDeletion? guard = massDeletionOf(
        tracked: tracked.map((TreeFile f) => f.path),
        deleted: deleted,
      );
      if (guard != null) {
        // Only when the guard would stop: renames lose nothing (F8).
        guard = massDeletionOf(
          tracked: tracked.map((TreeFile f) => f.path),
          deleted: deleted,
          moved: await _renames(backend, tracked, deleted, <String>[
            for (final WorkingChange c in changes)
              if (c.kind == WorkingChangeKind.added) c.path,
          ], (String path) => _bytesAt(s, path)),
        );
      }
      if (guard != null && !massDeletionConfirmed) {
        return SyncNeedsConfirmation(guard);
      }
      final Revision next = await backend.prepareResult(
        paths: <String>{for (final WorkingChange c in changes) c.path},
        parents: <Revision>[tip],
        anchor: _localAnchor,
        message: CommitMessages.sync,
      );
      if (!await backend.advance(binding.target, expected: tip, next: next)) {
        return const SyncInconsistent(
          'the target moved during the local commit',
        );
      }
      await backend.dropAnchor(_localAnchor);
      return null;
    });
  }

  /// Which of [deleted], tracked in [tracked], reappear byte for byte at
  /// one of [added] (F8): genuine renames, by [movedNotes]' rule.
  Future<Set<String>> _renames(
    SyncBackend backend,
    List<TreeFile> tracked,
    List<String> deleted,
    List<String> added,
    Future<Uint8List?> Function(String path) bytesOf,
  ) async {
    final Map<String, String> contentOf = <String, String>{
      for (final TreeFile f in tracked) f.path: f.content,
    };
    final Map<String, String> gone = <String, String>{
      for (final String path in deleted)
        if (contentOf[path] case final String id when isGuardedNote(path))
          path: sha256.convert(await backend.content(id)).toString(),
    };
    final Map<String, String> arrived = <String, String>{};
    for (final String path in added) {
      if (!isGuardedNote(path)) {
        continue;
      }
      final Uint8List? bytes = await bytesOf(path);
      if (bytes != null) {
        arrived[path] = sha256.convert(bytes).toString();
      }
    }
    return movedNotes(deleted: gone, added: arrived);
  }

  /// The owner's rule for an uncertain push (2026-11-28): after the fetch,
  /// the remote at the intended revision is success; anything else is no
  /// longer uncertain, and integration goes on from what the remote has.
  Future<SyncBinding> _settleUncertain(
    SyncBinding binding,
    Revision? remote,
  ) async {
    final UncertainPush? u = binding.uncertainPush;
    if (u == null) {
      return binding;
    }
    final SyncBinding settled = remote?.id == u.intended
        ? binding.copyWith(lastPushed: u.intended, clearUncertainPush: true)
        : binding.copyWith(clearUncertainPush: true);
    await bindings.save(settled);
    return settled;
  }

  /// Steps 4–10: the plan, the record, the two exclusive steps, the
  /// advance, the report. Returns a [SyncOutcome] to stop with, a
  /// [SyncReport] when something was integrated, or null when nothing came
  /// in.
  Future<Object?> _integrate(
    SyncBinding binding,
    SyncBackend backend,
    Revision? remote,
    bool massDeletionConfirmed, {
    bool noBase = false,
  }) async {
    if (remote == null) {
      return null;
    }
    final Revision local = (await backend.revisionOf(binding.target))!;
    if (local == remote) {
      return null;
    }
    // Reconnect sync has no base by definition (ADR-015, section 4): every
    // file of each side is an addition, and nothing merges automatically.
    final Revision? base = noBase
        ? null
        : await backend.mergeBase(local, remote);
    if (base == null && !noBase) {
      return const SyncNotStarted(SyncStopReason.noCommonHistory);
    }
    if (base == remote) {
      return null; // Only this device has new revisions.
    }
    Future<List<TreeChange>> added(Revision r) async => <TreeChange>[
      for (final TreeFile f in await backend.filesOf(r))
        TreeChange(
          TreeChangeKind.added,
          newPath: f.path,
          newContent: f.content,
        ),
    ];

    // 4. The plan: remote-only changes are taken; a note both modified
    // goes through the merge engine; any other change on both sides stops
    // the step until conflict data (slice 8).
    final List<TreeChange> outgoing = base == null
        ? await added(local)
        : base == local
        ? const <TreeChange>[]
        : await backend.diff(base, local);
    final Map<String, TreeChange> localByPath = <String, TreeChange>{
      for (final TreeChange c in outgoing)
        for (final String path in <String?>[c.oldPath, c.newPath].nonNulls)
          path: c,
    };
    final List<TreeChange> incoming = <TreeChange>[
      for (final TreeChange c
          in base == null
              ? await added(remote)
              : await backend.diff(base, remote))
        if (_scoped(c)) c,
    ];
    // Path to planned bytes; null deletes.
    final Map<String, Uint8List?> planned = <String, Uint8List?>{};
    final List<String> unsupported = <String>[];
    final List<String> conflicts = <String>[];
    final List<String> copiesBlocked = <String>[];
    final List<({ConflictWrites writes, Uint8List occupant, Uint8List? local})>
    blockedCopies =
        <({ConflictWrites writes, Uint8List occupant, Uint8List? local})>[];
    // Conflict ID to this device's own version (side a is always local).
    final Map<String, String> localVersions = <String, String>{};

    // Conflicts the other device already recorded: a side that is this
    // device's own version means its files are the same logical conflict
    // (ADR-018, section 10), taken as they come.
    final List<ConflictRecord> incomingRecords = <ConflictRecord>[
      for (final TreeChange c in incoming)
        if (c.kind == TreeChangeKind.added &&
            conflictIdOfRecordPath(c.newPath!) != null)
          ?_tryRecord(await backend.content(c.newContent!)),
    ];
    bool recordedThere(TreeChange mine) => incomingRecords.any(
      (ConflictRecord r) => r.sides.any(
        (ConflictSide s) =>
            s.path == mine.newPath &&
            s.hash != null &&
            mine.newContent != null &&
            s.op != SideOp.deleted,
      ),
    );
    Future<void> takeRemote(TreeChange c) async {
      switch (c.kind) {
        case TreeChangeKind.added || TreeChangeKind.modified:
          planned[c.newPath!] = await backend.content(c.newContent!);
        case TreeChangeKind.deleted:
          planned[c.oldPath!] = null;
        case TreeChangeKind.renamed:
          planned[c.oldPath!] = null;
          planned[c.newPath!] = await backend.content(c.newContent!);
      }
    }

    Future<Uint8List?> bytesOf(String? id) async =>
        id == null ? null : await backend.content(id);
    SideOp opOf(TreeChange c) => switch (c.kind) {
      TreeChangeKind.added => SideOp.added,
      TreeChangeKind.modified => SideOp.modified,
      TreeChangeKind.deleted => SideOp.deleted,
      TreeChangeKind.renamed => SideOp.renamed,
    };
    Future<Version> versionOf(TreeChange c) async => (
      op: opOf(c),
      path: c.kind == TreeChangeKind.deleted ? null : c.newPath,
      bytes: await bytesOf(c.newContent),
    );

    /// Plans the files of a conflict from its versions; when its copy's name
    /// is taken by another file, nothing but its objects is written.
    Future<void> recordVersions(
      ConflictKind kind, {
      required String? basePath,
      required Uint8List? baseBytes,
      required Version a,
      required Version b,
    }) async {
      final ConflictWrites w = conflictWritesOf(
        vaultId: binding.vaultId.value,
        kind: kind,
        basePath: basePath,
        baseBytes: baseBytes,
        a: a,
        b: b,
      );
      final VersionRef? copy = w.record.copy;
      if (copy != null) {
        final Uint8List? there = await _bytesAt(storage, copy.path!);
        if (there != null && contentHash(there) != copy.hash) {
          // Never overwritten and never written under another name
          // (ADR-018, section 3): the step writes nothing and keeps a
          // blocked record with every version (owner, 2026-11-28).
          copiesBlocked.add(w.record.conflictId);
          blockedCopies.add((writes: w, occupant: there, local: a.bytes));
          return;
        }
      }
      w.objects.forEach((String hash, Uint8List bytes) {
        planned[objectPathOf(hash)] = bytes;
      });
      if (copy != null) {
        planned[copy.path!] = w.copyBytes;
      }
      planned[recordPathOf(w.record.conflictId)] = w.record.encode();
      planned[w.record.placed.path!] = w.placedBytes;
      for (final String gone in w.deletions) {
        planned[gone] = null;
      }
      conflicts.add(w.record.conflictId);
      // Empty when this device's side was the deletion.
      localVersions[w.record.conflictId] = a.bytes == null
          ? ''
          : contentHash(a.bytes!);
    }

    /// Plans the files of a conflict detected between two changes.
    Future<void> recordConflict(
      ConflictKind kind, {
      required String? basePath,
      required String? baseContent,
      required TreeChange mine,
      required TreeChange theirs,
    }) async => recordVersions(
      kind,
      basePath: basePath,
      baseBytes: await bytesOf(baseContent),
      a: await versionOf(mine),
      b: await versionOf(theirs),
    );

    final Set<TreeChange> handled = <TreeChange>{};

    // Two devices that resolved one conflict differently (ADR-018, section
    // 7): their files diverged, so each file the two outcomes disagree on
    // is a new conflict, never one side's choice silently over the other's.
    final Set<String> disputed = await _disputedPaths(
      backend,
      outgoing: outgoing,
      incoming: incoming,
    );
    if (disputed.isNotEmpty) {
      final Map<String, String> baseFiles = base == null
          ? const <String, String>{}
          : await _contentsOf(backend, base);
      final Map<String, String> localFiles = await _contentsOf(backend, local);
      final Map<String, String> remoteFiles = await _contentsOf(
        backend,
        remote,
      );
      for (final String path in disputed.toList()..sort()) {
        final String? b0 = baseFiles[path];
        final String? l = localFiles[path];
        final String? r = remoteFiles[path];
        if (l == r) {
          continue;
        }
        SideOp op(String? now) => now == null
            ? SideOp.deleted
            : b0 == null
            ? SideOp.added
            : now == b0
            ? SideOp.unchanged
            : SideOp.modified;
        await recordVersions(
          l == null || r == null
              ? ConflictKind.deleteVsEdit
              : b0 == null
              ? ConflictKind.addVsAdd
              : ConflictKind.bothModified,
          basePath: b0 == null ? null : path,
          baseBytes: await bytesOf(b0),
          a: (
            op: op(l),
            path: l == null ? null : path,
            bytes: await bytesOf(l),
          ),
          b: (
            op: op(r),
            path: r == null ? null : path,
            bytes: await bytesOf(r),
          ),
        );
      }
      for (final TreeChange mine in outgoing) {
        if (<String?>[mine.oldPath, mine.newPath].any(disputed.contains)) {
          handled.add(mine);
        }
      }
    }

    for (final TreeChange c in incoming) {
      if (<String?>[c.oldPath, c.newPath].any(disputed.contains)) {
        continue; // Planned above, as a new conflict.
      }
      final List<TreeChange> clashes = <TreeChange>{
        for (final String path in <String?>[c.oldPath, c.newPath].nonNulls)
          ?localByPath[path],
      }.toList();
      if (clashes.isEmpty) {
        await takeRemote(c);
        continue;
      }
      final TreeChange mine = clashes.first;
      if (clashes.length > 1 || !handled.add(mine)) {
        unsupported.add(c.newPath ?? c.oldPath!);
        continue;
      }
      if (_sameOutcome(c, mine)) {
        continue; // Both made the same change: nothing to write.
      }
      if (recordedThere(mine)) {
        await takeRemote(c);
        continue;
      }
      final TreeChangeKind lk = mine.kind;
      final TreeChangeKind rk = c.kind;
      if (lk == TreeChangeKind.modified &&
          rk == TreeChangeKind.modified &&
          c.newPath == mine.newPath) {
        final MergeResult merged = threeWayMerge(
          MergeInput(
            path: c.newPath!,
            base: await backend.content(c.oldContent!),
            local: await backend.content(mine.newContent!),
            remote: await backend.content(c.newContent!),
          ),
          frontMatter: frontMatter,
        );
        if (merged is CleanMerge) {
          planned[c.newPath!] = merged.bytes;
        } else {
          await recordConflict(
            ConflictKind.bothModified,
            basePath: c.oldPath,
            baseContent: c.oldContent,
            mine: mine,
            theirs: c,
          );
        }
      } else if (lk == TreeChangeKind.added &&
          rk == TreeChangeKind.added &&
          c.newPath == mine.newPath) {
        await recordConflict(
          noBase ? ConflictKind.noBase : ConflictKind.addVsAdd,
          basePath: null,
          baseContent: null,
          mine: mine,
          theirs: c,
        );
      } else if ((lk == TreeChangeKind.deleted) !=
              (rk == TreeChangeKind.deleted) &&
          mine.oldPath == c.oldPath) {
        // Delete vs. edit, either way: always a conflict (owner,
        // 2026-11-21); the edit stays, the deletion is only recorded.
        await recordConflict(
          ConflictKind.deleteVsEdit,
          basePath: c.oldPath,
          baseContent: c.oldContent ?? mine.oldContent,
          mine: mine,
          theirs: c,
        );
      } else if ((lk == TreeChangeKind.renamed) !=
              (rk == TreeChangeKind.renamed) &&
          (lk == TreeChangeKind.modified || rk == TreeChangeKind.modified) &&
          mine.oldPath == c.oldPath) {
        final TreeChange renamer = lk == TreeChangeKind.renamed ? mine : c;
        final TreeChange editor = lk == TreeChangeKind.renamed ? c : mine;
        if (renamer.oldContent == renamer.newContent) {
          // A certain rename: the edit applies at the new name.
          planned[renamer.newPath!] = await backend.content(editor.newContent!);
          planned[renamer.oldPath!] = null;
        } else {
          await recordConflict(
            ConflictKind.renameVsEdit,
            basePath: c.oldPath,
            baseContent: c.oldContent,
            mine: mine,
            theirs: c,
          );
        }
      } else if (lk == TreeChangeKind.renamed &&
          rk == TreeChangeKind.renamed &&
          mine.oldPath == c.oldPath) {
        if (mine.newPath == c.newPath) {
          // Both renamed to one name with different contents: their edits
          // merge there, from the base.
          final MergeResult merged = threeWayMerge(
            MergeInput(
              path: c.newPath!,
              base: await backend.content(c.oldContent!),
              local: await backend.content(mine.newContent!),
              remote: await backend.content(c.newContent!),
            ),
            frontMatter: frontMatter,
          );
          if (merged is CleanMerge) {
            planned[c.newPath!] = merged.bytes;
          } else {
            await recordConflict(
              ConflictKind.bothModified,
              basePath: c.oldPath,
              baseContent: c.oldContent,
              mine: mine,
              theirs: c,
            );
          }
        } else {
          await recordConflict(
            ConflictKind.renameVsRename,
            basePath: c.oldPath,
            baseContent: c.oldContent,
            mine: mine,
            theirs: c,
          );
        }
      } else {
        unsupported.add(c.newPath ?? c.oldPath!);
      }
    }
    if (blockedCopies.isNotEmpty) {
      return _blockForCopyName(binding, local, remote, blockedCopies);
    }
    if (unsupported.isNotEmpty) {
      return SyncNotStarted(
        SyncStopReason.changedOnBothSides,
        unsupported..sort(),
      );
    }
    // A note already as planned on disk needs no write.
    for (final String path in planned.keys.toList()) {
      final Uint8List? bytes = planned[path];
      final Uint8List? now = await _bytesAt(storage, path);
      if (bytes != null && now != null && _same(bytes, now)) {
        planned.remove(path);
      }
    }
    if (planned.isEmpty) {
      // Nothing to write, but the histories must still join: otherwise the
      // remote never accepts this device's revisions again (both devices
      // made the same change, or reconnect found the same files).
      if (!await _join(
        binding,
        backend,
        local: local,
        remote: remote,
        base: base,
      )) {
        return const SyncInconsistent('the target moved during the step');
      }
      return null;
    }
    final List<TreeFile> localFiles = await backend.filesOf(local);
    final List<String> plannedDeletions = <String>[
      for (final MapEntry<String, Uint8List?> e in planned.entries)
        if (e.value == null) e.key,
    ];
    MassDeletion? guard = massDeletionOf(
      tracked: localFiles.map((TreeFile f) => f.path),
      deleted: plannedDeletions,
    );
    if (guard != null) {
      // Only when the guard would stop: renames lose nothing (F8).
      final Set<String> known = <String>{
        for (final TreeFile f in localFiles) f.path,
      };
      guard = massDeletionOf(
        tracked: known,
        deleted: plannedDeletions,
        moved: await _renames(backend, localFiles, plannedDeletions, <String>[
          for (final MapEntry<String, Uint8List?> e in planned.entries)
            if (e.value != null && !known.contains(e.key)) e.key,
        ], (String path) async => planned[path]),
      );
    }
    if (guard != null && !massDeletionConfirmed) {
      return SyncNeedsConfirmation(guard);
    }

    // 5. Prepare: versions, then the record.
    final _Versions versions = <String, Uint8List>{};
    String? keep(Uint8List? bytes) {
      if (bytes == null) {
        return null;
      }
      final String hash = sha256.convert(bytes).toString();
      versions[hash] = bytes;
      return hash;
    }

    final List<TouchedPath> touched = <TouchedPath>[];
    for (final String path in _writeOrder(planned.keys)) {
      touched.add(
        TouchedPath(
          path,
          original: keep(await _bytesAt(storage, path)),
          planned: keep(planned[path]),
        ),
      );
    }
    final SyncRecord record = SyncRecord(
      kind: RecordKind.sync,
      stepId: _newStepId(),
      bindingId: binding.bindingId,
      vaultId: binding.vaultId.value,
      target: binding.target,
      start: local.id,
      remote: remote.id,
      touched: touched,
      offersBefore: await hooks.pendingOffers(),
      state: RecordState.prepared,
      copiesBlocked: copiesBlocked,
      localVersions: localVersions,
    );
    await records.save(record, versions: versions);
    fail('prepared');

    // 6. Apply, in one exclusive step.
    final Object? applied = await _apply(record, checkOriginals: true);
    if (applied is SyncOutcome) {
      await records.delete(binding.bindingId);
      return applied;
    }
    return _finish(record.withState(RecordState.applied), backend);
  }

  static const String _joinAnchor = 'join';

  /// Moves the target onto a revision that has the remote's as an ancestor,
  /// when integration wrote nothing: the remote's revision itself when this
  /// device has nothing of its own, else a result with both parents and
  /// this device's files. Writes nothing to the vault, so it needs no
  /// record: a crash before the compare-and-swap leaves the target as it
  /// was, and the next step joins again. False when the target moved.
  Future<bool> _join(
    SyncBinding binding,
    SyncBackend backend, {
    required Revision local,
    required Revision remote,
    required Revision? base,
  }) async {
    final Revision joined;
    if (base == local) {
      await backend.discardPrepared(const <String>{}, remote);
      joined = remote;
    } else {
      joined = await backend.prepareResult(
        paths: const <String>{},
        parents: <Revision>[local, remote],
        anchor: _joinAnchor,
        message: CommitMessages.sync,
      );
    }
    final bool moved = await backend.advance(
      binding.target,
      expected: local,
      next: joined,
    );
    await backend.dropAnchor(_joinAnchor);
    return moved;
  }

  /// Stops the step before any write because a copy's name is taken, and
  /// keeps a blocked record that holds every version of each such
  /// conflict, the base and the file at the copy's name included, so that
  /// nothing depends on objects no record names. Every later step reports
  /// it until the user frees the name and retries.
  Future<SyncOutcome> _blockForCopyName(
    SyncBinding binding,
    Revision local,
    Revision remote,
    List<({ConflictWrites writes, Uint8List occupant, Uint8List? local})>
    blocked,
  ) async {
    final _Versions versions = <String, Uint8List>{};
    String? keep(Uint8List? bytes) {
      if (bytes == null) {
        return null;
      }
      final String hash = sha256.convert(bytes).toString();
      versions[hash] = bytes;
      return hash;
    }

    final List<TouchedPath> touched = <TouchedPath>[];
    final List<String> paths = <String>[];
    for (final (:writes, :occupant, local: _) in blocked) {
      for (final MapEntry<String, Uint8List> o in writes.objects.entries) {
        keep(o.value); // The base and both versions, by hash.
      }
      final String placed = writes.record.placed.path!;
      final String copy = writes.record.copy!.path!;
      touched
        ..add(
          TouchedPath(
            placed,
            original: keep(await _bytesAt(storage, placed)),
            planned: keep(writes.placedBytes),
          ),
        )
        ..add(
          TouchedPath(
            copy,
            original: keep(occupant),
            planned: keep(writes.copyBytes),
          ),
        );
      paths.add(copy);
    }
    final SyncRecord record = SyncRecord(
      kind: RecordKind.sync,
      stepId: _newStepId(),
      bindingId: binding.bindingId,
      vaultId: binding.vaultId.value,
      target: binding.target,
      start: local.id,
      remote: remote.id,
      touched: touched,
      offersBefore: const <String, String>{},
      state: RecordState.blocked,
      blockedPaths: paths,
      copiesBlocked: <String>[
        for (final b in blocked) b.writes.record.conflictId,
      ],
    );
    await records.save(record, versions: versions);
    return SyncBlocked(paths, reason: BlockReason.copyNameTaken);
  }

  /// Whether two changes leave the same state: both deleted the path, or
  /// both ended at one path with the same content from the same path.
  static bool _sameOutcome(TreeChange a, TreeChange b) =>
      (a.kind == TreeChangeKind.deleted &&
          b.kind == TreeChangeKind.deleted &&
          a.oldPath == b.oldPath) ||
      (a.kind != TreeChangeKind.deleted &&
          b.kind != TreeChangeKind.deleted &&
          a.newPath == b.newPath &&
          a.newContent == b.newContent &&
          a.oldPath == b.oldPath);

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }

  /// The files that both sides' resolution events for one conflict leave
  /// differently: each side added an event for the same conflict, and the
  /// files they kept differ.
  static Future<Set<String>> _disputedPaths(
    SyncBackend backend, {
    required List<TreeChange> outgoing,
    required List<TreeChange> incoming,
  }) async {
    Future<Map<String, ResolutionEvent>> eventsIn(
      List<TreeChange> changes,
    ) async => <String, ResolutionEvent>{
      for (final TreeChange c in changes)
        if (c.kind == TreeChangeKind.added &&
            c.newPath!.startsWith('$conflictsFolder/resolutions/'))
          if (_tryEvent(await backend.content(c.newContent!))
              case final ResolutionEvent e)
            e.conflictId: e,
    };
    final Map<String, ResolutionEvent> mine = await eventsIn(outgoing);
    if (mine.isEmpty) {
      return const <String>{};
    }
    final Map<String, ResolutionEvent> theirs = await eventsIn(incoming);
    final Set<String> disputed = <String>{};
    for (final MapEntry<String, ResolutionEvent> e in mine.entries) {
      final ResolutionEvent? other = theirs[e.key];
      if (other == null) {
        continue;
      }
      Set<String> kept(ResolutionEvent x) => <String>{
        for (final FileRef f in x.kept) '${f.path}\u0000${f.hash}',
      };
      if (kept(e.value).length == kept(other).length &&
          kept(e.value).containsAll(kept(other))) {
        continue; // The same outcome: both events are kept, nothing more.
      }
      disputed.addAll(<String>{
        for (final FileRef f in <FileRef>[
          ...e.value.kept,
          ...e.value.removed,
          ...other.kept,
          ...other.removed,
        ])
          f.path,
      });
    }
    return disputed;
  }

  /// Every file of [revision], path to content ID.
  static Future<Map<String, String>> _contentsOf(
    SyncBackend backend,
    Revision revision,
  ) async => <String, String>{
    for (final TreeFile f in await backend.filesOf(revision)) f.path: f.content,
  };

  static ResolutionEvent? _tryEvent(Uint8List bytes) {
    try {
      return ResolutionEvent.decode(bytes);
    } on Object {
      return null;
    }
  }

  static ConflictRecord? _tryRecord(Uint8List bytes) {
    try {
      return ConflictRecord.decode(bytes);
    } on Object {
      return null; // Not a record this Plumo can read: an ordinary file.
    }
  }

  static bool _scoped(TreeChange c) =>
      (c.oldPath == null || isSyncedPath(c.oldPath!)) &&
      (c.newPath == null || isSyncedPath(c.newPath!));

  /// ADR-018's order: conflict objects, records, resolution events, the
  /// rest of `.plumo/`, then copies, then the other notes.
  static List<String> _writeOrder(Iterable<String> paths) {
    int rank(String p) => p.startsWith('.plumo/conflicts/objects/')
        ? 0
        : p.startsWith('.plumo/conflicts/resolutions/')
        ? 2
        : p.startsWith('.plumo/conflicts/')
        ? 1
        : p.startsWith('.plumo/')
        ? 3
        : looksLikeCopy(p)
        ? 4
        : 5;
    return paths.toList()..sort((String a, String b) {
      final int r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.compareTo(b);
    });
  }

  static Future<Uint8List?> _bytesAt(VaultStorage s, String path) async {
    final VaultPath vp = VaultPath.parse(path);
    final VaultEntry? e = await s.stat(vp);
    if (e == null) {
      return null;
    }
    if (e.isDirectory) {
      throw StateError('$path is a folder');
    }
    return s.readBytes(vp);
  }

  static Future<String?> _hashAt(VaultStorage s, String path) async {
    final Uint8List? bytes = await _bytesAt(s, path);
    return bytes == null ? null : sha256.convert(bytes).toString();
  }

  Future<void> _ensureFolder(VaultStorage s, VaultPath folder) async {
    if (folder.isRoot || await s.stat(folder) != null) {
      return;
    }
    await _ensureFolder(s, folder.parent);
    await s.createDirectory(folder);
  }

  /// Writes every touched path's planned state in one exclusive step,
  /// after the journal check. With [checkOriginals], every path must still
  /// hold its original bytes, or nothing is written. Paths already planned
  /// are skipped, so this is safe to repeat. Returns a [SyncOutcome] to
  /// stop with, or null.
  Future<SyncOutcome?> _apply(SyncRecord r, {required bool checkOriginals}) {
    return storage.barrier<SyncOutcome?>((VaultStorage s) async {
      final String? blocked = await hooks.blocker();
      if (blocked != null) {
        return SyncWaiting(blocked);
      }
      if (checkOriginals) {
        for (final TouchedPath t in r.touched) {
          if (await _hashAt(s, t.path) != t.original) {
            return SyncNotStarted(SyncStopReason.changedMeanwhile, t.path);
          }
        }
      }
      int n = 0;
      final List<String> written = <String>[];
      for (final TouchedPath t in r.touched) {
        if (await _hashAt(s, t.path) == t.planned) {
          continue;
        }
        written.add(t.path);
        final VaultPath vp = VaultPath.parse(t.path);
        if (t.planned == null) {
          await s.delete(vp);
        } else {
          await _ensureFolder(s, vp.parent);
          await s.writeBytes(
            vp,
            await records.version(r.bindingId, t.planned!),
          );
        }
        fail('applying:${n++}');
      }
      if (written.isNotEmpty) {
        await hooks.filesChanged(written);
      }
      return null;
    });
  }

  /// From `applied` on: the result, the advance, the report, done.
  Future<Object?> _finish(
    SyncRecord applied,
    SyncBackend backend, {
    bool afterInterruption = false,
  }) async {
    SyncRecord r = applied;
    if (r.state == RecordState.applied) {
      await records.save(r);
      fail('applied');
      // 7. The result, in a second exclusive step.
      final Object outcome = await storage.barrier<Object>((
        VaultStorage s,
      ) async {
        final String? blocked = await hooks.blocker();
        if (blocked != null) {
          return SyncWaiting(blocked);
        }
        for (final TouchedPath t in r.touched) {
          if (await _hashAt(s, t.path) != t.planned) {
            return _Changed(t.path);
          }
        }
        final Revision start = _rev(r.start);
        final Set<String> paths = <String>{
          for (final TouchedPath t in r.touched) t.path,
        };
        if (r.remote == null) {
          // A resolution: one parent (doc 18, "Conflict resolution as a
          // record").
          return backend.prepareResult(
            paths: paths,
            parents: <Revision>[start],
            anchor: r.anchor,
            message: _messageOf(r),
          );
        }
        final Revision remote = _rev(r.remote!);
        if (await backend.mergeBase(start, remote) == start) {
          // A fast-forward: the result is the remote's revision itself.
          await backend.discardPrepared(paths, remote);
          return remote;
        }
        return backend.prepareResult(
          paths: paths,
          parents: <Revision>[start, remote],
          anchor: r.anchor,
          message: CommitMessages.sync,
        );
      });
      switch (outcome) {
        case final SyncWaiting w:
          return w;
        case _Changed():
          return _block(r, backend);
      }
      fail('result created');
      r = r.withState(RecordState.committed, result: (outcome as Revision).id);
      await records.save(r);
      fail('committed');
    }
    // 8. Advance by compare-and-swap.
    final Revision? at = await backend.revisionOf(r.target);
    if (at?.id != r.result) {
      if (at?.id != r.start ||
          !await backend.advance(
            r.target,
            expected: _rev(r.start),
            next: _rev(r.result!),
          )) {
        return SyncInconsistent(
          'the target is at ${at?.id}, not the step\'s start or result',
        );
      }
    }
    fail('advanced');
    return _close(r, backend, afterInterruption: afterInterruption);
  }

  /// 9–10. Recount offers, save the report, remove the record. Safe to
  /// repeat: the report is derived from the record and the current files.
  Future<SyncReport> _close(
    SyncRecord r,
    SyncBackend backend, {
    required bool afterInterruption,
  }) async {
    final Map<String, String> after = await hooks.recountOffers();
    final SyncReport report = SyncReport(
      stepId: r.stepId,
      added: <String>[
        for (final TouchedPath t in r.touched)
          if (t.original == null) t.path,
      ],
      changed: <String>[
        for (final TouchedPath t in r.touched)
          if (t.original != null && t.planned != null) t.path,
      ],
      deleted: <String>[
        for (final TouchedPath t in r.touched)
          if (t.planned == null) t.path,
      ],
      offers: <String, String>{
        for (final MapEntry<String, String> b in r.offersBefore.entries)
          b.key: after.containsKey(b.key)
              ? 'pending: ${after[b.key]}'
              : 'no longer offered, no broken links left',
        for (final MapEntry<String, String> a in after.entries)
          if (!r.offersBefore.containsKey(a.key)) a.key: 'new: ${a.value}',
      },
      conflicts: <String>[
        for (final TouchedPath t in r.touched)
          if (t.original == null && conflictIdOfRecordPath(t.path) != null)
            conflictIdOfRecordPath(t.path)!,
      ],
      copiesBlocked: r.copiesBlocked,
      localVersions: r.localVersions,
      completedAfterInterruption: afterInterruption,
    );
    await records.saveReport(r.bindingId, report);
    fail('recounted');
    await backend.dropAnchor(r.anchor);
    await records.delete(r.bindingId);
    fail('done');
    return report;
  }

  /// Roll back sync's own writes, leave every other change alone, reset
  /// the prepared state to the start, and keep the record as blocked.
  Future<SyncOutcome> _block(SyncRecord r, SyncBackend backend) async {
    final List<String> changed = <String>[];
    final List<String> restored = <String>[];
    await storage.barrier<void>((VaultStorage s) async {
      for (final TouchedPath t in r.touched) {
        final String? now = await _hashAt(s, t.path);
        if (now == t.original) {
          continue;
        }
        if (now != t.planned) {
          changed.add(t.path); // Another program's change: left alone.
          continue;
        }
        final VaultPath vp = VaultPath.parse(t.path);
        if (t.original == null) {
          await s.delete(vp);
        } else {
          await _ensureFolder(s, vp.parent);
          await s.writeBytes(
            vp,
            await records.version(r.bindingId, t.original!),
          );
        }
        restored.add(t.path);
      }
      if (restored.isNotEmpty) {
        await hooks.filesChanged(restored);
      }
    });
    await backend.discardPrepared(<String>{
      for (final TouchedPath t in r.touched) t.path,
    }, _rev(r.start));
    await backend.dropAnchor(r.anchor);
    await records.save(r.withState(RecordState.blocked, blockedPaths: changed));
    return SyncBlocked(changed);
  }

  static String _messageOf(SyncRecord r) {
    for (final TouchedPath t in r.touched) {
      final RegExpMatch? m = RegExp(
        r'^\.plumo/conflicts/resolutions/([0-9a-f]{64})-',
      ).firstMatch(t.path);
      if (m != null) {
        return CommitMessages.resolveConflict(m.group(1)!);
      }
    }
    return CommitMessages.sync;
  }

  // -------------------------------------------------------------------------
  // Resolution
  // -------------------------------------------------------------------------

  /// Resolves [conflictId] as the user chose (ADR-018, section 7): the
  /// conflict's files end as [outcome] (path to bytes, null to delete; a
  /// conflict file not named stays as it is), everything it removes or
  /// overwrites becomes an object first, and an immutable event records
  /// [choice]. All of it is one revision under a record of kind
  /// resolution, published by the next sync. [now] is the event's time.
  Future<SyncOutcome> resolve(
    SyncBinding binding, {
    required String conflictId,
    required ResolutionChoice choice,
    required Map<String, Uint8List?> outcome,
    DateTime? now,
  }) async {
    final BindingReadiness ready = await safety.readiness(binding);
    if (ready is! BindingReady) {
      return SyncNotStarted(SyncStopReason.notReady, ready);
    }
    switch (await records.load(binding.bindingId)) {
      case RecordUnreadable(:final String reason):
        return SyncRecoveryFailed(reason);
      case RecordFound():
        final SyncOutcome recovered = await recover(binding);
        if (recovered is! RecoveryCompleted) {
          return recovered;
        }
      case NoRecord():
        break;
    }
    final String? blocked = await hooks.blocker();
    if (blocked != null) {
      return SyncWaiting(blocked);
    }
    await hooks.saveOpenNotes();

    final ConflictState state = await readConflictState(storage);
    final ConflictRecord? record = <ConflictRecord?>[
      for (final ConflictRecord r in state.records)
        if (r.conflictId == conflictId) r,
    ].firstOrNull;
    if (record == null) {
      throw StateError('no conflict $conflictId in this vault');
    }
    if (state.resolved.contains(conflictId)) {
      throw StateError('conflict $conflictId is already resolved');
    }

    final SyncBackend backend = await backends.open(binding);
    try {
      // This device's own changes first, so the resolution's start is
      // the vault as it is.
      final SyncOutcome? local = await _recordLocal(binding, backend, false);
      if (local != null) {
        return local;
      }
      final Revision start = (await backend.revisionOf(binding.target))!;

      final Map<String, Uint8List?> planned = <String, Uint8List?>{};
      final List<FileRef> kept = <FileRef>[];
      final List<FileRef> removed = <FileRef>[];
      final Set<String> files = <String>{
        ?record.placed.path,
        ?record.copy?.path,
        ...outcome.keys,
      };
      for (final String path in files) {
        final Uint8List? now = await _bytesAt(storage, path);
        final Uint8List? next = outcome.containsKey(path) ? outcome[path] : now;
        if (now != null && (next == null || !_same(now, next))) {
          final String hash = contentHash(now);
          removed.add((path: path, hash: hash));
          planned[objectPathOf(hash)] = now; // Kept as an object first.
        }
        if (next != null) {
          kept.add((path: path, hash: contentHash(next)));
        }
        if (outcome.containsKey(path)) {
          planned[path] = next;
        }
      }
      final ResolutionEvent event = ResolutionEvent(
        conflictId: conflictId,
        choice: choice,
        kept: kept..sort((FileRef a, FileRef b) => a.path.compareTo(b.path)),
        removed: removed
          ..sort((FileRef a, FileRef b) => a.path.compareTo(b.path)),
        resolvedAt: (now ?? DateTime.now()).toUtc(),
      );
      final Uint8List eventBytes = event.encode();
      planned[resolutionPathOf(conflictId, eventBytes)] = eventBytes;
      // An object already there with its bytes needs no write.
      for (final String path in planned.keys.toList()) {
        final Uint8List? bytes = planned[path];
        final Uint8List? there = await _bytesAt(storage, path);
        if (bytes != null && there != null && _same(bytes, there)) {
          planned.remove(path);
        }
      }

      final _Versions versions = <String, Uint8List>{};
      String? keep(Uint8List? bytes) {
        if (bytes == null) {
          return null;
        }
        final String hash = sha256.convert(bytes).toString();
        versions[hash] = bytes;
        return hash;
      }

      final List<TouchedPath> touched = <TouchedPath>[
        for (final String path in _writeOrder(planned.keys))
          TouchedPath(
            path,
            original: keep(await _bytesAt(storage, path)),
            planned: keep(planned[path]),
          ),
      ];
      final SyncRecord r = SyncRecord(
        kind: RecordKind.resolution,
        stepId: _newStepId(),
        bindingId: binding.bindingId,
        vaultId: binding.vaultId.value,
        target: binding.target,
        start: start.id,
        remote: null,
        touched: touched,
        offersBefore: await hooks.pendingOffers(),
        state: RecordState.prepared,
      );
      await records.save(r, versions: versions);
      fail('prepared');
      final SyncOutcome? applied = await _apply(r, checkOriginals: true);
      if (applied != null) {
        await records.delete(binding.bindingId);
        return applied;
      }
      final Object? finished = await _finish(
        r.withState(RecordState.applied),
        backend,
      );
      return finished is SyncReport
          ? SyncDone(report: finished)
          : finished! as SyncOutcome;
    } finally {
      await backend.close();
    }
  }

  // -------------------------------------------------------------------------
  // Reconnect without history
  // -------------------------------------------------------------------------

  static const String _reconnectAnchor = 'reconnect';

  /// Reconnect sync without history (ADR-015, section 4), for a binding
  /// whose history was reset, replaced, lost, or set aside:
  /// 1. whatever history there is is set aside, never deleted, and a new
  ///    one is created; only the vault's target is fetched;
  /// 2. this device's files are recorded as they are, as a revision with
  ///    no parent, without touching any note;
  /// 3. they are integrated with the remote's with no base (ADR-006): the
  ///    same files need nothing, differing files become `noBase`
  ///    conflicts that keep both versions, and files on one side only are
  ///    kept for now and listed, because without the lost base a deletion
  ///    here and an addition there look the same;
  /// 4. nothing is published until the user has kept or removed each
  ///    listed file ([finishReconnect]); the binding holds the list.
  /// The same record, recovery, and exclusive steps as a sync apply.
  Future<SyncOutcome> reconnect(
    SyncBinding binding, {
    TransferCancellation? cancellation,
  }) async {
    final BindingReadiness ready = await safety.readiness(binding);
    if (ready is! BindingReady) {
      return SyncNotStarted(SyncStopReason.notReady, ready);
    }
    final String? url = binding.remoteUrl;
    if (url == null) {
      throw StateError('the binding has no remote');
    }
    if (await records.load(binding.bindingId) case RecordUnreadable(
      :final String reason,
    )) {
      return SyncRecoveryFailed(reason);
    }
    final String? early = await hooks.blocker();
    if (early != null) {
      return SyncWaiting(early);
    }

    // 1. The old history, kept under a new name; then a new one. A record
    // of the old history cannot be finished on the new one: its versions
    // stay in the old history and in the vault, and the record goes.
    SyncBinding b = binding;
    if (b.historySetAside == null) {
      try {
        b = await safety.setAsideCorrupt(b);
      } on StateError {
        // No history on disk: it was lost.
      }
    } else {
      try {
        await backends.setAside(b); // A new history an attempt left.
      } on StateError {
        // None.
      }
    }
    if (await records.load(b.bindingId) case RecordFound()) {
      await records.delete(b.bindingId);
    }
    final SyncBinding fresh = SyncBinding(
      bindingId: b.bindingId,
      vault: b.vault,
      vaultId: b.vaultId,
      remoteUrl: url,
      hosted: b.hosted,
    );
    await hooks.saveOpenNotes();
    final SyncBackend backend = await backends.create(fresh);
    try {
      await backend.setRemote(url);
      final Revision? remote;
      final Object fetchedOrStop = await _fetchWithAccess(
        fresh,
        backend,
        fresh.target,
        cancellation,
      );
      if (fetchedOrStop is SyncOutcome) {
        return fetchedOrStop;
      }
      switch (fetchedOrStop as FetchOutcome) {
        case Fetched(remote: final Revision? r):
          remote = r;
        case FetchCancelled():
          return const SyncCancelled();
        case FetchFailed(:final TransportFailure failure):
          return SyncTransportFailed(failure);
      }

      // 2. This device's files as they are, inside one exclusive step.
      final Object recorded = await storage.barrier<Object>((_) async {
        final String? blocked = await hooks.blocker();
        if (blocked != null) {
          return SyncWaiting(blocked);
        }
        final List<String> paths = <String>[
          for (final WorkingChange c in await backend.changes())
            if (c.kind != WorkingChangeKind.deleted && isSyncedPath(c.path))
              c.path,
        ]..sort();
        await backend.stageInBatches(paths);
        return backend.prepareResult(
          paths: const <String>{},
          parents: const <Revision>[],
          anchor: _reconnectAnchor,
          message:
              CommitMessages.enableSync, // The first commit of a new history.
        );
      });
      if (recorded is SyncWaiting) {
        return recorded;
      }
      final Revision snapshot = recorded as Revision;
      if (!await backend.advance(
        fresh.target,
        expected: null,
        next: snapshot,
      )) {
        throw StateError('the new history already had a target');
      }
      await backend.dropAnchor(_reconnectAnchor);
      SyncBinding saved = fresh.copyWith(firstRevision: snapshot.id);
      await bindings.save(saved);
      if (remote == null) {
        // The remote has nothing: this device's files are the history.
        return SyncDone(
          push: await _publish(saved, backend, null, cancellation),
        );
      }

      // 3. Integration with no base.
      final Set<String> here = <String>{
        for (final TreeFile f in await backend.filesOf(snapshot))
          if (isSyncedPath(f.path)) f.path,
      };
      final Set<String> there = <String>{
        for (final TreeFile f in await backend.filesOf(remote))
          if (isSyncedPath(f.path)) f.path,
      };
      final List<String> review = <String>[
        for (final String p in here.union(there))
          if (here.contains(p) != there.contains(p) && !p.startsWith('.plumo/'))
            p,
      ]..sort();
      final Object? integrated = await _integrate(
        saved,
        backend,
        remote,
        false,
        noBase: true,
      );
      if (integrated is SyncOutcome) {
        return integrated;
      }

      // 4. Held for the user's review. The remote's revision is now an
      // ancestor of the target, and it is what the remote has.
      saved = (await _bindingOf(saved)) ?? saved;
      saved = saved.copyWith(lastPushed: remote.id, reconnectReview: review);
      await bindings.save(saved);
      return SyncReconnected(integrated as SyncReport?, review);
    } finally {
      await backend.close();
    }
  }

  /// Ends the review after reconnect (ADR-015, section 4): removes the
  /// listed files in [remove], which the user chose, keeps the rest, and
  /// lets the next sync publish. A path not in the review is refused.
  Future<void> finishReconnect(
    SyncBinding binding, {
    required Set<String> remove,
  }) async {
    final List<String>? review = binding.reconnectReview;
    if (review == null) {
      throw StateError('no reconnect review is pending');
    }
    if (!review.toSet().containsAll(remove)) {
      throw ArgumentError.value(remove, 'remove', 'not in the review');
    }
    await storage.barrier((VaultStorage s) async {
      for (final String path in remove.toList()..sort()) {
        final VaultPath p = VaultPath.parse(path);
        if (await s.stat(p) != null) {
          await s.delete(p);
        }
      }
    });
    if (remove.isNotEmpty) {
      await hooks.filesChanged(remove.toList()..sort());
    }
    await bindings.save(binding.copyWith(clearReconnectReview: true));
  }

  // -------------------------------------------------------------------------
  // Publishing
  // -------------------------------------------------------------------------

  /// Whether this device holds changes the remote may not have:
  /// "committed locally, not yet synced". True after a push whose outcome
  /// is uncertain, until a later sync settles it.
  /// Check now (owner, 2026-11-29): compares this device's files with
  /// the last revision, and fetches the remote's revision to compare with
  /// it. Never pushes, merges, records, settles an uncertain push, or
  /// writes to the vault; the same gates as a sync come first.
  Future<SyncOutcome> check(
    SyncBinding binding, {
    TransferCancellation? cancellation,
  }) async {
    final BindingReadiness ready = await safety.readiness(binding);
    if (ready is! BindingReady) {
      return SyncNotStarted(SyncStopReason.notReady, ready);
    }
    if (binding.historySetAside != null) {
      return const SyncNotStarted(SyncStopReason.historyNotIntact);
    }
    final HistoryState history = await safety.history(binding);
    if (history is! HistoryIntact) {
      return SyncNotStarted(SyncStopReason.historyNotIntact, history);
    }
    final SyncBackend backend = await backends.open(binding);
    try {
      final Revision? tip = await backend.revisionOf(binding.target);
      if (tip == null) {
        return const SyncNotStarted(SyncStopReason.noHistory);
      }
      final bool local = (await backend.changes()).any(
        (WorkingChange c) => isSyncedPath(c.path),
      );
      final Object fetchedOrStop = await _fetchWithAccess(
        binding,
        backend,
        binding.target,
        cancellation,
      );
      if (fetchedOrStop is SyncOutcome) {
        return fetchedOrStop;
      }
      final Revision? remote;
      switch (fetchedOrStop as FetchOutcome) {
        case Fetched(remote: final Revision? r):
          remote = r;
        case FetchCancelled():
          return const SyncCancelled();
        case FetchFailed(:final TransportFailure failure):
          return SyncTransportFailed(failure);
      }
      final bool unpublished =
          binding.uncertainPush != null || tip.id != binding.lastPushed;
      bool incoming = false;
      if (remote != null && remote.id != tip.id) {
        // The remote is ahead or apart unless it is an ancestor of this
        // device's tip.
        incoming = (await backend.mergeBase(tip, remote))?.id != remote.id;
      }
      return SyncChecked(
        localChanges: local,
        unpublished: unpublished,
        incoming: incoming,
        remoteMissing: remote == null && binding.lastPushed != null,
      );
    } finally {
      await backend.close();
    }
  }

  /// Whether a synced path on disk differs from the binding's last
  /// revision: changes made here, by Plumo or another editor, that no sync
  /// has recorded yet (F3, owner, 2026-11-29). Reads only.
  Future<bool> hasLocalChanges(SyncBinding binding) async {
    if (await safety.readiness(binding) is! BindingReady ||
        await safety.history(binding) is! HistoryIntact) {
      return false;
    }
    final SyncBackend backend = await backends.open(binding);
    try {
      if (await backend.revisionOf(binding.target) == null) {
        return false;
      }
      return (await backend.changes()).any(
        (WorkingChange c) => isSyncedPath(c.path),
      );
    } finally {
      await backend.close();
    }
  }

  Future<bool> hasUnpublished(SyncBinding binding) async {
    if (binding.uncertainPush != null) {
      return true;
    }
    // The identity check runs before every Git call (ADR-015); a binding
    // that is not ready is shown as such, not as unsynced.
    if (await safety.readiness(binding) is! BindingReady ||
        await safety.history(binding) is! HistoryIntact) {
      return false;
    }
    final SyncBackend backend = await backends.open(binding);
    try {
      final Revision? tip = await backend.revisionOf(binding.target);
      return tip != null && tip.id != binding.lastPushed;
    } finally {
      await backend.close();
    }
  }

  /// A fetch with credentials prepared for it. When the remote refuses
  /// them, they are prepared again by force (a refresh) and the fetch runs
  /// once more (ADR-017, section 4). A [SyncOutcome] when the remote
  /// cannot be reached; otherwise the [FetchOutcome].
  Future<Object> _fetchWithAccess(
    SyncBinding binding,
    SyncBackend backend,
    String target,
    TransferCancellation? cancellation,
  ) async {
    for (int attempt = 0; ; attempt++) {
      final RemoteAccessState ready = await access.prepare(
        binding,
        force: attempt > 0,
      );
      if (ready is RemoteAccessBlocked) {
        return SyncNotStarted(SyncStopReason.remoteAccess, ready);
      }
      final FetchOutcome fetched = await backend.fetch(
        target,
        cancellation: cancellation,
        credentials: (ready as RemoteAccessReady).credentials,
      );
      if (attempt == 0 &&
          fetched is FetchFailed &&
          fetched.failure.kind == TransportFailureKind.authentication) {
        continue;
      }
      if (fetched is FetchFailed &&
          (fetched.failure.kind == TransportFailureKind.authentication ||
              fetched.failure.kind == TransportFailureKind.notFound)) {
        return SyncTransportFailed(
          fetched.failure,
          diagnosis: await access.diagnose(binding, fetched.failure),
        );
      }
      return fetched;
    }
  }

  /// Sends the target when the remote does not have it yet. A refusal is
  /// returned for a new step; an uncertain outcome is recorded first.
  Future<PushOutcome?> _publish(
    SyncBinding binding,
    SyncBackend backend,
    Revision? remote,
    TransferCancellation? cancellation,
  ) async {
    final Revision tip = (await backend.revisionOf(binding.target))!;
    if (remote == tip) {
      if (binding.lastPushed != tip.id) {
        await bindings.save(binding.copyWith(lastPushed: tip.id));
      }
      return null;
    }
    final RemoteAccessState ready = await access.prepare(binding);
    if (ready is RemoteAccessBlocked) {
      // Nothing was sent; the next sync tries again.
      return PushNotStarted(
        failure: TransportFailure(
          TransportFailureKind.authentication,
          ready.message,
        ),
      );
    }
    final PushOutcome push = await backend.push(
      binding.target,
      cancellation: cancellation,
      credentials: (ready as RemoteAccessReady).credentials,
    );
    switch (push) {
      case PushSucceeded():
        await bindings.save(binding.copyWith(lastPushed: tip.id));
      case PushUncertain():
        await bindings.save(
          binding.copyWith(
            uncertainPush: UncertainPush(
              expected: remote?.id,
              intended: tip.id,
            ),
          ),
        );
      case PushRefused() || PushNotStarted():
        break;
    }
    return push;
  }

  // -------------------------------------------------------------------------
  // Recovery
  // -------------------------------------------------------------------------

  /// Finishes or rolls back an interrupted step of [binding] (doc 18,
  /// "Recovery"). Runs before anything else, and on demand. Safe to repeat,
  /// and safe to interrupt and repeat.
  Future<SyncOutcome> recover(SyncBinding binding) async {
    final SyncRecord r;
    switch (await records.load(binding.bindingId)) {
      case NoRecord():
        return const NothingToRecover();
      case RecordUnreadable(:final String reason):
        return SyncRecoveryFailed(reason);
      case RecordFound(:final SyncRecord record):
        r = record;
    }
    if (r.state == RecordState.blocked) {
      return SyncBlocked(
        r.blockedPaths,
        reason: r.copiesBlocked.isEmpty
            ? BlockReason.changedElsewhere
            : BlockReason.copyNameTaken,
      );
    }
    if (r.vaultId != binding.vaultId.value) {
      return const SyncRecoveryFailed('the record is for another vault');
    }
    if (await safety.readiness(binding) is! BindingReady) {
      return const SyncRecoveryFailed('the vault folder is not the synced one');
    }
    final SyncBackend backend = await backends.open(binding);
    try {
      final Revision? at = await backend.revisionOf(r.target);
      // Rule 4: committed and advanced: only the report and cleanup remain.
      if (r.state == RecordState.committed && at?.id == r.result) {
        return RecoveryCompleted(
          await _close(r, backend, afterInterruption: true),
        );
      }
      // Rule 3: moved by someone else.
      if (at?.id != r.start) {
        return SyncInconsistent('the target moved during the step');
      }
      // Rule 5: an unfinished link update.
      final String? blocked = await hooks.blocker();
      if (blocked != null) {
        return SyncWaiting(blocked);
      }
      // Rule 6: every touched path is original or planned, or roll back.
      for (final TouchedPath t in r.touched) {
        final String? now = await _hashAt(storage, t.path);
        if (now != t.original && now != t.planned) {
          return await _block(r, backend);
        }
      }
      if (r.state == RecordState.prepared) {
        final SyncOutcome? applied = await _apply(r, checkOriginals: false);
        if (applied != null) {
          return applied;
        }
      }
      final Object? finished = await _finish(
        r.state == RecordState.committed ? r : r.withState(RecordState.applied),
        backend,
        afterInterruption: true,
      );
      return finished is SyncReport
          ? RecoveryCompleted(finished)
          : finished! as SyncOutcome;
    } finally {
      await backend.close();
    }
  }

  /// A blocked record: drop it and its versions, so that the next sync
  /// plans again from the current files (doc 18, "retry"). Every version
  /// it kept is still a file in the vault or in the provider's history.
  Future<void> retryBlocked(SyncBinding binding) async {
    if (await records.load(binding.bindingId)
        case RecordFound(:final SyncRecord record)
        when record.state == RecordState.blocked) {
      await records.delete(binding.bindingId);
      return;
    }
    throw StateError('there is no blocked record');
  }
}

/// A touched path holds neither the planned bytes nor what the apply wrote.
final class _Changed {
  const _Changed(this.path);
  final String path;
}
