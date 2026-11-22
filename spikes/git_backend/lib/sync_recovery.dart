// M5 slice 7: a crash-recoverable sync step, independent of the provider.
//
// The pattern is ADR-013's (recoverable link updates): a durable record is
// written before anything changes, holding what is about to happen and the
// bytes needed to undo or finish it; every later transition updates the
// record; recovery reads the record and the actual state, and either
// finishes or rolls back. Re-running recovery is always safe.
//
// What the record holds: the sync's revisions, the planned file actions,
// and for each touched path its original bytes and its incoming bytes, as
// files beside the record (not in Git), so both versions survive whatever
// happens to the repository. The provider is reached only through
// [SyncRepository]; nothing here knows about Git.
//
// Transitions, each a named failure point in the tests:
//   prepared        record written; no file changed yet
//   applying        inside Plumo's exclusive storage step, between actions
//   applied         all files written
//   committed       merge commit created and anchored, branch not moved
//   advanced        branch moved to the commit
//   (record removed) done
//
// External modifications: a touched file whose bytes are neither the
// original nor the incoming version was changed by someone else (another
// editor). Recovery never overwrites it: it rolls back the files sync had
// applied, leaves that file alone, and keeps the record as `blocked`, a
// protected conflict for M6 with both versions kept.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/core/atomic_file.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

import 'sync_apply.dart';

/// The provider side of a sync step.
abstract interface class SyncRepository {
  String get name;

  /// The commit [ref] points to, or null.
  String? refTarget(String ref);

  /// Stages [paths] exactly as they are in the working tree (a missing file
  /// is staged as deleted).
  void stage(Set<String> paths);

  /// Puts [paths] in the index back to their state in [commit] (removing
  /// entries [commit] does not have), without touching the working tree.
  void resetIndex(Set<String> paths, String commit);

  /// Creates a commit of the staged tree with [parents], pointed to by
  /// [anchorRef] so it is reachable, and does not move any branch. Returns
  /// its ID.
  String createCommit({
    required List<String> parents,
    required String message,
    required String anchorRef,
  });

  /// Moves [ref] from [expected] to [next] only if it is still at
  /// [expected]. Returns whether it moved.
  bool advanceRef(String ref, {required String expected, required String next});

  void deleteRef(String ref);

  void close();
}

/// Raised by a failure hook to stop the process at a named point.
final class SimulatedCrash implements Exception {
  const SimulatedCrash(this.point);
  final String point;
  @override
  String toString() => 'SimulatedCrash($point)';
}

typedef FailurePoint = void Function(String point);
void _noFailure(String _) {}

enum RecordState { prepared, applied, committed, blocked }

/// One touched path: what it was, what it becomes.
final class TouchedPath {
  TouchedPath(this.path, this.original, this.incoming);
  final String path;

  /// Null: the path did not exist before (or does not exist afterwards).
  final Uint8List? original;
  final Uint8List? incoming;
}

final class SyncRecord {
  SyncRecord({
    required this.syncId,
    required this.state,
    required this.branch,
    required this.local,
    required this.remote,
    required this.paths,
    this.commit,
    this.blockedPaths = const <String>[],
  });

  final String syncId;
  final RecordState state;
  final String branch;
  final String local;
  final String remote;
  final List<TouchedPath> paths;
  final String? commit;
  final List<String> blockedPaths;

  String get anchorRef => 'refs/plumo/sync/$syncId';

  SyncRecord withState(
    RecordState s, {
    String? commit,
    List<String>? blockedPaths,
  }) => SyncRecord(
    syncId: syncId,
    state: s,
    branch: branch,
    local: local,
    remote: remote,
    paths: paths,
    commit: commit ?? this.commit,
    blockedPaths: blockedPaths ?? this.blockedPaths,
  );
}

/// Stores one record per vault: `record.json` plus the bytes of every
/// version under `versions/`, written before the record that names them.
/// Every file is written atomically (Plumo's `writeFileAtomically`).
final class SyncRecordStore {
  SyncRecordStore(this.dir);
  final Directory dir;

  File get _record => File(p.join(dir.path, 'record.json'));

  String _hash(Uint8List b) => sha256.convert(b).toString();

  Future<void> save(SyncRecord r) async {
    final Directory versions = Directory(p.join(dir.path, 'versions'))
      ..createSync(recursive: true);
    final List<Map<String, Object?>> paths = <Map<String, Object?>>[];
    for (final TouchedPath t in r.paths) {
      String? keep(Uint8List? b) {
        if (b == null) {
          return null;
        }
        final String h = _hash(b);
        final File f = File(p.join(versions.path, h));
        if (!f.existsSync()) {
          f.writeAsBytesSync(b, flush: true);
        }
        return h;
      }

      paths.add(<String, Object?>{
        'path': t.path,
        'original': keep(t.original),
        'incoming': keep(t.incoming),
      });
    }
    await writeFileAtomically(
      _record,
      utf8.encode(
        jsonEncode(<String, Object?>{
          'format': 1,
          'syncId': r.syncId,
          'state': r.state.name,
          'branch': r.branch,
          'local': r.local,
          'remote': r.remote,
          'commit': r.commit,
          'blocked': r.blockedPaths,
          'paths': paths,
        }),
      ),
    );
  }

