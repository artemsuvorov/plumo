/// The startup protocol (ADR-016, sections 4 and 5): where Plumo's data
/// is, and whether it may be opened, decided before any store exists.
///
/// On Windows, in this order:
/// 1. the instance lock, before anything is read;
/// 2. the bootstrap, and any root change it records;
/// 3. the root lock of the root in use (in a change, of both roots);
/// 4. the root's marker and any migration lease in it.
/// Only a [StartupReady] or [StartupVerifying] state lets stores be built,
/// and then over a root that passed every check.
///
/// Nothing here creates an empty data root by itself: a missing or
/// unusable bootstrap or root is a state the user sees, and a new root
/// is created only by the explicit [DataRootStartup.setUpDefaultRoot].
///
/// On Android the root stays the app's support directory, with its paths
/// as they are, and no bootstrap, marker, or lock (ADR-016, section 2).
library;

import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../../../core/directory_sync.dart';
import '../data/data_root_files.dart';
import '../data/root_manifest_reader.dart';
import '../data/data_root_locks.dart';
import '../domain/data_area.dart';
import '../domain/data_root_records.dart';
import '../domain/known_folders.dart';
import '../domain/root_manifest.dart';
import '../domain/volume_facts.dart';
import '../data/win32_volume_inspector.dart';
import 'data_root_manager.dart';
import 'destination_check.dart';
import 'root_cleanup.dart' show removeRecordTemps;
import 'root_copy.dart' show StepHook;
import 'root_move.dart';

// --- States -----------------------------------------------------------------

/// Where startup stands.
sealed class StartupState {
  const StartupState();
}

/// The root may be used normally: build the stores over [root] with
/// [layout]. [locks] stay held while the app runs.
final class StartupReady extends StartupState {
  const StartupReady({
    required this.root,
    required this.layout,
    this.instance,
    this.legacy = false,
    this.notice,
    this.problem,
  });

  final String root;
  final AreaLayout layout;

  /// The instance lock and, under it, the root lock; null on Android.
  final InstanceLock? instance;

  /// The Roaming folder of an installation before ADR-016, used as it is
  /// until its data is moved (ADR-016, section 8).
  final bool legacy;

  /// What a root change that just ended means for the user, if anything.
  final MoveNotice? notice;

  /// Why a change of data location the user asked for did not happen.
  final SetupProblem? problem;

  @override
  String toString() =>
      'StartupReady($root${legacy ? ', legacy' : ''}'
      '${notice == null ? '' : ', $notice'})';
}

/// What startup tells the user about a root change it finished.
enum MoveNotice {
  /// The move was undone: the original data folder is in use, unchanged.
  undone,

  /// The move is finished: the new data folder is in use, and the old one
  /// is removed.
  moved,

  /// The new data folder is in use; the old one is not removed yet, and
  /// removing it is tried again while Plumo runs and at later starts.
  cleanupPending,

  /// The new data folder is in use; the old folder was left as it is,
  /// because it no longer looked like the folder Plumo moved from.
  oldFolderLeft,
}

/// How far a change of data location has come, for its progress screen.
enum MovePhase {
  /// Closing the open data and checking where it goes.
  preparing,

  /// Copying.
  copying,

  /// Checking the copy.
  checking,

  /// Switching to the copy; next is the read-only verification phase.
  switching,
}

final class MoveProgress {
  const MoveProgress(this.phase, {this.filesCopied = 0});

  final MovePhase phase;
  final int filesCopied;

  @override
  bool operator ==(Object other) =>
      other is MoveProgress &&
      other.phase == phase &&
      other.filesCopied == filesCopied;

  @override
  int get hashCode => Object.hash(phase, filesCopied);

  @override
  String toString() => 'MoveProgress($phase, $filesCopied)';
}

/// What one attempt to finish a pending cleanup gave.
enum CleanupAttempt {
  /// No cleanup is pending.
  notNeeded,

  /// The old data folder is removed, and the move is finished.
  done,

  /// The old data folder was left as it is, and the move is finished.
  oldFolderLeft,

  /// Still not finished; the move stays recorded. Try again later.
  pending,
}

/// A root change switched to [root] and it is in the read-only
/// verification phase (ADR-016, section 7, step 4): its stores are built
/// closed, and nothing writes until every area passes.
final class StartupVerifying extends StartupState {
  const StartupVerifying({
    required this.root,
    required this.layout,
    this.move,
    this.adopting,
    this.instance,
    this.locks,
  });

  final String root;
  final AreaLayout layout;

  /// The move whose destination [root] is; null when adopting.
  final RootMove? move;

  /// The ID of an existing root the user chose to use, which no bootstrap
  /// names until it passes (ADR-016, section 7, "Pointing at an existing
  /// root"); null for a move.
  final RootId? adopting;

  /// The instance lock, with both roots' locks under it.
  final InstanceLock? instance;

  /// The source's and the destination's root locks.
  final MigrationLocks? locks;

  @override
  String toString() => 'StartupVerifying($root)';
}

/// There is no bootstrap: a fresh installation, a reinstall, or an
/// upgrade. Nothing has been created; the user chooses (ADR-016, section
/// 5). [defaultRootFound] says a marked root is already at [defaultRoot].
final class StartupSetupNeeded extends StartupState {
  const StartupSetupNeeded({
    required this.defaultRoot,
    required this.defaultRootFound,
    this.legacyRoot,
    this.problem,
    this.notice,
  });

  final String defaultRoot;
  final bool defaultRootFound;

  /// The Roaming folder, when it holds data of an earlier version.
  final String? legacyRoot;

  /// Why the user's last choice could not be carried out.
  final SetupProblem? problem;

  /// A move from the Roaming folder that was just undone.
  final MoveNotice? notice;

