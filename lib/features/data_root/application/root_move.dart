/// The move state machine (ADR-016, section 7): starting a root change,
/// switching to the new root, completing it after verification or
/// rolling it back, and cleaning up the retired root.
///
/// The bootstrap is the record of where a move stands, and each step is
/// persisted there (written atomically, then made durable) before the
/// work it stands for begins:
///
/// | bootstrap               | root in use | what happens next                    |
/// |-------------------------|-------------|--------------------------------------|
/// | no move                 | source      | start: copy into the destination     |
/// | copying                 | source      | switch, or roll back                 |
/// | switched                | destination | read-only verification, then either: |
/// | complete                | destination | retire the source and clean it up    |
/// | rollingBack             | source      | discard the copy                     |
/// | no move                 | either      | done                                 |
///
/// Every step reads the bootstrap first and goes on from what it says,
/// so running any of them again after a crash, or twice, ends in the same
/// place. The source is never written to after the copy except for its
/// lease and its marker's retirement, and is deleted only once the move
/// is complete. Both leases stay until the move's last cleanup step is
/// done; only then does the bootstrap drop the move. Whatever cannot be
/// finished keeps the move recorded, to be finished at a later start.
library;

import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../../../core/directory_sync.dart';
import '../data/data_root_files.dart';
import '../data/data_root_locks.dart';
import '../data/root_manifest_reader.dart';
import '../domain/data_area.dart';
import '../domain/data_root_records.dart';
import '../domain/root_manifest.dart';
import '../domain/volume_facts.dart';
import 'data_root_manager.dart';
import 'destination_check.dart';
import 'root_cleanup.dart';
import 'root_copy.dart';

// --- Outcomes ---------------------------------------------------------------

/// What starting a move gave.
sealed class MoveStart {
  const MoveStart();
}

/// The copy is verified and the bootstrap names the destination, in its
/// verification phase. Restart: the next start opens it read-only.
final class MoveSwitched extends MoveStart {
  const MoveSwitched(this.move);

  final RootMove move;

  @override
  String toString() => 'MoveSwitched(${move.id})';
}

/// The move did not start, or stopped before the switch; the source is
/// in use as before.
final class MoveNotDone extends MoveStart {
  const MoveNotDone(this.reason, {this.recorded = false, this.copy});

  /// For diagnostics, not for the user.
  final String reason;

  /// Whether the move is still recorded in the bootstrap because its
  /// copy could not be cleaned up; a later start finishes rolling it back.
  final bool recorded;

  /// The copy's outcome, when it got that far.
  final CopyNotDone? copy;

  @override
  String toString() => 'MoveNotDone($reason, recorded: $recorded)';
}

/// The destination was refused before anything was created.
final class MoveDestinationRefused extends MoveStart {
  const MoveDestinationRefused(this.refusal);

  final DestinationRefused refusal;

  @override
  String toString() => 'MoveDestinationRefused($refusal)';
}

/// What finishing a move gave: completing it, or rolling it back.
sealed class MoveFinish {
  const MoveFinish();
}

/// The bootstrap records no move: the destination is in use and the
/// source is gone, or the source is in use and the copy is gone.
final class MoveFinished extends MoveFinish {
  const MoveFinished({required this.completed, this.notes = const <String>[]});

  /// True if the destination is in use; false if the move was undone.
  final bool completed;

  /// What was left as it is, for diagnostics: a destination that could
  /// not be proven to be the copy, or a retired root that could not be
  /// proven to be the source.
  final List<String> notes;

  @override
  String toString() => 'MoveFinished(completed: $completed, $notes)';
}

/// Not finished yet; the bootstrap keeps the move, and both leases stay
/// as far as they still guard something. A later start goes on.
final class MovePending extends MoveFinish {
  const MovePending(this.state, this.reason);

  /// Where the bootstrap now stands.
  final MoveState state;

  /// For diagnostics, not for the user.
  final String reason;

  @override
  String toString() => 'MovePending(${state.json}: $reason)';
}

/// The bootstrap does not record this move in a state the step can go on
/// from, or a root is not as the move needs it; nothing was changed.
final class MoveRefused extends MoveFinish {
  const MoveRefused(this.reason);

  final String reason;

  @override
  String toString() => 'MoveRefused($reason)';
}