  SyncRecord? load() {
    if (!_record.existsSync()) {
      return null;
    }
    final Map<String, Object?> j =
        jsonDecode(_record.readAsStringSync()) as Map<String, Object?>;
    Uint8List? bytes(Object? h) => h == null
        ? null
        : File(p.join(dir.path, 'versions', h as String)).readAsBytesSync();
    return SyncRecord(
      syncId: j['syncId']! as String,
      state: RecordState.values.byName(j['state']! as String),
      branch: j['branch']! as String,
      local: j['local']! as String,
      remote: j['remote']! as String,
      commit: j['commit'] as String?,
      blockedPaths: (j['blocked']! as List<Object?>).cast<String>(),
      paths: <TouchedPath>[
        for (final Map<String, Object?> e
            in (j['paths']! as List<Object?>).cast<Map<String, Object?>>())
          TouchedPath(
            e['path']! as String,
            bytes(e['original']),
            bytes(e['incoming']),
          ),
      ],
    );
  }

  /// Removes the record, then the versions it named.
  void delete() {
    if (_record.existsSync()) {
      _record.deleteSync();
    }
    final Directory v = Directory(p.join(dir.path, 'versions'));
    if (v.existsSync()) {
      v.deleteSync(recursive: true);
    }
  }
}

sealed class SyncResult {
  const SyncResult();
}

final class SyncCompleted extends SyncResult {
  const SyncCompleted(this.commit);
  final String commit;
  @override
  String toString() => 'completed at ${commit.substring(0, 8)}';
}

/// Nothing to do: no record.
final class NothingToRecover extends SyncResult {
  const NothingToRecover();
}

/// An expectation failed before anything was written (slice 6).
final class SyncNotStarted extends SyncResult {
  const SyncNotStarted(this.reason);
  final String reason;
}

/// Rolled back because other programs changed [paths]; their edits are
/// untouched, and the record is kept, blocked, with both versions.
final class SyncBlocked extends SyncResult {
  const SyncBlocked(this.paths);
  final List<String> paths;
  @override
  String toString() => 'blocked by external changes to $paths';
}

/// The branch is neither where the sync started nor at its commit: someone
/// else moved it. Nothing is changed; the record stays.
final class SyncInconsistent extends SyncResult {
  const SyncInconsistent(this.reason);
  final String reason;
  @override
  String toString() => 'inconsistent: $reason';
}

