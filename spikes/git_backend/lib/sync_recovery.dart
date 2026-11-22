// M5 slice 7: a crash-recoverable sync step, independent of the provider.
//
// The pattern is ADR-013's (recoverable link updates): a durable record is
// written before anything changes, holding what is about to happen and the
// bytes needed to undo or finish it; every later transition updates the
// record; recovery reads the record and the actual state, and either
// finishes or rolls back. Re-running recovery is always safe.
//
// What the record holds: the sync's revisions, the planned file actions,
// for each touched path its original and incoming bytes (as files beside
// the record, not in Git, so both versions survive whatever happens to the
// repository), and the relocation offers pending when the sync began. The
// provider is reached only through [SyncRepository], and Plumo's own state
// (link-update journals, relocation offers) only through [SyncHooks];
// nothing here knows about Git.
//
// Transitions, each a named failure point in the tests:
//   prepared        record written; no file changed yet
//   applying:n      inside Plumo's exclusive storage step, between actions
//   applied         all files written
//   commit created  merge commit created and anchored, record not updated
//   committed       record updated; branch not moved
//   advanced        branch moved to the commit; offers not yet recounted
//   recounted       offers recounted and the report saved; record remains
//   done            record and anchor removed
//
// Link-update journals: an interrupted or unreadable journal blocks the
// sync. The check runs inside the same exclusive storage step that applies
// files, and again inside the one that stages and commits, so a link update
// can neither start between a check and the writes nor be committed half
// done.
//
// External modifications: a touched file whose bytes are neither the
// original nor the incoming version was changed by someone else. Sync never
// overwrites it: it rolls back its own writes, leaves that file alone, and
// keeps the record as `blocked`, a protected conflict for M6 with both
// versions kept.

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

/// Plumo's side of a sync step: its own state that a sync must respect.
abstract interface class SyncHooks {
  /// Why sync must not change anything now, or null. Called inside the
  /// exclusive storage step. Must fail safe: when the state cannot be
  /// determined, it returns a reason.
  Future<String?> blocker();

  /// The ids of the relocation offers pending now, each with how it stands.
  Future<Map<String, String>> pendingOffers();

  /// Counts the pending offers again from the current files, as on the
  /// next start: id to how it stands now. Safe to repeat.
  Future<Map<String, String>> recountOffers();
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
    required this.offersBefore,
    this.commit,
    this.blockedPaths = const <String>[],
  });

  final String syncId;
  final RecordState state;
  final String branch;
  final String local;
  final String remote;
  final List<TouchedPath> paths;

  /// The relocation offers pending when the sync began, and how they stood.
  final Map<String, String> offersBefore;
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
    offersBefore: offersBefore,
    commit: commit ?? this.commit,
    blockedPaths: blockedPaths ?? this.blockedPaths,
  );
}

/// What became of each relocation offer pending when the sync began:
/// `pending: <how it stands>`, `no longer offered: ...`, or `new: ...`.
/// Every offer appears; none is accepted or dropped without a line here.
typedef OfferReport = Map<String, String>;

/// Stores one record per vault: `record.json` plus the bytes of every
/// version under `versions/`, written before the record that names them,
/// and the last completed sync's offer report. Every file is written
/// atomically (Plumo's `writeFileAtomically`).
final class SyncRecordStore {
  SyncRecordStore(this.dir);
  final Directory dir;

  File get _record => File(p.join(dir.path, 'record.json'));
  File get _report => File(p.join(dir.path, 'last-report.json'));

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
          'offersBefore': r.offersBefore,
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
      offersBefore: (j['offersBefore']! as Map<String, Object?>)
          .cast<String, String>(),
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

  Future<void> saveReport(String syncId, OfferReport report) =>
      writeFileAtomically(
        _report,
        utf8.encode(
          jsonEncode(<String, Object?>{'syncId': syncId, 'offers': report}),
        ),
      );