  @override
  String toString() =>
      'StartupSetupNeeded($defaultRoot, found: $defaultRootFound'
      '${legacyRoot == null ? '' : ', legacy'}'
      '${problem == null ? '' : ', $problem'})';
}

/// Why a setup choice could not be carried out. Nothing was changed.
enum SetupProblemKind {
  /// The folder or its drive is not there.
  unavailable,

  /// A file or link is in the folder's place.
  notAFolder,

  /// The folder holds no Plumo data, or its marker cannot be read.
  notADataRoot,

  /// The folder was replaced by a move and is no longer used.
  retired,

  /// The folder is in the middle of a move.
  midMove,

  /// Another Plumo uses the folder.
  busy,

  /// The folder cannot be written.
  inaccessible,

  /// The folder's data is from a newer Plumo.
  newerPlumo,

  /// A network share, or a drive that is not a local disk.
  notLocal,

  /// Plumo's own program or settings folder, or a folder holding one.
  reservedFolder,

  /// The folder's data did not pass every check.
  failedChecks,

  /// A new data folder cannot be put there; see [SetupProblem.destination].
  destinationRefused,

  /// Moving the earlier version's data did not succeed.
  moveFailed,
}

final class SetupProblem {
  const SetupProblem(this.kind, this.path, {this.destination, this.detail});

  final SetupProblemKind kind;

  /// The folder the choice was about.
  final String path;

  /// For [SetupProblemKind.destinationRefused], why.
  final DestinationProblem? destination;

  /// For diagnostics, not for the user.
  final String? detail;

  @override
  String toString() => 'SetupProblem($kind, $path, $destination, $detail)';
}

/// Another Plumo holds the instance lock.
final class StartupAlreadyRunning extends StartupState {
  const StartupAlreadyRunning();
}

/// Windows did not give a known folder, so no place is guessed.
final class StartupFoldersUnavailable extends StartupState {
  const StartupFoldersUnavailable(this.reason);

  final String reason;
}

/// The instance lock's folder beside the bootstrap cannot be used.
final class StartupBootstrapInaccessible extends StartupState {
  const StartupBootstrapInaccessible(this.path, this.reason);

  final String path;
  final String reason;
}

/// The bootstrap exists but cannot be read; it is never overwritten.
final class StartupBootstrapUnreadable extends StartupState {
  const StartupBootstrapUnreadable(this.reason);

  final String reason;
}

/// A record (bootstrap, marker, or lease) is from a newer Plumo.
final class StartupNeedsNewerPlumo extends StartupState {
  const StartupNeedsNewerPlumo(this.path);

  final String path;
}

/// The root's folder or drive is not there.
final class StartupRootUnavailable extends StartupState {
  const StartupRootUnavailable(this.root, this.reason);

  final String root;
  final String reason;
}

/// The root is there but cannot be written: permissions, a read-only
/// drive.
final class StartupRootInaccessible extends StartupState {
  const StartupRootInaccessible(this.root, this.reason);

  final String root;
  final String reason;
}

/// The folder has no marker: it is not Plumo's data folder.
final class StartupNotADataRoot extends StartupState {
  const StartupNotADataRoot(this.root);

  final String root;
}

/// The folder's marker is another root's.
final class StartupWrongRoot extends StartupState {
  const StartupWrongRoot(this.root, {required this.expected, this.found});

  final String root;
  final RootId expected;

  /// The ID the marker carries, or null when it cannot be read.
  final RootId? found;
}

/// The folder is a retired root, kept only until cleanup; [successor]
/// replaced it.
final class StartupRootRetired extends StartupState {
  const StartupRootRetired(this.root, this.successor);

  final String root;
  final RootId successor;
}

/// Another Plumo uses the root.
final class StartupRootBusy extends StartupState {
  const StartupRootBusy(this.root);

  final String root;
}

/// The root holds the lease of a move this bootstrap does not name.
final class StartupRootMidMove extends StartupState {
  const StartupRootMidMove(this.root);

  final String root;
}

/// The bootstrap records a root change that recovery could not finish
/// yet: rolling it back needs a root that is busy, missing, or not as the
/// move left it, or what is left of the copy cannot be deleted yet.
/// Nothing is opened normally; Try again goes on.
final class StartupMigrationRecovery extends StartupState {
  const StartupMigrationRecovery(this.move, [this.reason = '']);

  final RootMove move;

  /// Why recovery could not finish, for diagnostics.
  final String reason;

  @override
  String toString() => 'StartupMigrationRecovery(${move.state.json}: $reason)';
}

// --- The protocol -----------------------------------------------------------

/// What the app's startup screen drives.
abstract interface class AppStartup {
  /// Runs the startup protocol again from where it is.
  Future<StartupState> run();

  /// Sets up a new, empty data root at [path], or at the default location
  /// when it is null, as the user explicitly chose, then runs again.
  Future<StartupState> setUpNewRoot([String? path]);

  /// Uses the existing data root at [path], found or browsed for, after
  /// it passes the checks and the read-only verification phase.
  Future<StartupState> useExistingRoot(String path);

  /// Moves the earlier version's data from the Roaming folder to the
  /// default root, verified, as any move (ADR-016, section 8).
  Future<StartupState> moveLegacyData();

  /// Uses the earlier version's data in the Roaming folder as it is, for
  /// this run only (ADR-016, section 8).
  Future<StartupState> useLegacyForNow();

  /// Checks, reading only, whether the data root in use could move to
  /// [destination]: null if it could, or why not. [vaultFolders] are the
  /// folders a data root must stay out of.
  Future<SetupProblem?> checkNewLocation(
    String destination, {
    List<String> vaultFolders,
  });

