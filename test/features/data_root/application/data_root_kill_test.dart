// Real process termination during a data-root move (ADR-016, sections 4
// and 7): a child Plumo process runs the move and is terminated at every
// persisted step, and at random moments; recovery then runs in fresh
// processes. Windows only: TerminateProcess ends the child with no
// unwinding, no finally blocks, and no flushing of its own.
//
// What this proves, and what it does not: a crash or kill at any moment
// leaves records from which the next start recovers, because every
// record is written to a temporary file, flushed, and renamed. It does
// not prove survival of a power loss, which can also lose renames the
// file system had not yet made durable; Windows offers no directory sync
// (ADR-013, section 10). Power loss is simulated elsewhere by stopping at
// step boundaries only.
@TestOn('windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/application/data_root_startup.dart';
import 'package:plumo/features/data_root/data/data_root_files.dart';
import 'package:plumo/features/data_root/data/root_manifest_reader.dart';
import 'package:plumo/features/data_root/domain/data_root_records.dart';
import 'package:plumo/features/data_root/domain/known_folders.dart';
import 'package:plumo/features/data_root/domain/root_manifest.dart';
import 'package:plumo/features/data_root/domain/volume_facts.dart';

import '../../../support/lock_child_process.dart';

final class _Folders implements KnownFolders {
  _Folders(this.local, this.roaming);

  final String local;
  final String roaming;

  @override
  KnownFolderLookup lookup(KnownFolder folder) => KnownFolderFound(
    folder,
    folder == KnownFolder.localAppData ? local : roaming,
  );
}

final class _Volumes implements VolumeInspector {
  @override
  Future<VolumeFacts> inspect(String folder) async => const VolumeFacts(
    kind: DriveKind.fixed,
    fileSystem: 'NTFS',
    freeBytes: 1 << 40,
  );
}

late String _kernel;

/// A child Plumo process running the move code.
final class _Child {
  _Child._(this._process, this._lines);

  final Process _process;
  final StreamIterator<String> _lines;
  final List<String> steps = <String>[];

  static Future<_Child> start(Map<String, Object?> config) async {
    final Process process = await Process.start(dartExecutable(), <String>[
      _kernel,
      jsonEncode(config),
    ]);
    unawaited(process.stderr.transform(utf8.decoder).forEach(stderr.write));
    return _Child._(
      process,
      StreamIterator<String>(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      ),
    );
  }

  /// Reads until [event] (or a step named [step]); returns that line.
  Future<Map<String, Object?>> until({String? event, String? step}) async {
    while (await _lines.moveNext()) {
      final Map<String, Object?> line =
          jsonDecode(_lines.current) as Map<String, Object?>;
      if (line['step'] case final String s) {
        steps.add(s);
      }
      if ((event != null && line['event'] == event) ||
          (step != null && line['step'] == step)) {
        return line;
      }
    }
    throw StateError('the child ended first; steps: $steps');
  }

  /// TerminateProcess: the child stops where it is.
  Future<void> kill() async {
    _process.kill(ProcessSignal.sigkill);
    await _process.exitCode;
  }

  Future<int> get exitCode => _process.exitCode;
}

void main() {
  late Directory temp;
  late _Folders folders;
  late WindowsDataRootLocations at;
  late String program;
  late String first;
  late String second;
  late RootManifest content;
  late Bootstrap original;
  final List<DataRootStartup> started = <DataRootStartup>[];

  setUpAll(() async {
    await LockChild.compile();
    final Directory build = Directory.systemTemp.createTempSync(
      'plumo_move_child_',
    );
    _kernel = p.join(build.path, 'child.dill');
    final ProcessResult compiled = await Process.run(dartExecutable(), <String>[
      'compile',
      'kernel',
      'test/support/data_root_move_child.dart',
      '-o',
      _kernel,
    ]);
    expect(compiled.exitCode, 0, reason: '${compiled.stderr}');
    addTearDown(() => build.deleteSync(recursive: true));
  });

  setUp(() async {
    temp = Directory(
      Directory.systemTemp
          .createTempSync('plumo_kill_')
          .resolveSymbolicLinksSync(),
    );
    final String local = p.join(temp.path, 'Local');
    Directory(local).createSync();
    Directory(p.join(temp.path, 'Roaming')).createSync();
    program = p.join(temp.path, 'Program');
    Directory(program).createSync();
    folders = _Folders(local, p.join(temp.path, 'Roaming'));
    at = WindowsDataRootLocations(
      localAppData: local,
      roamingAppData: folders.roaming,
    );
    first = p.join(temp.path, 'First');
    second = p.join(temp.path, 'Second');
    final RootId id = RootId('0123456789abcdef0123456789abcdef');
    Directory(first).createSync();
    await writeRecord(
      File(p.join(first, DataRootFileNames.marker)),
      DataRootMarker(rootId: id, createdAt: DateTime.utc(2026)).toJson(),
    );
    void write(String relative, List<int> bytes) {
      File(p.joinAll(<String>[first, ...relative.split('/')]))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes);
    }

    write('vaults/registry.json', utf8.encode('{"version":1,"vaults":[]}'));
    write('settings/settings.json', utf8.encode('{"version":1}'));
    write('workspace/ж.json', utf8.encode('{}'));
    // Several chunks, so a kill can land between two of them.
    final Random random = Random(7);
    write(
      'indexes/v/index.sqlite',
      List<int>.generate(3 * (1 << 20) + 11, (_) => random.nextInt(256)),
    );
    content = await readRootManifest(first);
    Directory(at.bootstrapFolder).createSync(recursive: true);
    original = Bootstrap(mode: RootMode.custom, customPath: first, rootId: id);
    await writeRecord(File(at.bootstrapFile), original.toJson());
  });

  tearDown(() async {
    for (final DataRootStartup s in started) {
      await s.release();
    }
    started.clear();
    temp.deleteSync(recursive: true);
  });

  Map<String, Object?> config(String op, {String? pauseAt, bool? passed}) =>
      <String, Object?>{
        'local': folders.local,
        'roaming': folders.roaming,
        'program': program,
        'op': op,
        'destination': second,
        'passed': ?passed,
        'pauseAt': ?pauseAt,
      };

  /// Waits until a killed process's locks are free: Windows releases them
  /// after a delay that depends on system load.
  Future<void> released() async {
    for (final String lockFile in <String>[
      at.instanceLockFile,
      p.join(first, DataRootFileNames.rootLock),
      p.join(second, DataRootFileNames.rootLock),
    ]) {
      if (!File(lockFile).existsSync()) {
        continue;
      }
      final DateTime giveUp = DateTime.now().add(const Duration(seconds: 10));
      while (true) {
        final RandomAccessFile handle = await File(lockFile)
            .open(mode: FileMode.append);
        try {
          await handle.lock(FileLock.exclusive);
          await handle.unlock();
          break;
        } on FileSystemException {
          if (DateTime.now().isAfter(giveUp)) {
            rethrow;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        } finally {
          await handle.close();
        }
      }
    }
  }

  /// This test's own fresh start, as a new Plumo process would make.
  Future<DataRootStartup> fresh() async {
    for (final DataRootStartup s in started) {
      await s.release();
    }
    started.clear();
    final DataRootStartup s = DataRootStartup.windows(
      knownFolders: folders,
      volumes: _Volumes(),
      programFolder: program,
    );
    started.add(s);
    return s;
  }

  Future<Bootstrap> bootstrap() async => (await readRecord(
    File(at.bootstrapFile),
    Bootstrap.fromJson,
  ) as RecordFound<Bootstrap>).record;

  /// The original is in use, as it was, and nothing of the move is left
  /// that could stop it being used.
  Future<void> expectOnFirst(StartupState state) async {
    expect(
      state,
      isA<StartupReady>().having((StartupReady r) => r.root, 'root', first),
    );
    expect(await bootstrap(), original);
    expect(content.differencesFrom(await readRootManifest(first)), isEmpty);
    expect(File(p.join(first, DataRootFileNames.lease)).existsSync(), isFalse);
    if (Directory(second).existsSync()) {
      expect(
        Directory(second).listSync().map((e) => p.basename(e.path)),
        everyElement(DataRootFileNames.rootLock),
      );
    }
  }

  /// The new folder is in use with all the data, and the original is gone.
  Future<void> expectOnSecond(StartupState state) async {
    expect(
      state,
      isA<StartupReady>().having((StartupReady r) => r.root, 'root', second),
    );
    final Bootstrap now = await bootstrap();
    expect(now.move, isNull);
    expect(now.customPath, second);
    expect(content.differencesFrom(await readRootManifest(second)), isEmpty);
    expect(File(p.join(second, DataRootFileNames.lease)).existsSync(), isFalse);
    expect(Directory(first).existsSync(), isFalse);
  }

  /// Kills a child running [op] at [step], then recovers twice: in this
  /// process, and then in another real one, which must find nothing left
  /// to do differently.
  Future<StartupState> killAt(String op, String step, {bool? passed}) async {
    final _Child child = await _Child.start(
      config(op, pauseAt: step, passed: passed),
    );
    await child.until(event: 'paused');
    await child.kill();
    await released();
    final StartupState recovered = await (await fresh()).run();
    return recovered;
  }

  Future<String> recoverInAnotherProcess() async {
    for (final DataRootStartup s in started) {
      await s.release();
    }
    started.clear();
    final _Child child = await _Child.start(config('run'));
    final Map<String, Object?> done = await child.until(event: 'done');
    expect(await child.exitCode, 0);
    return done['state']! as String;
  }

  /// Runs a whole move to the verification phase in a child process.
  Future<void> switchedByChild() async {
    final _Child child = await _Child.start(config('change'));
    final Map<String, Object?> done = await child.until(event: 'done');
    expect(done['state'], 'StartupVerifying');
    expect(await child.exitCode, 0);
  }

  group('killed while starting the move', () {
    for (final String step in <String>[
      'destinationReady',
      'recorded',
      'prepared',
      'destinationLease',
      'sourceLease',
      'manifest',
      'folder:indexes',
      'file:indexes/v/index.sqlite',
      'chunk:indexes/v/index.sqlite',
      'copied',
      'sourceRechecked',
      'destinationChecked',
      'marker',
      'validated',
    ]) {
      test('at $step: the next start keeps the original', () async {
        await expectOnFirst(await killAt('change', step));
        expect(await recoverInAnotherProcess(), 'StartupReady');
        await expectOnFirst(await (await fresh()).run());
      });
    }

    test('right after the switch: the next start verifies the copy', () async {
      expect(await killAt('change', 'switched'), isA<StartupVerifying>());
      // A real separate process gets the same verification phase.
      expect(await recoverInAnotherProcess(), 'StartupVerifying');
      final DataRootStartup s = await fresh();
      expect(await s.run(), isA<StartupVerifying>());
      await expectOnSecond(await s.finishVerification(passed: true));
    });
  });

  group('killed while completing after verification', () {
    for (final String step in <String>[
      'completed',
      'retired',
      'sourceEmptied',
      'sourceLeaseRemoved',
      'sourceMarkerRemoved',
      'sourceRemoved',
      'destinationLeaseRemoved',
      'cleared',
    ]) {
      test('at $step: the next start finishes it', () async {
        await switchedByChild();
        await expectOnSecond(await killAt('finish', step, passed: true));
        expect(await recoverInAnotherProcess(), 'StartupReady');
        await expectOnSecond(await (await fresh()).run());
      });
    }
  });

  group('killed while rolling back after a failed verification', () {
    for (final String step in <String>['rollingBack', 'discarded', 'cleared']) {
      test('at $step: the next start finishes the rollback', () async {
        await switchedByChild();
        await expectOnFirst(await killAt('finish', step, passed: false));
        expect(await recoverInAnotherProcess(), 'StartupReady');
        await expectOnFirst(await (await fresh()).run());
      });
    }
  });

  test('killed during recovery itself: the next start recovers', () async {
    final _Child mover = await _Child.start(
      config('change', pauseAt: 'copied'),
    );
    await mover.until(event: 'paused');
    await mover.kill();
    await released();
    final _Child recovering = await _Child.start(
      config('run', pauseAt: 'discarded'),
    );
    await recovering.until(event: 'paused');
    await recovering.kill();
    await released();
    await expectOnFirst(await (await fresh()).run());
  });

  test('killed at random moments of a copy: never anything but the '
      'original or the verified copy', () async {
    final Random random = Random(2026);
    for (int round = 0; round < 12; round++) {
      final _Child child = await _Child.start(config('change'));
      await child.until(step: 'prepared');
      await Future<void>.delayed(Duration(milliseconds: random.nextInt(120)));
      await child.kill();
      await released();
      final DataRootStartup s = await fresh();
      final StartupState state = await s.run();
      if (state is StartupVerifying) {
        // The kill came after the switch: the copy is complete.
        await expectOnFirst(await s.finishVerification(passed: false));
      } else {
        await expectOnFirst(state);
      }
      for (final DataRootStartup s in started) {
        await s.release();
      }
      started.clear();
    }
  });

  group('another instance while a move is under way', () {
    test('is told Plumo is running, and cannot take either folder', () async {
      final _Child mover = await _Child.start(
        config('change', pauseAt: 'copied'),
      );
      await mover.until(event: 'paused');
      try {
        // The same Windows account: its instance lock is held.
        expect(await (await fresh()).run(), isA<StartupAlreadyRunning>());
        // Another account, with its own bootstrap: both roots are locked.
        final String otherLock = p.join(temp.path, 'Other', 'Plumo', 'i.lock');
        Directory(p.dirname(p.dirname(otherLock))).createSync();
        for (final String root in <String>[first, second]) {
          final LockChild other = await LockChild.start(<Map<String, Object?>>[
            instanceStep(otherLock),
            rootStep(root, kind: 'created'),
          ]);
          expect(other.outcomes, <String>['acquired', 'busy'], reason: root);
          await other.release();
        }
      } finally {
        await mover.kill();
      }
      await released();
    });

    test('after a kill, another account finds both folders mid-move', () async {
      final _Child mover = await _Child.start(
        config('change', pauseAt: 'copied'),
      );
      await mover.until(event: 'paused');
      await mover.kill();
      await released();
      for (final String root in <String>[first, second]) {
        final String otherLocal = p.join(
          temp.path,
          'Other ${p.basename(root)}',
        );
        Directory(otherLocal).createSync();
        final WindowsDataRootLocations other = WindowsDataRootLocations(
          localAppData: otherLocal,
          roamingAppData: folders.roaming,
        );
        Directory(other.bootstrapFolder).createSync(recursive: true);
        final RecordRead<DataRootMarker> marker = await readRecord(
          File(p.join(root, DataRootFileNames.marker)),
          DataRootMarker.fromJson,
        );
        final RootId id = marker is RecordFound<DataRootMarker>
            ? marker.record.rootId
            : RootId.generate();
        await writeRecord(
          File(other.bootstrapFile),
          Bootstrap(
            mode: RootMode.custom,
            customPath: root,
            rootId: id,
          ).toJson(),
        );
        final DataRootStartup stranger = DataRootStartup.windows(
          knownFolders: _Folders(otherLocal, folders.roaming),
          volumes: _Volumes(),
          programFolder: program,
        );
        final StartupState state = await stranger.run();
        await stranger.release();
        expect(
          state,
          anyOf(isA<StartupRootMidMove>(), isA<StartupNotADataRoot>()),
          reason: root,
        );
      }
      // Its own start still recovers it.
      await expectOnFirst(await (await fresh()).run());
    });
  });
}