// --- The machine ------------------------------------------------------------

final class RootMover {
  RootMover({
    required this.bootstrapFile,
    required this.defaultRoot,
    this.syncDirectory,
    this.hook,
    this.random,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// `%LOCALAPPDATA%\Plumo\bootstrap.json`.
  final String bootstrapFile;

  /// `%LOCALAPPDATA%\Plumo\Data`: a root here is recorded as the default
  /// one, any other by its path.
  final String defaultRoot;

  final DirectorySync? syncDirectory;

  /// Called after each persisted step, for tests that crash there. Steps
  /// besides the copy's: `destinationReady`, `recorded`, `switched`,
  /// `completed`, `retired`, `sourceEmptied`, `sourceLeaseRemoved`,
  /// `sourceMarkerRemoved`, `sourceRemoved`, `destinationLeaseRemoved`,
  /// `rollingBack`, `discarded`, and `cleared`.
  final StepHook? hook;

  /// IDs and probe names; secure by default.
  final Random? random;
  final DateTime Function() _now;

  /// The bootstrap that records [root] in use, with [move]. The legacy
  /// Roaming folder, as the source of a move that still uses it, is
  /// recorded in the legacy mode.
  Bootstrap bootstrapFor(RootLocation root, RootMove? move) {
    if (move != null && move.legacySource && root == move.source) {
      return Bootstrap(mode: RootMode.legacy, rootId: root.rootId, move: move);
    }
    final bool standard = p.equals(root.path, defaultRoot);
    return Bootstrap(
      mode: standard ? RootMode.standard : RootMode.custom,
      customPath: standard ? null : root.path,
      rootId: root.rootId,
      move: move,
    );
  }

  /// Starts moving the root in use to [destination] and goes as far as
  /// the switch (steps 0 to 3), in the dedicated mode in which no store
  /// is open but to be prepared.
  ///
  /// [bootstrap] records no move; [sourceLock] is the lock of the root it
  /// names, held under [instance]; [manager] has that root's areas.
  Future<MoveStart> start({
    required InstanceLock instance,
    required RootLock sourceLock,
    required Bootstrap bootstrap,
    required String destination,
    required DestinationRules rules,
    required VolumeInspector volumes,
    required DataRootManager manager,
  }) async {
    if (bootstrap.move != null) {
      return const MoveNotDone('a move is already recorded');
    }
    final String source = bootstrap.customPath ?? defaultRoot;
    if (!sourceLock.isHeld || !p.equals(sourceLock.root, source)) {
      return const MoveNotDone('the source lock is not held');
    }
    final RecordRead<Bootstrap> onDisk = await _read();
    if (onDisk is! RecordFound<Bootstrap> || onDisk.record != bootstrap) {
      return MoveNotDone('the bootstrap on disk is $onDisk');
    }
    return _start(
      instance: instance,
      sourceLock: sourceLock,
      source: RootLocation(path: source, rootId: bootstrap.rootId),
      before: bootstrap,
      destination: destination,
      rules: rules,
      volumes: volumes,
      manager: manager,
    );
  }

  /// Starts moving the Roaming folder of an installation before ADR-016,
  /// [legacyRoot], to [destination] (ADR-016, section 8), as far as the
  /// switch: the same move as [start], copied onto the data-root layout
  /// with [legacyToDataRoot]. There is no bootstrap yet; the move writes
  /// the first one. [sourceAreas] are the stores over the Roaming folder,
  /// opened only to be prepared; [destinationAreas] validate the copy in
  /// its own layout.
  Future<MoveStart> startFromLegacy({
    required InstanceLock instance,
    required String legacyRoot,
    required String destination,
    required DestinationRules rules,
    required VolumeInspector volumes,
    required DataRootManager sourceAreas,
    required DataRootManager destinationAreas,
  }) async {
    if (await _read() is! RecordMissing<Bootstrap>) {
      return const MoveNotDone('a bootstrap exists');
    }
    for (final String record in <String>[
      DataRootFileNames.marker,
      DataRootFileNames.lease,
    ]) {
      if (await FileSystemEntity.type(p.join(legacyRoot, record)) !=
          FileSystemEntityType.notFound) {
        return MoveNotDone('the legacy folder holds $record');
      }
    }
    // The Roaming folder has no marker, so its lock is taken as for a
    // folder without one; the lock file is the only thing added to it.
    final LockAttempt<RootLock> taken = await acquireRootLock(
      instance,
      legacyRoot,
      kind: RootKind.created,
    );
    if (taken is! LockAcquired<RootLock>) {
      return MoveNotDone('the legacy folder cannot be locked: $taken');
    }
    final MoveStart started = await _start(
      instance: instance,
      sourceLock: taken.lock,
      source: RootLocation(path: legacyRoot, rootId: RootId.generate(random)),
      before: null,
      destination: destination,
      rules: rules,
      volumes: volumes,
      manager: sourceAreas,
      destinationAreas: destinationAreas,
    );
    if (started is! MoveSwitched) {
      await taken.lock.release();
    }
    return started;
  }

  /// [start]'s and [startFromLegacy]'s work. [before] is the bootstrap
  /// to restore if the copy fails; null for a legacy source, which had
  /// none.
  Future<MoveStart> _start({
    required InstanceLock instance,
    required RootLock sourceLock,
    required RootLocation source,
    required Bootstrap? before,
    required String destination,
    required DestinationRules rules,
    required VolumeInspector volumes,
    required DataRootManager manager,
    DataRootManager? destinationAreas,
  }) async {
    final bool legacy = before == null;

    // 0. The destination: checked, then created and probed.
    RootManifest manifest;
    try {
      manifest = await readRootManifest(source.path);
    } on ManifestException catch (error) {
      return MoveNotDone('the source cannot be listed: $error');
    }
    if (legacy) {
      try {
        // Paths are checked for length as they will be in the new root.
        manifest = manifest.mapped(legacyToDataRoot);
      } on ArgumentError catch (error) {
        return MoveNotDone('the legacy folder cannot be mapped: $error');
      }
    }
    final DestinationCheck check = await checkDestination(
      destination,
      rules: rules,
      manifest: manifest,
      volumes: volumes,
    );
    if (check is DestinationRefused) {
      return MoveDestinationRefused(check);
    }
    final DestinationCreation creation = await createDestination(
      destination,
      check as DestinationAccepted,
      random: random,
    );
    if (creation is DestinationNotWritable) {
      return MoveNotDone('the destination cannot be written: $creation');
    }
    final bool created = (creation as DestinationReady).created;
    final LockAttempt<RootLock> taken = await acquireRootLock(
      instance,
      destination,
      kind: RootKind.created,
    );
    if (taken is! LockAcquired<RootLock>) {
      await _removeCreated(destination, null, created);
      return MoveNotDone('the destination cannot be locked: $taken');
    }
    final RootLock destinationLock = taken.lock;
    await hook?.call('destinationReady');

    // The move, recorded before anything of it is written.
    final RootMove move = RootMove(
      id: MoveId.generate(random),
      state: MoveState.copying,
      source: source,
      destination: RootLocation(
        path: destination,
        rootId: RootId.generate(random),
      ),
      startedAt: _now().toUtc(),
      legacySource: legacy,
    );
    try {
      await _write(bootstrapFor(move.source, move));
    } on FileSystemException catch (error) {
      await _removeCreated(destination, destinationLock, created);
      return MoveNotDone('the move cannot be recorded: ${error.message}');
    }
    await hook?.call('recorded');

    // 1 and 2. Copy, verify, validate.
    final CopyOutcome copied = await RootCopy(
      manager: manager,
      destinationAreas: destinationAreas,
      map: legacy ? legacyToDataRoot : null,
      syncDirectory: syncDirectory,
      hook: hook,
      now: _now,
    ).copy(move, MigrationLocks(sourceLock, destinationLock));
    if (copied is CopyNotDone) {
      if (!copied.cleanedUp) {
        // The record stays, and the next start finishes the rollback.
        return MoveNotDone('$copied', recorded: true, copy: copied);
      }
      try {
        await _restore(before);
      } on FileSystemException {
        return MoveNotDone('$copied', recorded: true, copy: copied);
      }
      await _removeCreated(destination, destinationLock, created);
      return MoveNotDone('$copied', copy: copied);
    }

    // 3. The switch.
    final RootMove switched = move.withState(MoveState.switched);
    try {
      await _write(bootstrapFor(move.destination, switched));
    } on FileSystemException catch (error) {
      // Still copying on disk: undone now, or at the next start.
      final MoveFinish undone = await rollBack(
        move,
        source: sourceLock,
        destination: destinationLock,
      );
      return MoveNotDone(
        'the switch cannot be recorded: ${error.message}; $undone',
        recorded: undone is! MoveFinished,
      );
    }
    await hook?.call('switched');
    return MoveSwitched(switched);
  }

  /// Completes [move] after the destination passed the read-only
  /// verification phase (step 5): the bootstrap records `complete`, the
  /// source's marker is retired, the source is deleted, and then the
  /// leases and the move's record go. Goes on from wherever an earlier
  /// attempt stopped.
  Future<MoveFinish> complete(
    RootMove move, {
    required InstanceLock instance,
    required RootLock destination,
    RootLock? source,
  }) async {
    final RecordRead<Bootstrap> read = await _read();
    if (read is! RecordFound<Bootstrap>) {
      return MoveRefused('the bootstrap is $read');
    }
    final RootMove? recorded = read.record.move;
    if (recorded == null || recorded.id != move.id) {
      return const MoveRefused('the bootstrap does not record this move');
    }
    if (recorded.state != MoveState.switched &&
        recorded.state != MoveState.complete) {
      return MoveRefused('the move is ${recorded.state.json}');
    }
    if (!destination.isHeld ||
        !p.equals(destination.root, move.destination.path)) {
      return const MoveRefused('the destination lock is not held');
    }
    if (recorded.state == MoveState.switched) {
      try {
        await _write(
          bootstrapFor(
            move.destination,
            recorded.withState(MoveState.complete),
          ),
        );
      } on FileSystemException catch (error) {
        return MovePending(MoveState.switched, error.message);
      }
      await hook?.call('completed');
    }
    return _cleanUp(
      recorded.withState(MoveState.complete),
      instance,
      destination,
      source,
    );
  }

  /// Deletes the retired source of a completed [move] and then its
  /// record: content first, then the source's lease, its marker, its lock
  /// file, and its folder; then the destination's lease; then the move in
  /// the bootstrap. A folder whose marker does not prove it is the retired
  /// source is not deleted, and the cleanup is dropped (ADR-016, section
  /// 7). Anything else left keeps the move recorded.
  Future<MoveFinish> _cleanUp(
    RootMove move,
    InstanceLock instance,
    RootLock destination,
    RootLock? sourceLock,
  ) async {
    final String source = move.source.path;
    final List<String> notes = <String>[];
    switch (await FileSystemEntity.type(source, followLinks: false)) {
      case FileSystemEntityType.notFound:
        break;
      case FileSystemEntityType.directory:
        final String? kept = await _deleteRetired(move, instance, sourceLock);
        if (kept == _pending) {
          return MovePending(
            MoveState.complete,
            'the source is not deleted yet',
          );
        }
        if (kept != null) {
          notes.add(kept);
        }
      default:
        notes.add('$source is not a folder; left as it is');
    }

    if (!await removeMoveLease(
      move.destination.path,
      move.id,
      syncDirectory: syncDirectory,
    )) {
      return const MovePending(
        MoveState.complete,
        'the destination lease stays',
      );
    }
    await hook?.call('destinationLeaseRemoved');
    try {
      await _write(bootstrapFor(move.destination, null));
    } on FileSystemException catch (error) {
      return MovePending(MoveState.complete, error.message);
    }
    await hook?.call('cleared');
    return MoveFinished(completed: true, notes: notes);
  }

  static const String _pending = '\u0000pending';

  /// Deletes the retired source; null when it is gone, [_pending] when
  /// it must be tried again, or a note when it was left because it cannot
  /// be proven to be the source.
  Future<String?> _deleteRetired(
    RootMove move,
    InstanceLock instance,
    RootLock? held,
  ) async {
    if (move.legacySource) {
      return _deleteLegacy(move, instance, held);
    }
    final String source = move.source.path;
    final File markerFile = File(p.join(source, DataRootFileNames.marker));
    final RecordRead<DataRootMarker> marker = await readRecord(
      markerFile,
      DataRootMarker.fromJson,
    );
    switch (marker) {
      case RecordMissing<DataRootMarker>():
        // The marker goes last before the lock file: without it, only an
        // empty lock file is this cleanup's.
        if (await contentBesideLock(source) != null) {
          return '$source has no marker but holds files; left as it is';
        }
      case RecordFound<DataRootMarker>(record: final DataRootMarker found)
          when found.rootId == move.source.rootId:
        if (found.state == MarkerState.active) {
          // Completion stopped before retiring it.
          try {
            await writeRecord(
              markerFile,
              found.retiredFor(move.destination.rootId).toJson(),
              syncDirectory: syncDirectory,
            );
          } on FileSystemException {
            return _pending;
          }
          await hook?.call('retired');
        } else if (found.successor != move.destination.rootId) {
          return '$source was retired for another root; left as it is';
        }
        final RootLock lock;
        if (held != null && held.isHeld && p.equals(held.root, source)) {
          lock = held;
        } else {
          final LockAttempt<RootLock> taken = await acquireRootLock(
            instance,
            source,
            kind: RootKind.created,
          );
          if (taken is! LockAcquired<RootLock>) {
            return _pending;
          }
          lock = taken.lock;
        }
        try {
          if ((await emptyFolder(
            source,
            keep: <String>{
              DataRootFileNames.rootLock,
              DataRootFileNames.lease,
              DataRootFileNames.marker,
            },
          )).isNotEmpty) {
            return _pending;
          }
          await hook?.call('sourceEmptied');
          if (!await deleteRootFile(
            source,
            DataRootFileNames.lease,
            syncDirectory: syncDirectory,
          )) {
            return _pending;
          }
          await hook?.call('sourceLeaseRemoved');
          if (!await deleteRootFile(
            source,
            DataRootFileNames.marker,
            syncDirectory: syncDirectory,
          )) {
            return _pending;
          }
          await hook?.call('sourceMarkerRemoved');
        } finally {
          await lock.release();
        }
      default:
        return '$source holds another marker ($marker); left as it is';
    }
    // Only the lock file is left, if anything.
    if (!await deleteRootFile(source, DataRootFileNames.rootLock)) {
      return _pending;
    }
    try {
      await Directory(source).delete();
    } on FileSystemException {
      return _pending;
    }
    await hook?.call('sourceRemoved');
    return null;
  }

  /// Rolls [move] back to its source: from `switched` after a failed
  /// verification, or as recovery from `copying` or `rollingBack`. The
  /// bootstrap names the source again first; then the copy is discarded
  /// and the move's record goes. [destination] is null when the
  /// destination is not there; its content is deleted only when its
  /// lease proves it is the copy, and left as it is otherwise.
  Future<MoveFinish> rollBack(
    RootMove move, {
    required RootLock source,
    RootLock? destination,
  }) async {
    final RecordRead<Bootstrap> read = await _read();
    if (read is! RecordFound<Bootstrap>) {
      return MoveRefused('the bootstrap is $read');
    }
    final RootMove? recorded = read.record.move;
    if (recorded == null || recorded.id != move.id) {
      return const MoveRefused('the bootstrap does not record this move');
    }
    if (recorded.state == MoveState.complete) {
      return const MoveRefused('the move is complete; its source is retired');
    }
    // The source must be the untouched root it was: its marker, or for
    // the legacy folder, none.
    final RecordRead<DataRootMarker> marker = await readRecord(
      File(p.join(move.source.path, DataRootFileNames.marker)),
      DataRootMarker.fromJson,
    );
    final bool sourceIntact = move.legacySource
        ? marker is RecordMissing<DataRootMarker>
        : marker is RecordFound<DataRootMarker> &&
              marker.record.rootId == move.source.rootId &&
              marker.record.state == MarkerState.active;
    if (!sourceIntact) {
      return MoveRefused('the source marker is $marker');
    }
    if (recorded.state == MoveState.switched) {
      try {
        await _write(
          bootstrapFor(move.source, recorded.withState(MoveState.rollingBack)),
        );
      } on FileSystemException catch (error) {
        return MovePending(MoveState.switched, error.message);
      }
      await hook?.call('rollingBack');
    }
    final MoveState now = recorded.state == MoveState.switched
        ? MoveState.rollingBack
        : recorded.state;

    final DiscardOutcome discarded = await discardCopy(
      recorded,
      source: source,
      destination: destination,
      keepUnproven: true,
      syncDirectory: syncDirectory,
    );
    if (discarded is! Discarded) {
      return MovePending(now, '$discarded');
    }
    await hook?.call('discarded');
    try {
      await _restore(
        move.legacySource ? null : bootstrapFor(move.source, null),
      );
    } on FileSystemException catch (error) {
      return MovePending(now, error.message);
    }
    await hook?.call('cleared');
    return MoveFinished(
      completed: false,
      notes: <String>[
        if (discarded.destinationKept)
          '${move.destination.path} was left as it is',
      ],
    );
  }

  /// Deletes, in the legacy Roaming folder of a completed [move], only
  /// what Plumo kept there: its areas in the legacy layout, then the
  /// lease, then the lock file, and the folder if nothing else is left.
  /// Anything else in it is not Plumo's and stays. The folder has no
  /// marker to prove it; its fixed place and the move's lease do, and
  /// without the lease nothing but the lock file is deleted.
  Future<String?> _deleteLegacy(
    RootMove move,
    InstanceLock instance,
    RootLock? held,
  ) async {
    final String source = move.source.path;
    final RecordRead<MigrationLease> lease = await readRecord(
      File(p.join(source, DataRootFileNames.lease)),
      MigrationLease.fromJson,
    );
    final bool ours =
        lease is RecordFound<MigrationLease> &&
        lease.record.moveId == move.id &&
        lease.record.role == LeaseRole.source;
    if (ours) {
      final RootLock lock;
      if (held != null && held.isHeld && p.equals(held.root, source)) {
        lock = held;
      } else {
        final LockAttempt<RootLock> taken = await acquireRootLock(
          instance,
          source,
          kind: RootKind.created,
        );
        if (taken is! LockAcquired<RootLock>) {
          return _pending;
        }
        lock = taken.lock;
      }
      try {
        for (final String area in AreaLayout.legacy.allPaths) {
          final String target = resolveAreaPath(source, area);
          try {
            switch (await FileSystemEntity.type(target, followLinks: false)) {
              case FileSystemEntityType.notFound:
                break;
              case FileSystemEntityType.directory:
                if ((await emptyFolder(
                  target,
                  keep: const <String>{},
                )).isNotEmpty) {
                  return _pending;
                }
                await Directory(target).delete();
              case FileSystemEntityType.link:
                await Link(target).delete();
              default:
                await File(target).delete();
            }
          } on FileSystemException {
            return _pending;
          }
        }
        await hook?.call('sourceEmptied');
        if (!await deleteRootFile(
          source,
          DataRootFileNames.lease,
          syncDirectory: syncDirectory,
        )) {
          return _pending;
        }
        await hook?.call('sourceLeaseRemoved');
      } finally {
        await lock.release();
      }
    }
    if (!await deleteRootFile(source, DataRootFileNames.rootLock)) {
      return _pending;
    }
    try {
      await Directory(source).delete();
    } on FileSystemException {
      // Other files are in it: they are not Plumo's, and stay.
    }
    await hook?.call('sourceRemoved');
    return null;
  }

  /// Writes [bootstrap], or for none removes the bootstrap file: the
  /// state before a legacy move, which had none.
  Future<void> _restore(Bootstrap? bootstrap) async {
    if (bootstrap != null) {
      return _write(bootstrap);
    }
    final File file = File(bootstrapFile);
    if (await file.exists()) {
      await file.delete();
    }
    await syncDirectory?.call(file.parent);
  }

  Future<RecordRead<Bootstrap>> _read() =>
      readRecord(File(bootstrapFile), Bootstrap.fromJson);

  Future<void> _write(Bootstrap bootstrap) => writeRecord(
    File(bootstrapFile),
    bootstrap.toJson(),
    syncDirectory: syncDirectory,
  );

  /// Removes a destination this move created, once nothing of it is left
  /// but the lock file: releases [lock], then deletes the lock file and
  /// the folder. Leaves anything else, and a folder it did not create.
  Future<void> _removeCreated(
    String destination,
    RootLock? lock,
    bool created,
  ) async {
    await lock?.release();
    if (!created || await contentBesideLock(destination) != null) {
      return;
    }
    try {
      await deleteRootFile(destination, DataRootFileNames.rootLock);
      await Directory(destination).delete();
    } on FileSystemException {
      // An empty folder left behind is harmless.
    }
  }
}