  /// Moves the data root in use to [destination] (ADR-016, section 7),
  /// with the move's own copy, verification, and state machine. [areas]
  /// are the running stores' areas: they are prepared, which closes them,
  /// so the app over them must be gone. Reports [onProgress], then runs
  /// again: into the read-only verification phase if the copy was
  /// switched to, and otherwise back to the original with the reason.
  Future<StartupState> changeLocation(
    String destination, {
    required DataRootManager areas,
    List<String> vaultFolders,
    void Function(MoveProgress progress)? onProgress,
  });

  /// Tries once more to remove the old data folder of a completed move,
  /// as Plumo does while it runs.
  Future<CleanupAttempt> retryCleanup();

  /// Ends the read-only verification phase of the last [StartupVerifying]:
  /// completes the move if every area [passed], and rolls it back to the
  /// original otherwise; then runs again.
  Future<StartupState> finishVerification({required bool passed});
}

final class DataRootStartup implements AppStartup {
  /// Windows: the bootstrap and default root under LocalAppData, found
  /// through [knownFolders].
  DataRootStartup.windows({
    required KnownFolders knownFolders,
    DirectorySync? syncDirectory,
    Random? randomSource,
    DateTime Function()? now,
    StepHook? moveHook,
    VolumeInspector volumes = const Win32VolumeInspector(),
    String? programFolder,
    DataRootManager Function(String root, AreaLayout layout)? areasOver,
  }) : _folders = knownFolders,
       _support = null,
       _sync = syncDirectory,
       _random = randomSource,
       _now = now ?? DateTime.now,
       _movesHook = moveHook,
       _volumeFacts = volumes,
       _programFolder = programFolder ?? p.dirname(Platform.resolvedExecutable),
       _areaFactory = areasOver;

  /// Android: the app's support directory, as it is.
  DataRootStartup.android({required Future<String> Function() supportDirectory})
    : _folders = null,
      _support = supportDirectory,
      _sync = null,
      _random = null,
      _now = DateTime.now,
      _movesHook = null,
      _volumeFacts = const Win32VolumeInspector(),
      _programFolder = '',
      _areaFactory = null;

  final KnownFolders? _folders;
  final Future<String> Function()? _support;
  final DirectorySync? _sync;
  final Random? _random;
  final DateTime Function() _now;
  final StepHook? _movesHook;
  final VolumeInspector _volumeFacts;
  final String _programFolder;

  /// The registered areas over a root in a layout, for a move from the
  /// Roaming folder; without it, that move is not offered.
  final DataRootManager Function(String root, AreaLayout layout)? _areaFactory;

  /// Shown with the next setup or ready state.
  SetupProblem? _problem;

  /// The last ready state on Windows, which a change of location starts
  /// from.
  StartupReady? _ready;

  /// Held from the first successful attempt until [release].
  InstanceLock? _instance;

  /// The last verifying state, which [finishVerification] ends.
  StartupVerifying? _verifying;

  /// Shown with the next ready state.
  MoveNotice? _notice;

  RootMover _mover(WindowsDataRootLocations at) => RootMover(
    bootstrapFile: at.bootstrapFile,
    defaultRoot: at.defaultRoot,
    syncDirectory: _sync,
    hook: _movesHook,
    random: _random,
    now: _now,
  );

  /// Releases every lock, as a normal shutdown does.
  Future<void> release() async {
    await _instance?.release();
    _instance = null;
  }

  @override
  Future<StartupState> run() async {
    final Future<String> Function()? support = _support;
    if (support != null) {
      return StartupReady(root: await support(), layout: AreaLayout.legacy);
    }
    final ({
      WindowsDataRootLocations? locations,
      KnownFolderUnavailable? failed,
    })
    resolved = WindowsDataRootLocations.resolve(_folders!);
    final WindowsDataRootLocations? at = resolved.locations;
    if (at == null) {
      return StartupFoldersUnavailable(resolved.failed!.reason);
    }

    // 1. The instance lock, before anything is read.
    final InstanceLock? held = _instance;
    if (held == null || !held.isHeld) {
      switch (await acquireInstanceLock(at.instanceLockFile)) {
        case LockAcquired<InstanceLock>(:final InstanceLock lock):
          _instance = lock;
        case LockBusy<InstanceLock>():
          return const StartupAlreadyRunning();
        case LockUnavailable<InstanceLock>(:final String path, :final reason) ||
            LockInaccessible<InstanceLock>(:final String path, :final reason):
          return StartupBootstrapInaccessible(path, reason);
        case LockNotADataRoot<InstanceLock>(:final String path):
          return StartupBootstrapInaccessible(path, 'unexpected');
      }
    }
    final InstanceLock instance = _instance!;
    // Root locks from an earlier attempt are not kept across attempts.
    await _releaseRoots(instance);
    // A bootstrap write killed before its rename left a temporary file;
    // with the instance lock held, no other writer can be making one.
    await removeRecordTemps(at.bootstrapFolder, DataRootFileNames.bootstrap);
    _verifying = null;
    _ready = null;

    // 2. The bootstrap.
    switch (await readRecord(File(at.bootstrapFile), Bootstrap.fromJson)) {
      case RecordMissing<Bootstrap>():
        return _withoutBootstrap(at);
      case RecordUnreadable<Bootstrap>(:final String reason):
        return StartupBootstrapUnreadable(reason);
      case RecordFromNewerVersion<Bootstrap>():
        return StartupNeedsNewerPlumo(at.bootstrapFile);
      case RecordFound<Bootstrap>(record: final Bootstrap bootstrap):
        return _withBootstrap(at, instance, bootstrap);
    }
  }

  Future<void> _releaseRoots(InstanceLock instance) async {
    // Releasing the instance lock would release them too; here only the
    // root locks go, the instance lock stays.
    for (final RootLock root in instance.roots) {
      await root.release();
    }
  }

