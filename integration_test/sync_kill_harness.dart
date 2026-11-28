/// The real-kill matrix for a sync step (M6, slice 12), built as a release
/// app on its own: `flutter build windows --release -t <this file>` or
/// `flutter build apk --release -t <this file>`. Driven by
/// `tools/run_kill_matrix.dart`, which launches it until it says it is done.
///
/// Each launch first verifies the case the previous launch was killed in:
/// recovery on start, then syncs until both devices converge, and the
/// checks below. Then it sets up a fresh case for the next kill point and
/// runs device B's step, which kills its own process with SIGKILL (on
/// Windows, TerminateProcess) when it reaches that point: no `finally`, no
/// flush, no exit handler. Nothing is simulated except where the kill
/// lands, which is chosen at the step's named points (doc 18, "States").
///
/// Two matrices, each point named by its matrix:
/// - `sync/`: device A rewrites a note, edits another, adds one, and
///   deletes one; device B rewrites the first note too (a conflict) and
///   edits the second elsewhere (a clean merge). So B's step writes conflict
///   data, a merged note, a new note, and a deletion, in ADR-018's order.
/// - `resolve/`: after that step, B keeps one version of the conflict
///   (ADR-018, section 7): its own changes, the removed version's object,
///   the event, and the file changes.
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/features/sync/application/conflict_state.dart';
import 'package:plumo/features/sync/application/sync_enabler.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/domain/conflict_data.dart';
import 'package:plumo/features/sync/domain/conflict_resolution.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/sync_record.dart';
import 'package:plumo/features/sync/domain/sync_scope.dart';

import '../test/features/sync/support/sync_fixture.dart';

const String _tag = 'PLUMO-KILL';

void _log(String line) {
  // Read by the driver from logcat on Android; Windows reads the state.
  // ignore: avoid_print
  print('$_tag $line');
}

void _write(String root, String path, String text) {
  final File f = File(p.join(root, path));
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(text);
}

void _delete(String root, String path) => File(p.join(root, path)).deleteSync();

String _read(String root, String path) =>
    File(p.join(root, path)).readAsStringSync();

/// The synced files under [root], path to base64 bytes, sorted by path:
/// listing order differs between file systems and folders.
SplayTreeMap<String, String> _synced(String root) =>
    SplayTreeMap<String, String>.of(_listed(root));