bool _same(Uint8List? a, Uint8List? b) {
  if (a == null || b == null) {
    return a == b;
  }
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

/// The paths a plan touches, with their original and incoming bytes.
List<TouchedPath> touchedPaths(ApplyPlan plan) => <TouchedPath>[
  for (final FileAction a in plan.actions)
    ...switch (a) {
      WriteFile(:final Uint8List bytes) => <TouchedPath>[
        TouchedPath(a.path, a.expected, bytes),
      ],
      DeleteFile() => <TouchedPath>[TouchedPath(a.path, a.expected, null)],
      MoveFile(:final String to, :final Uint8List bytes) => <TouchedPath>[
        TouchedPath(a.path, a.expected, null),
        TouchedPath(to, null, bytes),
      ],
    },
];

final class SyncRunner {
  SyncRunner({
    required this.storage,
    required this.repo,
    required this.records,
    this.fail = _noFailure,
  });

  final SerializedVaultStorage storage;
  final SyncRepository repo;
  final SyncRecordStore records;
  final FailurePoint fail;

  /// One sync step: record, apply, commit, advance, finish.
  Future<SyncResult> run({
    required String syncId,
    required String branch,
    required String local,
    required String remote,
    required ApplyPlan plan,
  }) async {
    if (records.load() != null) {
      throw StateError('a sync record exists; recover first');
    }
    final SyncRecord r = SyncRecord(
      syncId: syncId,
      state: RecordState.prepared,
      branch: branch,
      local: local,
      remote: remote,
      paths: touchedPaths(plan),
    );
    await records.save(r);
    fail('prepared');
    final String? notStarted = await _applyAll(r, checkFirst: true);
    if (notStarted != null) {
      records.delete();
      return SyncNotStarted(notStarted);
    }
    return _finish(r.withState(RecordState.applied));
  }

  /// Writes every touched path's incoming state through Plumo's storage in
  /// one exclusive step. With [checkFirst], every path must be in its
  /// original state, or nothing is written and the reason is returned.
  /// Paths already in their incoming state are skipped, which makes this
  /// safe to repeat.
  Future<String?> _applyAll(SyncRecord r, {required bool checkFirst}) {
    return storage.barrier<String?>((VaultStorage s) async {
      Future<Uint8List?> current(String path) async {
        final VaultPath vp = VaultPath.parse(path);
        return await s.stat(vp) == null ? null : await s.readBytes(vp);
      }

      if (checkFirst) {
        for (final TouchedPath t in r.paths) {
          if (!_same(await current(t.path), t.original)) {
            return '${t.path} changed since the merge input was read';
          }
        }
      }
      int step = 0;
      for (final TouchedPath t in r.paths) {
        final VaultPath vp = VaultPath.parse(t.path);
        if (_same(await current(t.path), t.incoming)) {
          continue;
        }
        if (t.incoming == null) {
          await s.delete(vp);
        } else {
          await _folders(s, vp);
          await s.writeBytes(vp, t.incoming!);
        }
        fail('applying:${step++}');
      }
      return null;
    });
  }

  /// Puts every touched path back to its original state, but only where it
  /// is in the incoming state (sync's own write); anything else is left.
  Future<void> _rollBack(SyncRecord r) {
    return storage.barrier<void>((VaultStorage s) async {
      for (final TouchedPath t in r.paths) {
        final VaultPath vp = VaultPath.parse(t.path);
        final Uint8List? now = await s.stat(vp) == null
            ? null
            : await s.readBytes(vp);
        if (!_same(now, t.incoming) || _same(now, t.original)) {
          continue;
        }
        if (t.original == null) {
          await s.delete(vp);
        } else {
          await _folders(s, vp);
          await s.writeBytes(vp, t.original!);
        }
      }
    });
  }

  Future<void> _folders(VaultStorage s, VaultPath file) async {
    VaultPath dir = VaultPath.root;
    for (final String seg in file.parent.segments) {
      dir = dir.child(seg);
      if (await s.stat(dir) == null) {
        await s.createDirectory(dir);
      }
    }
  }

  Set<String> _pathsOf(SyncRecord r) => <String>{
    for (final TouchedPath t in r.paths) t.path,
  };

  /// From `applied` on: commit, advance, finish.
  Future<SyncResult> _finish(SyncRecord applied) async {
    SyncRecord r = applied;
    if (r.state == RecordState.applied) {
      await records.save(r);
      fail('applied');
      repo.stage(_pathsOf(r));
      // A commit created before a crash may still be anchored; it is
      // replaced, never reused half-recorded.
      repo.deleteRef(r.anchorRef);
      final String commit = repo.createCommit(
        parents: <String>[r.local, r.remote],
        message: 'Sync ${r.syncId}',
        anchorRef: r.anchorRef,
      );
      fail('commit created');
      r = r.withState(RecordState.committed, commit: commit);
      await records.save(r);
      fail('committed');
    }
    final String? at = repo.refTarget(r.branch);
    if (at != r.commit) {
      if (at != r.local ||
          !repo.advanceRef(r.branch, expected: r.local, next: r.commit!)) {
        return SyncInconsistent(
          '${r.branch} is at ${at?.substring(0, 8)}, expected the sync start '
          'or its commit',
        );
      }
    }
    fail('advanced');
    repo.deleteRef(r.anchorRef);
    records.delete();
    fail('done');
    return SyncCompleted(r.commit!);
  }

  /// After a restart: finish or roll back whatever a record describes.
  /// Safe to repeat, and safe to interrupt and repeat.
  Future<SyncResult> recover() async {
    final SyncRecord? r = records.load();
    if (r == null) {
      return const NothingToRecover();
    }
    if (r.state == RecordState.blocked) {
      return SyncBlocked(r.blockedPaths);
    }
    final String? at = repo.refTarget(r.branch);
    if (r.state == RecordState.committed && at == r.commit) {
      // Crashed after moving the branch, before finishing the record.
      repo.deleteRef(r.anchorRef);
      records.delete();
      return SyncCompleted(r.commit!);
    }
    if (at != r.local) {
      return SyncInconsistent(
        '${r.branch} moved to ${at?.substring(0, 8)} during the sync',
      );
    }
    // Which touched paths are someone else's now?
    final List<String> external = <String>[];
    for (final TouchedPath t in r.paths) {
      final VaultPath vp = VaultPath.parse(t.path);
      final Uint8List? now = await storage.stat(vp) == null
          ? null
          : await storage.readBytes(vp);
      if (!_same(now, t.original) && !_same(now, t.incoming)) {
        external.add(t.path);
      }
    }
    if (external.isNotEmpty) {
      await _rollBack(r);
      // The index must match the start again for every touched path. It is
      // reset from the commit, not staged from disk, so the other program's
      // edit is never staged by sync.
      repo.resetIndex(_pathsOf(r), r.local);
      if (r.commit != null) {
        repo.deleteRef(r.anchorRef);
      }
      await records.save(
        r.withState(RecordState.blocked, blockedPaths: external),
      );
      return SyncBlocked(external);
    }
    if (r.state == RecordState.prepared) {
      await _applyAll(r, checkFirst: false);
    }
    // A commit created before the crash but not recorded is unreachable
    // only through the anchor, which is overwritten by the new one.
    return _finish(
      r.state == RecordState.committed ? r : r.withState(RecordState.applied),
    );
  }
}