  /// No bootstrap: a fresh installation, a reinstall, or an upgrade. Look,
  /// create nothing, and let the user choose (ADR-016, sections 5 and 8):
  /// a marked root at the default place is offered to use, data of an
  /// earlier version in the Roaming folder to move. A Roaming folder that
  /// holds a lease is in the middle of a move whose record is lost, and
  /// is not offered.
  Future<StartupState> _withoutBootstrap(WindowsDataRootLocations at) async {
    final bool defaultFound = await _isMarkedRoot(at.defaultRoot);
    final bool legacyFound = await _hasLegacyData(at.legacyRoot);
    if (legacyFound &&
        await FileSystemEntity.type(
              p.join(at.legacyRoot, DataRootFileNames.lease),
            ) !=
            FileSystemEntityType.notFound) {
      return StartupRootMidMove(at.legacyRoot);
    }
    final SetupProblem? problem = _problem;
    final MoveNotice? notice = _notice;
    _problem = null;
    _notice = null;
    return StartupSetupNeeded(
      defaultRoot: at.defaultRoot,
      defaultRootFound: defaultFound,
      legacyRoot: legacyFound ? at.legacyRoot : null,
      problem: problem,
      notice: notice,
    );
  }

  Future<StartupState> _withBootstrap(
    WindowsDataRootLocations at,
    InstanceLock instance,
    Bootstrap bootstrap,
  ) async {
    final RootMove? move = bootstrap.move;
    if (move != null) {
      return switch (move.state) {
        MoveState.copying ||
        MoveState.rollingBack => _rollBack(at, instance, move),
        MoveState.switched => _verify(at, instance, move),
        MoveState.complete => _completed(at, instance, move),
      };
    }

    final String root = bootstrap.customPath ?? at.defaultRoot;
    // 3. The root lock.
    final LockAttempt<RootLock> lock = await acquireRootLock(instance, root);
    if (lock is! LockAcquired<RootLock>) {
      return _rootLockFailure(lock);
    }
    // 4. The marker and the lease.
    final StartupState? problem = await _checkRoot(root, bootstrap.rootId);
    if (problem != null) {
      await lock.lock.release();
      return problem;
    }
    final MoveNotice? notice = _notice;
    final SetupProblem? notMoved = _problem;
    _notice = null;
    _problem = null;
    return _ready = StartupReady(
      root: root,
      layout: AreaLayout.dataRoot,
      instance: instance,
      notice: notice,
      problem: notMoved,
    );
  }

  /// A switched move: both roots locked, the source first, and the
  /// destination checked, for the read-only verification phase. A
  /// destination that is gone, or that is not provably the move's copy,
  /// cannot be verified, so the move is rolled back to the untouched
  /// source instead.
  Future<StartupState> _verify(
    WindowsDataRootLocations at,
    InstanceLock instance,
    RootMove move,
  ) async {
    final LockAttempt<RootLock> source = await acquireRootLock(
      instance,
      move.source.path,
      kind: move.legacySource ? RootKind.created : RootKind.existing,
    );
    if (source is! LockAcquired<RootLock>) {
      return _rootLockFailure(source);
    }
    final LockAttempt<RootLock> destination = await acquireRootLock(
      instance,
      move.destination.path,
      kind: RootKind.created,
    );
    switch (destination) {
      case LockAcquired<RootLock>():
        break;
      case LockUnavailable<RootLock>():
        return _rollBack(at, instance, move);
      default:
        await _releaseRoots(instance);
        return _rootLockFailure(destination);
    }
    final StartupState? problem = await _checkRoot(
      move.destination.path,
      move.destination.rootId,
      expectedMove: move.id,
    );
    if (problem is StartupNeedsNewerPlumo || problem is StartupRootMidMove) {
      await _releaseRoots(instance);
      return problem!;
    }
    if (problem != null || !await _leaseNames(move.destination.path, move)) {
      return _rollBack(at, instance, move);
    }
    final StartupVerifying verifying = StartupVerifying(
      root: move.destination.path,
      layout: AreaLayout.dataRoot,
      move: move,
      instance: instance,
      locks: MigrationLocks(source.lock, destination.lock),
    );
    _verifying = verifying;
    return verifying;
  }

  /// A completed move: the destination is used normally, and the retired
  /// source is cleaned up first, as far as it can be now.
  Future<StartupState> _completed(
    WindowsDataRootLocations at,
    InstanceLock instance,
    RootMove move,
  ) async {
    final String root = move.destination.path;
    final LockAttempt<RootLock> lock = await acquireRootLock(instance, root);
    if (lock is! LockAcquired<RootLock>) {
      return _rootLockFailure(lock);
    }
    final StartupState? problem = await _checkRoot(
      root,
      move.destination.rootId,
      expectedMove: move.id,
    );
    if (problem != null) {
      await _releaseRoots(instance);
      return problem;
    }
    final MoveFinish finish = await _mover(at)
        .complete(move, instance: instance, destination: lock.lock);
    final MoveNotice? notice = _notice ?? _noticeOf(finish, quiet: true);
    _notice = null;
    return _ready = StartupReady(
      root: root,
      layout: AreaLayout.dataRoot,
      instance: instance,
      notice: notice,
    );
  }

  /// A move that did not get past its copy, or whose verification failed
  /// or cannot run: back to the source, which was never written after the
  /// copy; then startup goes on from the bootstrap as it now is.
  Future<StartupState> _rollBack(
    WindowsDataRootLocations at,
    InstanceLock instance,
    RootMove move,
  ) async {
    await _releaseRoots(instance);
    final LockAttempt<RootLock> source = await acquireRootLock(
      instance,
      move.source.path,
      kind: move.legacySource ? RootKind.created : RootKind.existing,
    );
    if (source is! LockAcquired<RootLock>) {
      return _rootLockFailure(source);
    }
    RootLock? destination;
    if (await FileSystemEntity.type(move.destination.path) !=
        FileSystemEntityType.notFound) {
      final LockAttempt<RootLock> taken = await acquireRootLock(
        instance,
        move.destination.path,
        kind: RootKind.created,
      );
      switch (taken) {
        case LockAcquired<RootLock>(:final RootLock lock):
          destination = lock;
        case LockUnavailable<RootLock>():
          break;
        default:
          await _releaseRoots(instance);
          return _rootLockFailure(taken);
      }
    }
    final MoveFinish finish = await _mover(at)
        .rollBack(move, source: source.lock, destination: destination);
    await _releaseRoots(instance);
    if (finish is! MoveFinished) {
      return StartupMigrationRecovery(move, '$finish');
    }
    _notice = MoveNotice.undone;
    return run();
  }

