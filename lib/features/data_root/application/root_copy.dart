/// Copying and verifying a data root for a move (ADR-016, section 7,
/// steps 1 and 2), and discarding a copy that did not finish.
///
/// What this does not do is the move's: recording it in the bootstrap,
/// switching, restarting, and recovery belong to the move's state machine
/// (slice 7), which calls these in order.
///
/// Order of a copy, each step only after the one before succeeded:
/// 1. The move and its locks are checked: both root locks held, the
///    source marked with the move's source ID, the destination holding
///    nothing but its lock file.
/// 2. Every area is prepared: writes stopped, flushed, databases
///    checkpointed and closed, background work stopped.
/// 3. The destination's lease, then the source's, is written. From here
///    neither root is opened normally by anyone (section 4).
/// 4. The source's manifest is read: file list, sizes, SHA-256.
/// 5. Everything is copied, each file hashed again as it is read.
/// 6. The source's manifest is read again; any change stops the copy.
/// 7. The destination's manifest must equal the source's.
/// 8. The destination's marker, with the move's new root ID, is written
///    and read back.
/// 9. Every area validates the destination. A durable area that fails
///    stops the copy; a rebuildable one is dropped there to be rebuilt.
///
/// A copy that stops removes what it created in the destination, its
/// marker, the destination's lease, and last the source's lease. The
/// source's content is never written, and nothing it held is deleted.
/// While a destination holds anything of a copy, its lease is there to
/// prove whose it is, so a crash at any point can be cleaned up by
/// [RootCopy.discard].
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/directory_sync.dart';
import '../data/data_root_files.dart';
import '../data/data_root_locks.dart';
import '../data/file_failures.dart';
import '../data/root_copier.dart';
import '../data/root_manifest_reader.dart';
import '../domain/data_root_records.dart';
import '../domain/root_manifest.dart';
import 'data_root_manager.dart';
import 'root_cleanup.dart';

export 'root_cleanup.dart'
    show DiscardOutcome, Discarded, DiscardRefused, DiscardIncomplete;

/// Why a copy did not finish.
enum CopyProblem {
  /// The move, its locks, or its roots are not as a copy needs them.
  notReady,

  /// An area could not be prepared.
  prepareFailed,

  /// A lease could not be written.
  leaseFailed,

  /// The source holds a link or junction.
  sourceHasLink,

  /// The source could not be read.
  sourceUnreadable,

  /// The source changed while it was copied.
  sourceChanged,

  /// Something was already where the copy would create an entry.
  destinationConflict,

  /// Writing the destination failed.
  copyFailed,

  /// The destination does not hold what the source holds.
  copyMismatch,

  /// The destination's marker could not be written or read back.
  markerFailed,

  /// A durable area found the copied data invalid.
  destinationInvalid,
}

/// What a copy gave.
sealed class CopyOutcome {
  const CopyOutcome();
}

/// The destination holds a verified copy, its marker, and its lease; the
/// source holds its lease. Ready for the switch.
final class CopyVerified extends CopyOutcome {
  const CopyVerified({
    required this.manifest,
    required this.validation,
    required this.discarded,
  });

  /// What was copied.
  final RootManifest manifest;

  /// Every area's validation of the destination.
  final RootValidation validation;

  /// The rebuildable areas dropped in the destination, to be rebuilt.
  final List<String> discarded;

  @override
  String toString() => 'CopyVerified(discarded: $discarded)';
}

/// The copy stopped. The source is in use as before.
final class CopyNotDone extends CopyOutcome {
  const CopyNotDone(
    this.problem,
    this.detail, {
    this.kind,
    required this.cleanedUp,
    this.leftovers = const <String>[],
  });

  final CopyProblem problem;

  /// For a file failure, what kind it was.
  final FileFailureKind? kind;

  /// For diagnostics, not for the user.
  final String detail;

  /// Whether the destination holds nothing of the copy and both leases
  /// are gone. If not, the leases stay, so neither root is opened
  /// normally until [RootCopy.discard] finishes the cleanup.
  final bool cleanedUp;

  /// What could not be removed from the destination.
  final List<String> leftovers;

  @override
  String toString() =>
      'CopyNotDone($problem, $kind: $detail, cleanedUp: $cleanedUp)';
}

/// Called after each named step of a copy, and at the copier's own steps
/// ([CopyHook]), for tests. Steps: `prepared`, `destinationLease`,
/// `sourceLease`, `manifest`, `copied`, `sourceRechecked`,
/// `destinationChecked`, `marker`, and `validated`. An [Error] thrown
/// there stands in for a crash: it is not caught, so nothing is cleaned
/// up, as after a real one.
typedef StepHook = CopyHook;