  ({String syncId, OfferReport offers})? loadReport() {
    if (!_report.existsSync()) {
      return null;
    }
    final Map<String, Object?> j =
        jsonDecode(_report.readAsStringSync()) as Map<String, Object?>;
    return (
      syncId: j['syncId']! as String,
      offers: (j['offers']! as Map<String, Object?>).cast<String, String>(),
    );
  }

  /// Removes the record, then the versions it named. The report stays.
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
  const SyncCompleted(this.commit, this.offers);
  final String commit;
  final OfferReport offers;
  @override
  String toString() => 'completed at ${commit.substring(0, 8)}, offers $offers';
}

/// Nothing to do: no record.
final class NothingToRecover extends SyncResult {
  const NothingToRecover();
  @override
  String toString() => 'nothing to recover';
}

/// The sync did not change anything: [reason] (an unfinished link update,
/// or a file not in the expected state).
final class SyncNotStarted extends SyncResult {
  const SyncNotStarted(this.reason);
  final String reason;
  @override
  String toString() => 'not started: $reason';
}

/// The sync is half done and must wait: [reason]. Its record stays, and
/// recovery continues it once the reason is gone.
final class SyncWaiting extends SyncResult {
  const SyncWaiting(this.reason);
  final String reason;
  @override
  String toString() => 'waiting: $reason';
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

/// Why an exclusive step stopped without finishing.
sealed class _Stop {
  const _Stop(this.reason);
  final String reason;
}

final class _Blocked extends _Stop {
  const _Blocked(super.reason);
}

final class _Unexpected extends _Stop {
  const _Unexpected(super.reason);
}

final class SyncRunner {
  SyncRunner({
    required this.storage,
    required this.repo,
    required this.records,
    required this.hooks,
    this.fail = _noFailure,
  });

  final SerializedVaultStorage storage;
  final SyncRepository repo;
  final SyncRecordStore records;
  final SyncHooks hooks;
  final FailurePoint fail;

  /// One sync step: record, apply, commit, advance, recount, finish.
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
    // A cheap first look; the binding check is inside the exclusive step.
    final String? early = await hooks.blocker();
    if (early != null) {
      return SyncNotStarted(early);
    }
    final SyncRecord r = SyncRecord(
      syncId: syncId,
      state: RecordState.prepared,
      branch: branch,
      local: local,
      remote: remote,
      paths: touchedPaths(plan),
      offersBefore: await hooks.pendingOffers(),
    );
    await records.save(r);
    fail('prepared');
    final _Stop? stop = await _applyAll(r, checkFirst: true);
    if (stop != null) {
      records.delete();
      return SyncNotStarted(stop.reason);
    }
    return _finish(r.withState(RecordState.applied));
  }

  Future<Uint8List?> _current(VaultStorage s, String path) async {
    final VaultPath vp = VaultPath.parse(path);
    return await s.stat(vp) == null ? null : await s.readBytes(vp);
  }