  /// What a completion means for the user. [quiet] for a cleanup that a
  /// later start finished, which needs no word.
  static MoveNotice? _noticeOf(MoveFinish finish, {required bool quiet}) =>
      switch (finish) {
        MoveFinished(notes: final List<String> notes) when notes.isNotEmpty =>
          MoveNotice.oldFolderLeft,
        MoveFinished() => quiet ? null : MoveNotice.moved,
        _ => MoveNotice.cleanupPending,
      };

  /// Whether [root] holds the destination lease of [move].
  static Future<bool> _leaseNames(String root, RootMove move) async {
    final RecordRead<MigrationLease> lease = await readRecord(
      File(p.join(root, DataRootFileNames.lease)),
      MigrationLease.fromJson,
    );
    return lease is RecordFound<MigrationLease> &&
        lease.record.moveId == move.id &&
        lease.record.role == LeaseRole.destination;
  }

  @override
  Future<StartupState> finishVerification({required bool passed}) async {
    final StartupVerifying? verifying = _verifying;
    final MigrationLocks? locks = verifying?.locks;
    final InstanceLock? instance = _instance;
    final KnownFolders? folders = _folders;
    final WindowsDataRootLocations? at = folders == null
        ? null
        : WindowsDataRootLocations.resolve(folders).locations;
    if (verifying != null && verifying.adopting != null && at != null) {
      return _finishAdopting(at, verifying, passed: passed);
    }
    if (verifying == null || locks == null || instance == null || at == null) {
      return run();
    }
    _verifying = null;
    final RootMover mover = _mover(at);
    if (passed) {
      final MoveFinish finish = await mover.complete(
        verifying.move!,
        instance: instance,
        destination: locks.destination,
        source: locks.source,
      );
      _notice = _noticeOf(finish, quiet: false);
    } else {
      final MoveFinish finish = await mover.rollBack(
        verifying.move!,
        source: locks.source,
        destination: locks.destination,
      );
      _notice = finish is MoveFinished ? MoveNotice.undone : null;
    }
    return run();
  }

  StartupState _rootLockFailure<T>(LockAttempt<T> failure) => switch (failure) {
    LockBusy<T>(:final String path) => StartupRootBusy(_rootOf(path)),
    LockUnavailable<T>(:final String path, :final String reason) =>
      StartupRootUnavailable(_rootOf(path), reason),
    LockInaccessible<T>(:final String path, :final String reason) =>
      StartupRootInaccessible(_rootOf(path), reason),
    LockNotADataRoot<T>(:final String path) => StartupNotADataRoot(path),
    LockAcquired<T>() => throw StateError('not a failure'),
  };

  /// A lock attempt names the lock file or the root; the state names the
  /// root.
  static String _rootOf(String path) =>
      p.basename(path) == DataRootFileNames.rootLock ? p.dirname(path) : path;

  /// The marker says [root] is [expected] and in use, and no lease of
  /// another move is in it; or the state that says why not.
  Future<StartupState?> _checkRoot(
    String root,
    RootId expected, {
    MoveId? expectedMove,
  }) async {
    final File markerFile = File(p.join(root, DataRootFileNames.marker));
    switch (await readRecord(markerFile, DataRootMarker.fromJson)) {
      case RecordMissing<DataRootMarker>():
        return StartupNotADataRoot(root);
      case RecordUnreadable<DataRootMarker>():
        return StartupWrongRoot(root, expected: expected);
      case RecordFromNewerVersion<DataRootMarker>():
        return StartupNeedsNewerPlumo(markerFile.path);
      case RecordFound<DataRootMarker>(record: final DataRootMarker marker):
        if (marker.rootId != expected) {
          return StartupWrongRoot(
            root,
            expected: expected,
            found: marker.rootId,
          );
        }
        if (marker.state == MarkerState.retired) {
          return StartupRootRetired(root, marker.successor!);
        }
    }
    final File leaseFile = File(p.join(root, DataRootFileNames.lease));
    switch (await readRecord(leaseFile, MigrationLease.fromJson)) {
      case RecordMissing<MigrationLease>():
        return null;
      case RecordFromNewerVersion<MigrationLease>():
        return StartupNeedsNewerPlumo(leaseFile.path);
      case RecordFound<MigrationLease>(record: final MigrationLease lease):
        return lease.moveId == expectedMove ? null : StartupRootMidMove(root);
      case RecordUnreadable<MigrationLease>():
        // A lease that cannot be read still says a move touched the root.
        return StartupRootMidMove(root);
    }
  }

  static Future<bool> _isMarkedRoot(String folder) async => await readRecord(
    File(p.join(folder, DataRootFileNames.marker)),
    DataRootMarker.fromJson,
  ) is! RecordMissing<DataRootMarker>;

  /// Whether the Roaming folder holds anything an earlier Plumo kept.
  static Future<bool> _hasLegacyData(String folder) async {
    for (final String entry in AreaLayout.legacy.allPaths) {
      if (await FileSystemEntity.type(p.join(folder, entry)) !=
          FileSystemEntityType.notFound) {
        return true;
      }
    }
    return false;
  }