final class RootCopy {
  RootCopy({
    required this.manager,
    this.destinationAreas,
    this.map,
    this.syncDirectory,
    this.hook,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// The areas of the source, opened only to be prepared.
  final DataRootManager manager;

  /// The areas as they are laid out in the destination, which validate
  /// it; [manager]'s when both roots have one layout.
  final DataRootManager? destinationAreas;

  /// Where each of the source's paths goes in the destination, for the
  /// one-time move from the legacy layout; the same path otherwise.
  final String Function(String path)? map;
  final DirectorySync? syncDirectory;
  final StepHook? hook;
  final DateTime Function() _now;

  /// Copies and verifies [move]'s source into its destination, holding
  /// [locks]. [move] must be in the state [MoveState.copying].
  Future<CopyOutcome> copy(RootMove move, MigrationLocks locks) async {
    final String? notReady = await _notReady(move, locks);
    if (notReady != null) {
      return CopyNotDone(CopyProblem.notReady, notReady, cleanedUp: true);
    }
    final PrepareResult prepared = await manager.prepare();
    if (prepared is PrepareFailed) {
      return CopyNotDone(
        CopyProblem.prepareFailed,
        '$prepared',
        cleanedUp: true,
      );
    }
    await hook?.call('prepared');

    final String source = move.source.path;
    final String destination = move.destination.path;
    final DateTime startedAt = move.startedAt;
    RootCopier? copier;
    bool markerWritten = false;

    Future<CopyNotDone> stop(
      CopyProblem problem,
      String detail, {
      FileFailureKind? kind,
    }) async {
      final List<String> left = <String>[
        ...?await copier?.removeCreated(),
        if (markerWritten &&
            !await deleteRootFile(
              destination,
              DataRootFileNames.marker,
              syncDirectory: syncDirectory,
            ))
          DataRootFileNames.marker,
      ];
      final bool cleanedUp =
          left.isEmpty &&
          await removeMoveLease(
            destination,
            move.id,
            syncDirectory: syncDirectory,
          ) &&
          await removeMoveLease(source, move.id, syncDirectory: syncDirectory);
      return CopyNotDone(
        problem,
        detail,
        kind: kind,
        cleanedUp: cleanedUp,
        leftovers: left,
      );
    }

    // 3. Leases: the destination's first, so the source is written to
    // only once the destination has taken a record.
    try {
      await _writeLease(
        destination,
        MigrationLease(
          moveId: move.id,
          role: LeaseRole.destination,
          otherRootId: move.source.rootId,
          startedAt: startedAt,
        ),
      );
      await hook?.call('destinationLease');
      await _writeLease(
        source,
        MigrationLease(
          moveId: move.id,
          role: LeaseRole.source,
          otherRootId: move.destination.rootId,
          startedAt: startedAt,
        ),
      );
      await hook?.call('sourceLease');
    } on FileSystemException catch (error) {
      return await stop(
        CopyProblem.leaseFailed,
        describeFileFailure(error),
        kind: classifyFileFailure(error),
      );
    }

    try {
      // 4. What the source holds now that nothing writes it.
      final RootManifest before = await readRootManifest(source);
      await hook?.call('manifest');

      // 5. The copy.
      final RootManifest expected;
      try {
        expected = map == null ? before : before.mapped(map!);
      } on ArgumentError catch (error) {
        return await stop(CopyProblem.copyFailed, '${error.message}');
      }
      copier = RootCopier(
        source: source,
        destination: destination,
        manifest: before,
        hook: hook,
        map: map,
      );
      await copier.copy();
      await hook?.call('copied');

      // 6. Nothing changed the source meanwhile.
      final List<String> changed = before.differencesFrom(
        await readRootManifest(source),
      );
      if (changed.isNotEmpty) {
        return await stop(CopyProblem.sourceChanged, changed.join('; '));
      }
      await hook?.call('sourceRechecked');

      // 7. The copy holds exactly what the source holds.
      final RootManifest copied;
      try {
        copied = await readRootManifest(destination);
      } on ManifestException catch (error) {
        return await stop(CopyProblem.copyMismatch, 'the copy: $error');
      }
      final List<String> different = expected.differencesFrom(copied);
      if (different.isNotEmpty) {
        return await stop(CopyProblem.copyMismatch, different.join('; '));
      }
      await hook?.call('destinationChecked');

      // 8. The destination's own marker, read back.
      final DataRootMarker marker = DataRootMarker(
        rootId: move.destination.rootId,
        createdAt: _now().toUtc(),
      );
      markerWritten = true;
      try {
        await writeRecord(
          File(p.join(destination, DataRootFileNames.marker)),
          marker.toJson(),
          syncDirectory: syncDirectory,
        );
      } on FileSystemException catch (error) {
        return await stop(
          CopyProblem.markerFailed,
          describeFileFailure(error),
          kind: classifyFileFailure(error),
        );
      }
      final RecordRead<DataRootMarker> readBack = await readRecord(
        File(p.join(destination, DataRootFileNames.marker)),
        DataRootMarker.fromJson,
      );
      if (readBack is! RecordFound<DataRootMarker> ||
          readBack.record != marker) {
        return await stop(CopyProblem.markerFailed, 'read back as $readBack');
      }
      await hook?.call('marker');

      // 9. Each area's own check of the copied data.
      final DataRootManager areas = destinationAreas ?? manager;
      final RootValidation validation = await areas.validate(destination);
      if (!validation.allowsSwitch) {
        return await stop(
          CopyProblem.destinationInvalid,
          'invalid: ${validation.blocking.join(', ')} ($validation)',
        );
      }
      final List<String> discarded = await areas.discardRebuildable(
        destination,
        validation,
      );
      await hook?.call('validated');
      return CopyVerified(
        manifest: before,
        validation: validation,
        discarded: discarded,
      );
    } on ManifestHasLink catch (error) {
      return await stop(CopyProblem.sourceHasLink, error.path);
    } on ManifestUnreadable catch (error) {
      return await stop(
        CopyProblem.sourceUnreadable,
        '${error.path}: ${error.reason}',
        kind: error.kind,
      );
    } on CopyConflict catch (error) {
      return await stop(CopyProblem.destinationConflict, error.path);
    } on CopySourceChanged catch (error) {
      return await stop(CopyProblem.sourceChanged, error.path);
    } on CopyEntryFailed catch (error) {
      return await stop(
        CopyProblem.copyFailed,
        '${error.path}: ${error.reason}',
        kind: error.kind,
      );
    } on FileSystemException catch (error) {
      // Discarding a rebuildable area in the destination.
      return await stop(
        CopyProblem.copyFailed,
        describeFileFailure(error),
        kind: classifyFileFailure(error),
      );
    }
  }

  /// Discards what a copy of [move] left, as after a crash, holding
  /// [locks]; see [discardCopy].
  Future<DiscardOutcome> discard(RootMove move, MigrationLocks locks) {
    final String? wrongLocks = _wrongLocks(move, locks);
    if (wrongLocks != null) {
      return Future<DiscardOutcome>.value(DiscardRefused(wrongLocks));
    }
    return discardCopy(
      move,
      source: locks.source,
      destination: locks.destination,
      syncDirectory: syncDirectory,
    );
  }

  /// Why [move] and [locks] cannot start a copy, or null.
  Future<String?> _notReady(RootMove move, MigrationLocks locks) async {
    if (move.state != MoveState.copying) {
      return 'the move is ${move.state.json}, not copying';
    }
    final String? wrongLocks = _wrongLocks(move, locks);
    if (wrongLocks != null) {
      return wrongLocks;
    }
    final RecordRead<DataRootMarker> marker = await readRecord(
      File(p.join(move.source.path, DataRootFileNames.marker)),
      DataRootMarker.fromJson,
    );
    // The legacy Roaming folder has no marker; any other source carries
    // the move's source ID, still in use.
    final bool sourceFits = move.legacySource
        ? marker is RecordMissing<DataRootMarker>
        : marker is RecordFound<DataRootMarker> &&
              marker.record.rootId == move.source.rootId &&
              marker.record.state == MarkerState.active;
    if (!sourceFits) {
      return 'the source marker is $marker';
    }
    final String? content = await contentBesideLock(move.destination.path);
    if (content != null) {
      return 'the destination holds $content';
    }
    return null;
  }

  static String? _wrongLocks(RootMove move, MigrationLocks locks) {
    if (!locks.source.isHeld || !locks.destination.isHeld) {
      return 'a root lock is not held';
    }
    if (!p.equals(locks.source.root, move.source.path) ||
        !p.equals(locks.destination.root, move.destination.path)) {
      return 'the locks are of other roots';
    }
    return null;
  }

  Future<void> _writeLease(String root, MigrationLease lease) => writeRecord(
    File(p.join(root, DataRootFileNames.lease)),
    lease.toJson(),
    syncDirectory: syncDirectory,
  );
}