  /// Writes every touched path's incoming state through Plumo's storage in
  /// one exclusive step, after the journal check. With [checkFirst], every
  /// path must be in its original state, or nothing is written. Paths
  /// already in their incoming state are skipped, so this is safe to
  /// repeat.
  Future<_Stop?> _applyAll(SyncRecord r, {required bool checkFirst}) {
    return storage.barrier<_Stop?>((VaultStorage s) async {
      final String? blocked = await hooks.blocker();
      if (blocked != null) {
        return _Blocked(blocked);
      }
      if (checkFirst) {
        for (final TouchedPath t in r.paths) {
          if (!_same(await _current(s, t.path), t.original)) {
            return _Unexpected(
              '${t.path} changed since the merge input was read',
            );
          }
        }
      }
      int step = 0;
      for (final TouchedPath t in r.paths) {
        final VaultPath vp = VaultPath.parse(t.path);
        if (_same(await _current(s, t.path), t.incoming)) {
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
        final Uint8List? now = await _current(s, t.path);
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

  /// Touched paths whose bytes are neither original nor incoming.
  Future<List<String>> _externallyChanged(SyncRecord r) async {
    final List<String> out = <String>[];
    for (final TouchedPath t in r.paths) {
      final Uint8List? now = await _current(storage, t.path);
      if (!_same(now, t.original) && !_same(now, t.incoming)) {
        out.add(t.path);
      }
    }
    return out;
  }

  /// Rolls back sync's own writes, resets the index, and keeps the record
  /// as blocked with both versions: a protected conflict for M6.
  Future<SyncResult> _block(SyncRecord r, List<String> external) async {
    await _rollBack(r);
    // The index must match the start again for every touched path. It is
    // reset from the commit, not staged from disk, so the other program's
    // edit is never staged by sync.
    repo.resetIndex(_pathsOf(r), r.local);
    repo.deleteRef(r.anchorRef);
    await records.save(
      r.withState(RecordState.blocked, blockedPaths: external),
    );
    return SyncBlocked(external);
  }

  /// From `applied` on: commit, advance, recount, finish.
  Future<SyncResult> _finish(SyncRecord applied) async {
    SyncRecord r = applied;
    if (r.state == RecordState.applied) {
      await records.save(r);
      fail('applied');
      // Staging and committing in one exclusive step, after the journal
      // check and a check that every touched path still holds what sync
      // wrote: a link update can never be committed half done.
      final Object outcome = await storage.barrier<Object>((
        VaultStorage s,
      ) async {
        final String? blocked = await hooks.blocker();
        if (blocked != null) {
          return _Blocked(blocked);
        }
        for (final TouchedPath t in r.paths) {
          if (!_same(await _current(s, t.path), t.incoming)) {
            return _Unexpected('${t.path} changed after sync wrote it');
          }
        }
        repo.stage(_pathsOf(r));
        // A commit created before a crash may still be anchored; it is
        // replaced, never reused half-recorded.
        repo.deleteRef(r.anchorRef);
        return repo.createCommit(
          parents: <String>[r.local, r.remote],
          message: 'Sync ${r.syncId}',
          anchorRef: r.anchorRef,
        );
      });
      switch (outcome) {
        case _Blocked(:final String reason):
          return SyncWaiting(reason);
        case _Unexpected():
          return _block(r, await _externallyChanged(r));
      }
      fail('commit created');
      r = r.withState(RecordState.committed, commit: outcome as String);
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
    return _recountAndClose(r);
  }

  /// Counts the offers again, saves the report, then removes the record.
  /// Safe to repeat: the recount reads only current files, and the report
  /// is derived from the record's list of offers before the sync.
  Future<SyncResult> _recountAndClose(SyncRecord r) async {
    final Map<String, String> after = await hooks.recountOffers();
    final OfferReport report = <String, String>{
      for (final MapEntry<String, String> before in r.offersBefore.entries)
        before.key: after.containsKey(before.key)
            ? 'pending: ${after[before.key]}'
            : 'no longer offered, no broken links left (was: '
                  '${before.value})',
      for (final MapEntry<String, String> now in after.entries)
        if (!r.offersBefore.containsKey(now.key)) now.key: 'new: ${now.value}',
    };
    await records.saveReport(r.syncId, report);
    fail('recounted');
    repo.deleteRef(r.anchorRef);
    records.delete();
    fail('done');
    return SyncCompleted(r.commit!, report);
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
      // Crashed after moving the branch: only the recount and cleanup are
      // left. They change no note and no repository state.
      return _recountAndClose(r);
    }
    if (at != r.local) {
      return SyncInconsistent(
        '${r.branch} moved to ${at?.substring(0, 8)} during the sync',
      );
    }
    final String? blocked = await hooks.blocker();
    if (blocked != null) {
      return SyncWaiting(blocked);
    }
    final List<String> external = await _externallyChanged(r);
    if (external.isNotEmpty) {
      return _block(r, external);
    }
    if (r.state == RecordState.prepared) {
      final _Stop? stop = await _applyAll(r, checkFirst: false);
      if (stop != null) {
        return SyncWaiting(stop.reason);
      }
    }
    return _finish(
      r.state == RecordState.committed ? r : r.withState(RecordState.applied),
    );
  }
}
