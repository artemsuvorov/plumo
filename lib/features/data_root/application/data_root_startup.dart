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
import '../data/data_root_locks.dart';
import '../domain/data_area.dart';
import '../domain/data_root_records.dart';
import '../domain/known_folders.dart';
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

  @override
  String toString() =>
      'StartupReady($root${legacy ? ', legacy' : ''}'
      '${notice == null ? '' : ', $notice'})';
}

/// What startup tells the user about a root change it finished.
enum MoveNotice {
  /// The move was undone: the original data folder is in use, unchanged.
  undone,

  /// The new data folder is in use; the old one is not deleted yet and
  /// will be at a later start.
  cleanupPending,
}

/// A root change switched to [root] and it is in the read-only
/// verification phase (ADR-016, section 7, step 4): its stores are built
/// closed, and nothing writes until every area passes.
final class StartupVerifying extends StartupState {
  const StartupVerifying({
    required this.root,
    required this.layout,
    required this.move,
    this.instance,
    this.locks,
  });

  final String root;
  final AreaLayout layout;
  final RootMove move;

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
  });

  final String defaultRoot;
  final bool defaultRootFound;

  @override
  String toString() =>
      'StartupSetupNeeded($defaultRoot, found: $defaultRootFound)';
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

  /// Sets up a new, empty data root at the default location, as the user
  /// explicitly chose, then runs again.
  Future<StartupState> setUpDefaultRoot();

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
  }) : _folders = knownFolders,
       _support = null,
       _sync = syncDirectory,
       _random = randomSource,
       _now = now ?? DateTime.now,
       _movesHook = moveHook;

  /// Android: the app's support directory, as it is.
  DataRootStartup.android({required Future<String> Function() supportDirectory})
    : _folders = null,
      _support = supportDirectory,
      _sync = null,
      _random = null,
      _now = DateTime.now,
      _movesHook = null;

  final KnownFolders? _folders;
  final Future<String> Function()? _support;
  final DirectorySync? _sync;
  final Random? _random;
  final DateTime Function() _now;
  final StepHook? _movesHook;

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
    _verifying = null;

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

  /// No bootstrap: look, create nothing, and let the user choose. A
  /// Roaming folder of an earlier version keeps being used as it is
  /// until its data is moved (ADR-016, section 8).
  Future<StartupState> _withoutBootstrap(WindowsDataRootLocations at) async {
    final bool defaultFound = await _isMarkedRoot(at.defaultRoot);
    if (!defaultFound && await _hasLegacyData(at.legacyRoot)) {
      return StartupReady(
        root: at.legacyRoot,
        layout: AreaLayout.legacy,
        instance: _instance,
        legacy: true,
      );
    }
    return StartupSetupNeeded(
      defaultRoot: at.defaultRoot,
      defaultRootFound: defaultFound,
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
    _notice = null;
    return StartupReady(
      root: root,
      layout: AreaLayout.dataRoot,
      instance: instance,
      notice: notice,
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
    _notice = null;
    return StartupReady(
      root: root,
      layout: AreaLayout.dataRoot,
      instance: instance,
      notice: finish is MoveFinished ? null : MoveNotice.cleanupPending,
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
    if (verifying == null || locks == null || instance == null || at == null) {
      return run();
    }
    _verifying = null;
    final RootMover mover = _mover(at);
    if (passed) {
      final MoveFinish finish = await mover.complete(
        verifying.move,
        instance: instance,
        destination: locks.destination,
        source: locks.source,
      );
      _notice = finish is MoveFinished ? null : MoveNotice.cleanupPending;
    } else {
      final MoveFinish finish = await mover.rollBack(
        verifying.move,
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

  @override
  Future<StartupState> setUpDefaultRoot() async {
    final StartupState current = await run();
    if (current is! StartupSetupNeeded || current.defaultRootFound) {
      // Only from setup, and never over a root that is already there.
      return current;
    }
    final Directory root = Directory(current.defaultRoot);
    if (await root.exists() && !await root.list().isEmpty) {
      // Something else is in the default folder: it is not used.
      return StartupNotADataRoot(root.path);
    }
    final RootId id = RootId.generate(_random);
    try {
      await root.create();
      await _sync?.call(root.parent);
      await writeRecord(
        File(p.join(root.path, DataRootFileNames.marker)),
        DataRootMarker(rootId: id, createdAt: _now().toUtc()).toJson(),
        syncDirectory: _sync,
      );
      // The bootstrap last: until it exists, no start uses the new root.
      await writeRecord(
        File(p.join(root.parent.path, DataRootFileNames.bootstrap)),
        Bootstrap(mode: RootMode.standard, rootId: id).toJson(),
        syncDirectory: _sync,
      );
    } on FileSystemException catch (error) {
      return StartupRootInaccessible(root.path, error.message);
    }
    return run();
  }
}