  // --- Setup without a bootstrap -------------------------------------------

  /// The locations and the instance lock, if startup is in setup: there
  /// is no bootstrap. Otherwise null, and nothing is done.
  Future<(WindowsDataRootLocations, InstanceLock)?> _inSetup() async {
    if (await run() is! StartupSetupNeeded) {
      return null;
    }
    final KnownFolders? folders = _folders;
    if (folders == null) {
      return null;
    }
    final WindowsDataRootLocations at = WindowsDataRootLocations.resolve(
      folders,
    ).locations!;
    return (at, _instance!);
  }

  /// Sets up the default root; see [setUpNewRoot].
  Future<StartupState> setUpDefaultRoot() => setUpNewRoot();

  @override
  Future<StartupState> setUpNewRoot([String? path]) async {
    final (WindowsDataRootLocations, InstanceLock)? setup = await _inSetup();
    if (setup == null) {
      return run();
    }
    final (WindowsDataRootLocations at, InstanceLock _) = setup;
    final String root = path ?? at.defaultRoot;
    // The checks of any new root: empty or new, local, not reserved,
    // writable. Nothing is created before they pass.
    final DestinationCheck check = await checkDestination(
      root,
      rules: DestinationRules(
        bootstrapFolder: at.bootstrapFolder,
        programFolder: _programFolder,
        defaultRoot: at.defaultRoot,
      ),
      manifest: RootManifest(
        files: const <String, ManifestFile>{},
        folders: const <String>{},
      ),
      volumes: _volumeFacts,
    );
    if (check is DestinationRefused) {
      _problem = SetupProblem(
        SetupProblemKind.destinationRefused,
        root,
        destination: check.problem,
        detail: check.detail,
      );
      return run();
    }
    final DestinationCreation created = await createDestination(
      root,
      check as DestinationAccepted,
      random: _random,
    );
    if (created is DestinationNotWritable) {
      _problem = SetupProblem(
        SetupProblemKind.destinationRefused,
        root,
        destination: DestinationProblem.notWritable,
        detail: '$created',
      );
      return run();
    }
    final RootId id = RootId.generate(_random);
    try {
      await _sync?.call(Directory(root).parent);
      await writeRecord(
        File(p.join(root, DataRootFileNames.marker)),
        DataRootMarker(rootId: id, createdAt: _now().toUtc()).toJson(),
        syncDirectory: _sync,
      );
      // The bootstrap last: until it exists, no start uses the new root.
      await writeRecord(
        File(at.bootstrapFile),
        _bootstrapAt(at, root, id).toJson(),
        syncDirectory: _sync,
      );
    } on FileSystemException catch (error) {
      _problem = SetupProblem(
        SetupProblemKind.inaccessible,
        root,
        detail: error.message,
      );
    }
    return run();
  }

  @override
  Future<StartupState> useExistingRoot(String path) async {
    final (WindowsDataRootLocations, InstanceLock)? setup = await _inSetup();
    if (setup == null) {
      return run();
    }
    final (WindowsDataRootLocations at, InstanceLock instance) = setup;
    final String root = p.normalize(path);
    SetupProblem problem(SetupProblemKind kind, [String? detail]) =>
        SetupProblem(kind, root, detail: detail);

    // Where it is: a local folder, not one of Plumo's own.
    final SetupProblem? place = await _placeProblem(at, root);
    if (place != null) {
      _problem = place;
      return run();
    }
    // Its records, read only: a folder that cannot be used gets nothing
    // written into it, not even a lock file.
    final SetupProblem? unfit = await _recordsProblem(root);
    if (unfit != null) {
      _problem = unfit;
      return run();
    }
    // Locked, so no other Plumo uses it while it is checked; then its
    // records again, as they are under the lock.
    final LockAttempt<RootLock> lock = await acquireRootLock(instance, root);
    switch (lock) {
      case LockAcquired<RootLock>():
        break;
      case LockBusy<RootLock>():
        _problem = problem(SetupProblemKind.busy);
        return run();
      case LockUnavailable<RootLock>(:final String reason):
        _problem = problem(SetupProblemKind.unavailable, reason);
        return run();
      case LockInaccessible<RootLock>(:final String reason):
        _problem = problem(SetupProblemKind.inaccessible, reason);
        return run();
      case LockNotADataRoot<RootLock>():
        _problem = problem(SetupProblemKind.notADataRoot);
        return run();
    }
    // Its marker, state, and lease.
    final SetupProblem? records = await _recordsProblem(root);
    if (records != null) {
      await _releaseRoots(instance);
      _problem = records;
      return run();
    }
    final RecordRead<DataRootMarker> marker = await readRecord(
      File(p.join(root, DataRootFileNames.marker)),
      DataRootMarker.fromJson,
    );
    // Then its contents, read-only, before any bootstrap names it.
    final StartupVerifying verifying = StartupVerifying(
      root: root,
      layout: AreaLayout.dataRoot,
      adopting: (marker as RecordFound<DataRootMarker>).record.rootId,
      instance: instance,
    );
    _verifying = verifying;
    return verifying;
  }