Map<String, String> _listed(String root) => <String, String>{
  for (final FileSystemEntity e in Directory(
    root,
  ).listSync(recursive: true).whereType<File>())
    if (isSyncedPath(p.relative(e.path, from: root).replaceAll(r'\', '/')))
      p.relative(e.path, from: root).replaceAll(r'\', '/'): base64Encode(
        (e as File).readAsBytesSync(),
      ),
};

/// The two devices of one case, rebuilt over the same folders by every
/// launch: the fixture names devices and their IDs in creation order.
({SyncFixture fixture, SyncDevice a, SyncDevice b}) _devices(String dir) {
  final SyncFixture fixture = SyncFixture(dir);
  return (fixture: fixture, a: fixture.device('a'), b: fixture.device('b'));
}

Future<SyncBinding> _bindingOf(SyncDevice d) async =>
    (await d.bindings.load()).bindings.single;

/// A fresh case in [dir], up to B's step.
Future<({SyncDevice b, SyncBinding bound})> _setUp(String dir) async {
  if (Directory(dir).existsSync()) {
    Directory(dir).deleteSync(recursive: true);
  }
  Directory(dir).createSync(recursive: true);
  final (:fixture, :a, :b) = _devices(dir);
  _write(a.folder, 'Plan.md', 'plan\n');
  _write(a.folder, 'Merge.md', 'one\ntwo\nthree\nfour\nfive\n');
  _write(a.folder, 'Gone.md', 'gone\n');
  _write(a.folder, 'Keep.md', 'keep\n');
  _write(a.folder, 'Other.md', 'other\n');
  final SyncEnabled up = await a.enabler.enableWithUpload(
    vault: a.vault,
    storage: a.storage,
    remoteUrl: fixture.remote,
  ) as SyncEnabled;
  await b.enabler.enableWithDownload(
    vault: b.vault,
    storage: b.storage,
    vaultId: up.binding.vaultId,
    remoteUrl: fixture.remote,
  );
  _write(a.folder, 'Plan.md', 'A rewrote the plan\n');
  _write(a.folder, 'Merge.md', 'one, A\ntwo\nthree\nfour\nfive\n');
  _write(a.folder, 'Added.md', 'added on A\n');
  _delete(a.folder, 'Gone.md');
  final SyncOutcome sent = await a.step().run(await _bindingOf(a));
  if (sent is! SyncDone) {
    throw StateError('A could not sync: $sent');
  }
  _write(b.folder, 'Plan.md', 'B rewrote the plan\n');
  _write(b.folder, 'Merge.md', 'one\ntwo\nthree\nfour\nfive, B\n');
  return (b: b, bound: await _bindingOf(b));
}

/// A fresh case in [dir] whose conflict B recorded, up to B's resolution:
/// the conflict, and the version B keeps (the one in its copy).
Future<
  ({SyncDevice b, SyncBinding bound, ConflictRecord record, String chosen})
>
_setUpResolution(String dir) async {
  final (:b, :bound) = await _setUp(dir);
  final SyncOutcome recorded = await b.step().run(bound);
  if (recorded is! SyncDone) {
    throw StateError('B could not sync: $recorded');
  }
  final ConflictRecord record = (await readConflictState(b.storage))
      .unresolved
      .single;
  return (
    b: b,
    bound: await _bindingOf(b),
    record: record,
    chosen: _read(b.folder, record.copy!.path!),
  );
}

Future<SyncOutcome> _resolve(
  SyncDevice b,
  SyncBinding bound,
  ConflictRecord record,
  String chosen, {
  FailurePoint? fail,
}) {
  final ResolutionPlan plan = keepVersion(
    record,
    'Plan.md',
    Uint8List.fromList(utf8.encode(chosen)),
  );
  return b
      .step(fail: fail)
      .resolve(
        bound,
        conflictId: record.conflictId,
        choice: plan.choice,
        outcome: plan.outcome,
      );
}

/// After a kill in a resolution: recovery, the resolution again if it was
/// rolled back, then syncs until both converge, and the checks.
Future<String?> _verifyResolution(String dir, String chosen) async {
  final (fixture: _, :a, :b) = _devices(dir);
  final SyncBinding bound = await _bindingOf(b);
  final SyncOutcome recovered = await b.step().recover(bound);
  if (recovered is! RecoveryCompleted && recovered is! NothingToRecover) {
    return 'recovery: $recovered';
  }
  final ConflictState mid = await readConflictState(b.storage);
  if (mid.unresolved.isNotEmpty) {
    // Rolled back before anything was durable: the user resolves again.
    final SyncOutcome again = await _resolve(
      b,
      await _bindingOf(b),
      mid.unresolved.single,
      chosen,
    );
    if (again is! SyncDone) {
      return 'resolving again: $again';
    }
  }
  for (final SyncDevice d in <SyncDevice>[b, a, b, a]) {
    final SyncOutcome o = await d.step().run(await _bindingOf(d));
    if (o is! SyncDone) {
      return 'sync of ${d.name}: $o';
    }
  }
  if (jsonEncode(_synced(a.folder)) != jsonEncode(_synced(b.folder))) {
    return 'the devices differ';
  }
  for (final SyncDevice d in <SyncDevice>[a, b]) {
    final ConflictState s = await readConflictState(d.storage);
    if (s.unresolved.isNotEmpty) {
      return '${d.name} still has the conflict';
    }
    if (s.events.length != 1) {
      return '${d.name} has ${s.events.length} resolution events, not 1';
    }
    for (final FileRef gone in s.events.single.removed) {
      if (await readConflictObject(d.storage, gone.hash) == null) {
        return '${d.name} lost the removed version ${gone.path}';
      }
    }
    if (_read(d.folder, 'Plan.md') != chosen) {
      return '${d.name}: Plan.md is not the kept version';
    }
  }
  if (await b.records.load(bound.bindingId) is! NoRecord) {
    return 'a record is left';
  }
  return null;
}

/// After a kill: recovery, then syncs until both converge, and the checks.
/// Null when every check holds, else what failed.
Future<String?> _verify(String dir) async {
  final (fixture: _, :a, :b) = _devices(dir);
  final SyncBinding bound = await _bindingOf(b);
  final SyncOutcome recovered = await b.step().recover(bound);
  if (recovered is! RecoveryCompleted && recovered is! NothingToRecover) {
    return 'recovery: $recovered';
  }
  for (final SyncDevice d in <SyncDevice>[b, a, b, a]) {
    final SyncOutcome o = await d.step().run(await _bindingOf(d));
    if (o is! SyncDone) {
      return 'sync of ${d.name}: $o';
    }
  }
  final SplayTreeMap<String, String> onA = _synced(a.folder);
  final SplayTreeMap<String, String> onB = _synced(b.folder);
  if (jsonEncode(onA) != jsonEncode(onB)) {
    final String? content = onA.keys
        .where((String k) => onB.containsKey(k) && onA[k] != onB[k])
        .firstOrNull;
    return 'the devices differ: ${onA.keys.toSet().difference(onB.keys.toSet())} '
        '${onB.keys.toSet().difference(onA.keys.toSet())} ${content ?? ''}';
  }
  final ConflictState conflicts = await readConflictState(b.storage);
  if (conflicts.unresolved.length != 1) {
    return '${conflicts.unresolved.length} conflicts, not 1';
  }
  final String copy = conflicts.unresolved.single.copy!.path!;
  final Set<String> plans = <String>{
    _read(b.folder, 'Plan.md'),
    _read(b.folder, copy),
  };
  if (!plans.containsAll(<String>[
    'A rewrote the plan\n',
    'B rewrote the plan\n',
  ])) {
    return 'a version of Plan.md is lost: $plans';
  }
  if (_read(b.folder, 'Merge.md') != 'one, A\ntwo\nthree\nfour\nfive, B\n') {
    return 'Merge.md: ${_read(b.folder, 'Merge.md')}';
  }
  if (_read(b.folder, 'Added.md') != 'added on A\n') {
    return 'Added.md';
  }
  if (File(p.join(b.folder, 'Gone.md')).existsSync()) {
    return 'Gone.md came back';
  }
  if (await b.records.load(bound.bindingId) is! NoRecord) {
    return 'a record is left';
  }
  return null;
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final String root = args.isNotEmpty
      ? args.first
      : p.join((await getApplicationSupportDirectory()).path, 'kill-matrix');
  Directory(root).createSync(recursive: true);
  final File stateFile = File(p.join(root, 'state.json'));
  final Map<String, Object?> state = stateFile.existsSync()
      ? jsonDecode(stateFile.readAsStringSync()) as Map<String, Object?>
      : <String, Object?>{'next': 0, 'results': <String, Object?>{}};
  final Map<String, Object?> results =
      state['results']! as Map<String, Object?>;
  void save() {
    final File tmp = File('${stateFile.path}.tmp');
    tmp.writeAsStringSync(jsonEncode(state), flush: true);
    tmp.renameSync(stateFile.path);
  }

  try {
    // 1. The case the last launch was killed in.
    if (state['pending'] case final String point) {
      final String? failed = point.startsWith('resolve/')
          ? await _verifyResolution(
              p.join(root, 'case'),
              state['chosen']! as String,
            )
          : await _verify(p.join(root, 'case'));
      results[point] = failed ?? 'PASS';
      _log('$point ${failed ?? 'PASS'}');
      state['pending'] = null;
      save();
    }

    // 2. The points each matrix passes, from one uninterrupted run each.
    if (state['points'] == null) {
      final List<String> sync = <String>[];
      final (:b, :bound) = await _setUp(p.join(root, 'dry'));
      final SyncOutcome dry = await b
          .step(fail: (String at) => sync.add('sync/$at'))
          .run(bound);
      if (dry is! SyncDone) {
        throw StateError('the uninterrupted step: $dry');
      }
      final List<String> resolve = <String>[];
      final r = await _setUpResolution(p.join(root, 'dry'));
      final SyncOutcome resolved = await _resolve(
        r.b,
        r.bound,
        r.record,
        r.chosen,
        fail: (String at) => resolve.add('resolve/$at'),
      );
      if (resolved is! SyncDone) {
        throw StateError('the uninterrupted resolution: $resolved');
      }
      state['points'] = <String>[...sync, ...resolve];
      _log('points ${sync.join(',')}');
      _log('points ${resolve.join(',')}');
      save();
    }

    // 3. The next point: a fresh case, killed there.
    final List<Object?> points = state['points']! as List<Object?>;
    final int next = state['next']! as int;
    if (next >= points.length) {
      final int passed = results.values
          .where((Object? r) => r == 'PASS')
          .length;
      state['done'] = true;
      save();
      _log('DONE $passed/${points.length}');
      exit(0);
    }
    final String point = points[next]! as String;
    final String at = point.substring(point.indexOf('/') + 1);
    void killAt(String reached) {
      if (reached == at) {
        Process.killPid(pid, ProcessSignal.sigkill);
        // Not reached: the process is gone.
        sleep(const Duration(seconds: 30));
      }
    }

    if (point.startsWith('resolve/')) {
      final r = await _setUpResolution(p.join(root, 'case'));
      state['next'] = next + 1;
      state['pending'] = point;
      state['chosen'] = r.chosen;
      save();
      _log('killing at $point');
      await _resolve(r.b, r.bound, r.record, r.chosen, fail: killAt);
    } else {
      final (:b, :bound) = await _setUp(p.join(root, 'case'));
      state['next'] = next + 1;
      state['pending'] = point;
      save();
      _log('killing at $point');
      // ABI, so that a log shows where the step ran (android_arm64 under
      // the emulator's translation).
      _log('abi ${Abi.current()}');
      await b.step(fail: killAt).run(bound);
    }
    results[point] = 'NOT REACHED';
    state['pending'] = null;
    save();
    _log('$point NOT REACHED');
    exit(0);
  } on Object catch (error, stack) {
    state['error'] = '$error\n$stack';
    save();
    _log('ERROR $error');
    exit(2);
  }
}