  /// Why [root] cannot be used where it is, or null.
  Future<SetupProblem?> _placeProblem(
    WindowsDataRootLocations at,
    String root,
  ) async {
    SetupProblem problem(SetupProblemKind kind, [String? detail]) =>
        SetupProblem(kind, root, detail: detail);
    if (root.startsWith(r'\\') || !RegExp(r'^[A-Za-z]:[\\/]').hasMatch(root)) {
      return problem(SetupProblemKind.notLocal, 'not on a drive letter');
    }
    switch (await FileSystemEntity.type(root, followLinks: false)) {
      case FileSystemEntityType.notFound:
        return problem(SetupProblemKind.unavailable);
      case FileSystemEntityType.directory:
        break;
      default:
        return problem(SetupProblemKind.notAFolder);
    }
    final bool isDefault = p.equals(root, at.defaultRoot);
    if (p.equals(root, at.bootstrapFolder) ||
        p.isWithin(root, at.bootstrapFolder) ||
        (!isDefault && p.isWithin(at.bootstrapFolder, root)) ||
        p.equals(root, _programFolder) ||
        p.isWithin(root, _programFolder) ||
        p.isWithin(_programFolder, root)) {
      return problem(SetupProblemKind.reservedFolder);
    }
    final VolumeFacts facts = await _volumeFacts.inspect(root);
    if (facts.kind != DriveKind.fixed &&
        facts.kind != DriveKind.removable &&
        facts.kind != DriveKind.ramDisk) {
      return problem(SetupProblemKind.notLocal, '$facts');
    }
    return null;
  }

  /// Why the records in [root] do not let it be used, or null: its marker
  /// must be readable, current, and active, and no lease may be in it.
  static Future<SetupProblem?> _recordsProblem(String root) async {
    final RecordRead<DataRootMarker> marker = await readRecord(
      File(p.join(root, DataRootFileNames.marker)),
      DataRootMarker.fromJson,
    );
    switch (marker) {
      case RecordMissing<DataRootMarker>() ||
          RecordUnreadable<DataRootMarker>():
        return SetupProblem(
          SetupProblemKind.notADataRoot,
          root,
          detail: '$marker',
        );
      case RecordFromNewerVersion<DataRootMarker>():
        return SetupProblem(SetupProblemKind.newerPlumo, root);
      case RecordFound<DataRootMarker>(record: final DataRootMarker found)
          when found.state == MarkerState.retired:
        return SetupProblem(SetupProblemKind.retired, root);
      case RecordFound<DataRootMarker>():
        break;
    }
    if (await FileSystemEntity.type(p.join(root, DataRootFileNames.lease)) !=
        FileSystemEntityType.notFound) {
      return SetupProblem(SetupProblemKind.midMove, root);
    }
    return null;
  }

  /// Ends the verification of a root the user chose to use: if it passed,
  /// and its records are still as they were checked, the bootstrap is
  /// written to name it; otherwise nothing is written.
  Future<StartupState> _finishAdopting(
    WindowsDataRootLocations at,
    StartupVerifying verifying, {
    required bool passed,
  }) async {
    _verifying = null;
    final String root = verifying.root;
    if (!passed) {
      _problem = SetupProblem(SetupProblemKind.failedChecks, root);
      return run();
    }
    final SetupProblem? records = await _recordsProblem(root);
    if (records != null) {
      _problem = records;
      return run();
    }
    if (await readRecord(File(at.bootstrapFile), Bootstrap.fromJson)
        is! RecordMissing<Bootstrap>) {
      // Something wrote a bootstrap meanwhile: it is not replaced.
      return run();
    }
    try {
      await writeRecord(
        File(at.bootstrapFile),
        _bootstrapAt(at, root, verifying.adopting!).toJson(),
        syncDirectory: _sync,
      );
    } on FileSystemException catch (error) {
      _problem = SetupProblem(
        SetupProblemKind.inaccessible,
        at.bootstrapFile,
        detail: error.message,
      );
    }
    return run();
  }

  static Bootstrap _bootstrapAt(
    WindowsDataRootLocations at,
    String root,
    RootId id,
  ) => p.equals(root, at.defaultRoot)
      ? Bootstrap(mode: RootMode.standard, rootId: id)
      : Bootstrap(mode: RootMode.custom, customPath: root, rootId: id);

  @override
  Future<StartupState> moveLegacyData() async {
    final (WindowsDataRootLocations, InstanceLock)? setup = await _inSetup();
    final DataRootManager Function(String root, AreaLayout layout)? areas =
        _areaFactory;
    if (setup == null ||
        areas == null ||
        !await _hasLegacyData(setup.$1.legacyRoot)) {
      return run();
    }
    final (WindowsDataRootLocations at, InstanceLock instance) = setup;
    final MoveStart started = await _mover(at).startFromLegacy(
      instance: instance,
      legacyRoot: at.legacyRoot,
      destination: at.defaultRoot,
      rules: DestinationRules(
        source: at.legacyRoot,
        bootstrapFolder: at.bootstrapFolder,
        programFolder: _programFolder,
        defaultRoot: at.defaultRoot,
      ),
      volumes: _volumeFacts,
      sourceAreas: areas(at.legacyRoot, AreaLayout.legacy),
      destinationAreas: areas(at.defaultRoot, AreaLayout.dataRoot),
    );
    switch (started) {
      case MoveSwitched():
        // The restart into the read-only verification phase.
        return run();
      case MoveDestinationRefused(:final DestinationRefused refusal):
        _problem = SetupProblem(
          SetupProblemKind.destinationRefused,
          at.defaultRoot,
          destination: refusal.problem,
          detail: refusal.detail,
        );
      case MoveNotDone(recorded: true):
        // Recorded: the next run rolls it back.
        break;
      case MoveNotDone(:final String reason):
        _problem = SetupProblem(
          SetupProblemKind.moveFailed,
          at.legacyRoot,
          detail: reason,
        );
    }
    return run();
  }

  @override
  Future<StartupState> useLegacyForNow() async {
    final StartupState current = await run();
    if (current is! StartupSetupNeeded || current.legacyRoot == null) {
      return current;
    }
    // As before ADR-016, for this run only: nothing is written, and the
    // next start offers the move again.
    return StartupReady(
      root: current.legacyRoot!,
      layout: AreaLayout.legacy,
      instance: _instance,
      legacy: true,
    );
  }

  // --- Changing the data location ------------------------------------------

  /// The ready state a change can start from: a data root on Windows, in
  /// use, with no move recorded. Null otherwise.
  StartupReady? get _movable {
    final StartupReady? ready = _ready;
    if (ready == null ||
        ready.legacy ||
        _folders == null ||
        ready.instance == null ||
        !ready.instance!.isHeld) {
      return null;
    }
    return ready;
  }

  DestinationRules _rulesFor(
    WindowsDataRootLocations at,
    String source,
    List<String> vaultFolders,
  ) => DestinationRules(
    source: source,
    bootstrapFolder: at.bootstrapFolder,
    programFolder: _programFolder,
    defaultRoot: at.defaultRoot,
    vaultFolders: vaultFolders,
  );

  @override
  Future<SetupProblem?> checkNewLocation(
    String destination, {
    List<String> vaultFolders = const <String>[],
  }) async {
    final StartupReady? ready = _movable;
    if (ready == null) {
      return SetupProblem(SetupProblemKind.moveFailed, destination);
    }
    final WindowsDataRootLocations at = WindowsDataRootLocations.resolve(
      _folders!,
    ).locations!;
    final RootManifest manifest;
    try {
      manifest = await readRootManifest(ready.root);
    } on ManifestException catch (error) {
      return SetupProblem(
        SetupProblemKind.moveFailed,
        ready.root,
        detail: '$error',
      );
    }
    final DestinationCheck check = await checkDestination(
      destination,
      rules: _rulesFor(at, ready.root, vaultFolders),
      manifest: manifest,
      volumes: _volumeFacts,
    );
    return check is DestinationRefused
        ? SetupProblem(
            SetupProblemKind.destinationRefused,
            destination,
            destination: check.problem,
            detail: check.detail,
          )
        : null;
  }

  @override
  Future<StartupState> changeLocation(
    String destination, {
    required DataRootManager areas,
    List<String> vaultFolders = const <String>[],
    void Function(MoveProgress progress)? onProgress,
  }) async {
    final StartupReady? ready = _movable;
    if (ready == null) {
      return run();
    }
    final WindowsDataRootLocations at = WindowsDataRootLocations.resolve(
      _folders!,
    ).locations!;
    final InstanceLock instance = ready.instance!;
    final RecordRead<Bootstrap> read = await readRecord(
      File(at.bootstrapFile),
      Bootstrap.fromJson,
    );
    final RootLock? sourceLock = instance.roots
        .where((RootLock lock) => p.equals(lock.root, ready.root))
        .firstOrNull;
    if (read is! RecordFound<Bootstrap> || sourceLock == null) {
      _problem = SetupProblem(
        SetupProblemKind.moveFailed,
        ready.root,
        detail: 'the bootstrap is $read',
      );
      return run();
    }

    // Progress from the move's own steps.
    int files = 0;
    onProgress?.call(const MoveProgress(MovePhase.preparing));
    Future<void> progress(String step) async {
      switch (step) {
        case 'prepared':
          onProgress?.call(const MoveProgress(MovePhase.copying));
        case _ when step.startsWith('file:'):
          files++;
          onProgress?.call(MoveProgress(MovePhase.copying, filesCopied: files));
        case 'copied':
          onProgress?.call(
            MoveProgress(MovePhase.checking, filesCopied: files),
          );
        case 'validated':
          onProgress?.call(
            MoveProgress(MovePhase.switching, filesCopied: files),
          );
      }
      await _movesHook?.call(step);
    }

    final MoveStart started =
        await RootMover(
          bootstrapFile: at.bootstrapFile,
          defaultRoot: at.defaultRoot,
          syncDirectory: _sync,
          hook: progress,
          random: _random,
          now: _now,
        ).start(
          instance: instance,
          sourceLock: sourceLock,
          bootstrap: read.record,
          destination: destination,
          rules: _rulesFor(at, ready.root, vaultFolders),
          volumes: _volumeFacts,
          manager: areas,
        );
    switch (started) {
      case MoveSwitched():
        // The restart: the startup protocol again, which finds the move
        // switched and opens the new folder read-only to verify it.
        break;
      case MoveDestinationRefused(:final DestinationRefused refusal):
        _problem = SetupProblem(
          SetupProblemKind.destinationRefused,
          destination,
          destination: refusal.problem,
          detail: refusal.detail,
        );
      case MoveNotDone(recorded: true):
        // The next run rolls it back, and says so.
        break;
      case MoveNotDone(:final String reason):
        _problem = SetupProblem(
          SetupProblemKind.moveFailed,
          destination,
          detail: reason,
        );
    }
    return run();
  }

  @override
  Future<CleanupAttempt> retryCleanup() async {
    final KnownFolders? folders = _folders;
    final InstanceLock? instance = _instance;
    if (folders == null || instance == null || !instance.isHeld) {
      return CleanupAttempt.notNeeded;
    }
    final WindowsDataRootLocations at = WindowsDataRootLocations.resolve(
      folders,
    ).locations!;
    final RecordRead<Bootstrap> read = await readRecord(
      File(at.bootstrapFile),
      Bootstrap.fromJson,
    );
    final RootMove? move = read is RecordFound<Bootstrap>
        ? read.record.move
        : null;
    if (move == null || move.state != MoveState.complete) {
      return CleanupAttempt.notNeeded;
    }
    final RootLock? destination = instance.roots
        .where((RootLock lock) => p.equals(lock.root, move.destination.path))
        .firstOrNull;
    if (destination == null) {
      return CleanupAttempt.pending;
    }
    final MoveFinish finish = await _mover(at)
        .complete(move, instance: instance, destination: destination);
    return switch (finish) {
      MoveFinished(notes: final List<String> notes) when notes.isNotEmpty =>
        CleanupAttempt.oldFolderLeft,
      MoveFinished() => CleanupAttempt.done,
      _ => CleanupAttempt.pending,
    };
  }
}
