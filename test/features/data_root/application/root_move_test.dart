import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/application/data_root_manager.dart';
import 'package:plumo/features/data_root/application/data_root_startup.dart';
import 'package:plumo/features/data_root/application/destination_check.dart';
import 'package:plumo/features/data_root/application/root_copy.dart';
import 'package:plumo/features/data_root/application/root_move.dart';
import 'package:plumo/features/data_root/data/data_root_files.dart';
import 'package:plumo/features/data_root/data/data_root_locks.dart';
import 'package:plumo/features/data_root/data/root_manifest_reader.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/data_root/domain/data_root_records.dart';
import 'package:plumo/features/data_root/domain/known_folders.dart';
import 'package:plumo/features/data_root/domain/root_manifest.dart';
import 'package:plumo/features/data_root/domain/volume_facts.dart';

/// Known folders over temporary folders: the real profile is never read.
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

final class _Area implements DataArea {
  _Area(this.name, this.group, this.paths);

  @override
  final String name;

  @override
  final AreaGroup group;

  @override
  final List<String> paths;

  @override
  Future<void> prepare() async {}

  @override
  Future<AreaValidation> validate(String root) async => const AreaValid();
}

/// The stand-in for a crash: an [Error], which nothing catches.
final class _Crash extends Error {
  _Crash(this.step);

  final String step;

  @override
  String toString() => 'crash at $step';
}

StepHook _crashAt(String step) => (String at) async {
  if (at == step) {
    throw _Crash(at);
  }
};

final DateTime _t = DateTime.utc(2026, 11, 28, 12);

void main() {
  late Directory temp;
  late _Folders folders;
  late WindowsDataRootLocations at;
  late String source;
  late String destination;
  late RootId sourceId;
  late Bootstrap original;
  late RootManifest content;
  final List<DataRootStartup> started = <DataRootStartup>[];

  setUp(() async {
    temp = Directory(
      Directory.systemTemp
          .createTempSync('plumo_move_')
          .resolveSymbolicLinksSync(),
    );
    final String local = p.join(temp.path, 'Local');
    final String roaming = p.join(temp.path, 'Roaming');
    Directory(local).createSync();
    Directory(roaming).createSync();
    Directory(p.join(temp.path, 'Program')).createSync();
    folders = _Folders(local, roaming);
    at = WindowsDataRootLocations(localAppData: local, roamingAppData: roaming);
    source = at.defaultRoot;
    destination = p.join(temp.path, 'New Root');

    sourceId = RootId('0123456789abcdef0123456789abcdef');
    Directory(source).createSync(recursive: true);
    await writeRecord(
      File(p.join(source, DataRootFileNames.marker)),
      DataRootMarker(rootId: sourceId, createdAt: _t).toJson(),
    );
    void write(String relative, List<int> bytes) {
      File(p.joinAll(<String>[source, ...relative.split('/')]))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes);
    }

    write('vaults/registry.json', utf8.encode('{"version":1,"vaults":[]}'));
    write('settings/settings.json', <int>[0xEF, 0xBB, 0xBF, 0x7B, 0x7D]);
    write('workspace/ж.json', utf8.encode('{}\r\n'));
    write(
      'indexes/0123/index.sqlite',
      List<int>.generate((1 << 20) + 3, (int i) => i * 13 & 255),
    );
    Directory(p.join(source, 'links', 'journals')).createSync(recursive: true);
    content = await readRootManifest(source);
    original = Bootstrap(mode: RootMode.standard, rootId: sourceId);
    await writeRecord(File(at.bootstrapFile), original.toJson());
  });

  tearDown(() async {
    for (final DataRootStartup s in started) {
      await s.release();
    }
    started.clear();
    temp.deleteSync(recursive: true);
  });

  /// A new Plumo process: the ones before it have ended, and their locks
  /// with them.
  Future<DataRootStartup> process({StepHook? hook}) async {
    for (final DataRootStartup s in started) {
      await s.release();
    }
    started.clear();
    final DataRootStartup s = DataRootStartup.windows(
      knownFolders: folders,
      now: () => _t,
      moveHook: hook,
    );
    started.add(s);
    return s;
  }

  Future<Bootstrap> bootstrap() async {
    final RecordRead<Bootstrap> read = await readRecord(
      File(at.bootstrapFile),
      Bootstrap.fromJson,
    );
    return (read as RecordFound<Bootstrap>).record;
  }

  Future<RecordRead<MigrationLease>> lease(String root) => readRecord(
    File(p.join(root, DataRootFileNames.lease)),
    MigrationLease.fromJson,
  );

  RootMover mover({StepHook? hook}) => RootMover(
    bootstrapFile: at.bootstrapFile,
    defaultRoot: at.defaultRoot,
    hook: hook,
    now: () => _t,
  );

  /// Starts a move of the root in use from a ready start of [s].
  Future<MoveStart> startMove(
    DataRootStartup s, {
    StepHook? hook,
    String? to,
  }) async {
    final StartupReady ready = await s.run() as StartupReady;
    final InstanceLock instance = ready.instance!;
    final Bootstrap current = await bootstrap();
    return mover(hook: hook).start(
      instance: instance,
      sourceLock: instance.roots.single,
      bootstrap: current,
      destination: to ?? destination,
      rules: DestinationRules(
        source: ready.root,
        bootstrapFolder: at.bootstrapFolder,
        programFolder: p.join(temp.path, 'Program'),
        defaultRoot: at.defaultRoot,
      ),
      volumes: _Volumes(),
      manager: DataRootManager(<DataArea>[
        _Area('indexes', AreaGroup.rebuildable, <String>['indexes']),
        _Area('vaults', AreaGroup.durable, <String>['vaults']),
      ]),
    );
  }

  /// The original root is in use as it was, and nothing of the move is
  /// left that could stop it being used.
  Future<void> expectBackOnSource(StartupState state) async {
    expect(
      state,
      isA<StartupReady>().having((StartupReady r) => r.root, 'root', source),
    );
    expect(await bootstrap(), original);
    expect(content.differencesFrom(await readRootManifest(source)), isEmpty);
    expect(await lease(source), isA<RecordMissing<MigrationLease>>());
    if (Directory(destination).existsSync()) {
      expect(
        Directory(destination).listSync().map((e) => p.basename(e.path)),
        everyElement(DataRootFileNames.rootLock),
      );
    }
  }

  /// The new root is in use with everything the original held, and the
  /// original is gone.
  Future<void> expectOnDestination(StartupState state) async {
    expect(
      state,
      isA<StartupReady>()
          .having((StartupReady r) => r.root, 'root', destination)
          .having(
            (StartupReady r) => r.notice,
            'notice',
            anyOf(isNull, MoveNotice.moved),
          ),
    );
    final Bootstrap now = await bootstrap();
    expect(now.move, isNull);
    expect(now.mode, RootMode.custom);
    expect(now.customPath, destination);
    expect(
      content.differencesFrom(await readRootManifest(destination)),
      isEmpty,
    );
    expect(await lease(destination), isA<RecordMissing<MigrationLease>>());
    expect(Directory(source).existsSync(), isFalse);
  }

  group('transitions', () {
    test('start copies, records, and switches to the destination', () async {
      final MoveStart started = await startMove(await process());
      expect(started, isA<MoveSwitched>());
      final Bootstrap now = await bootstrap();
      expect(now.move!.state, MoveState.switched);
      expect(now.customPath, destination);
      expect(now.rootId, now.move!.destination.rootId);
      expect(now.move!.source, RootLocation(path: source, rootId: sourceId));
      expect(await lease(source), isA<RecordFound<MigrationLease>>());
      expect(await lease(destination), isA<RecordFound<MigrationLease>>());
      expect(content.differencesFrom(await readRootManifest(source)), isEmpty);
    });

    test(
      'the restart verifies read-only, then completes and cleans up',
      () async {
        await startMove(await process());
        final DataRootStartup next = await process();
        final StartupState verifying = await next.run();
        expect(verifying, isA<StartupVerifying>());
        // Nothing is completed before verification says so.
        expect((await bootstrap()).move!.state, MoveState.switched);
        expect(Directory(source).existsSync(), isTrue);
        await expectOnDestination(await next.finishVerification(passed: true));
        // Running again changes nothing.
        await expectOnDestination(await (await process()).run());
      },
    );

    test(
      'a failed verification rolls back to the untouched original',
      () async {
        await startMove(await process());
        final DataRootStartup next = await process();
        expect(await next.run(), isA<StartupVerifying>());
        final StartupState state = await next.finishVerification(passed: false);
        expect((state as StartupReady).notice, MoveNotice.undone);
        await expectBackOnSource(state);
        await expectBackOnSource(await (await process()).run());
      },
    );

    test('a move onto the default folder records it as the default', () async {
      // From a custom root to the default one.
      final String custom = p.join(temp.path, 'Custom');
      await Directory(source).rename(custom);
      original = Bootstrap(
        mode: RootMode.custom,
        customPath: custom,
        rootId: sourceId,
      );
      await writeRecord(File(at.bootstrapFile), original.toJson());
      expect(
        await startMove(await process(), to: at.defaultRoot),
        isA<MoveSwitched>(),
      );
      final DataRootStartup next = await process();
      await next.run();
      final StartupState state = await next.finishVerification(passed: true);
      expect((state as StartupReady).root, at.defaultRoot);
      final Bootstrap now = await bootstrap();
      expect(now.mode, RootMode.standard);
      expect(now.customPath, isNull);
      expect(Directory(custom).existsSync(), isFalse);
    });
  });

  group('a start that does not get to the switch', () {
    test('a refused destination changes nothing', () async {
      Directory(destination).createSync();
      File(p.join(destination, 'mine.txt')).writeAsStringSync('keep');
      final MoveStart started = await startMove(await process());
      expect(started, isA<MoveDestinationRefused>());
      expect(await bootstrap(), original);
      expect(await lease(source), isA<RecordMissing<MigrationLease>>());
      expect(File(p.join(destination, 'mine.txt')).readAsStringSync(), 'keep');
    });

    test('a failed copy is cleaned up and unrecorded', () async {
      final MoveStart started = await startMove(
        await process(),
        hook: (String step) async {
          if (step == 'copied') {
            File(p.join(source, 'settings', 'settings.json'))
                .writeAsStringSync('x');
          }
        },
      );
      expect(started, isA<MoveNotDone>());
      expect((started as MoveNotDone).recorded, isFalse);
      expect(await bootstrap(), original);
      expect(await lease(source), isA<RecordMissing<MigrationLease>>());
      expect(
        Directory(destination).existsSync(),
        isFalse,
        reason: 'the folder it created is removed',
      );
    });

    test(
      'a copy that cannot be cleaned up stays recorded until a later '
      'start rolls it back',
      () async {
        RandomAccessFile? holder;
        final MoveStart started = await startMove(
          await process(),
          hook: (String step) async {
            if (step == 'sourceRechecked') {
              holder = File(p.join(destination, 'vaults', 'registry.json'))
                  .openSync(mode: FileMode.append);
              File(p.join(destination, 'settings', 'settings.json'))
                  .writeAsStringSync('damaged');
            }
          },
        );
        expect((started as MoveNotDone).recorded, isTrue);
        expect((await bootstrap()).move!.state, MoveState.copying);
        expect(await lease(source), isA<RecordFound<MigrationLease>>());
        expect(await lease(destination), isA<RecordFound<MigrationLease>>());

        // Still held: recovery cannot finish, and says so.
        final StartupState stuck = await (await process()).run();
        expect(stuck, isA<StartupMigrationRecovery>());
        expect((await bootstrap()).move, isNotNull);

        holder!.closeSync();
        final StartupState state = await (await process()).run();
        expect((state as StartupReady).notice, MoveNotice.undone);
        await expectBackOnSource(state);
      },
      skip: Platform.isWindows ? false : 'an open file can be deleted on POSIX',
    );
  });

  group('cleanup', () {
    test(
      'a source that cannot be deleted yet keeps the move and both '
      'leases, and a later start finishes',
      () async {
        await startMove(await process());
        final DataRootStartup next = await process();
        expect(await next.run(), isA<StartupVerifying>());
        // Another program holds a file of the old root open.
        final RandomAccessFile holder = File(
          p.join(source, 'vaults', 'registry.json'),
        ).openSync(mode: FileMode.append);
        final StartupState state = await next.finishVerification(passed: true);
        expect(
          state,
          isA<StartupReady>()
              .having((StartupReady r) => r.root, 'root', destination)
              .having(
                (StartupReady r) => r.notice,
                'notice',
                MoveNotice.cleanupPending,
              ),
        );
        final Bootstrap pending = await bootstrap();
        expect(pending.move!.state, MoveState.complete);
        expect(pending.customPath, destination);
        expect(await lease(source), isA<RecordFound<MigrationLease>>());
        expect(await lease(destination), isA<RecordFound<MigrationLease>>());
        final RecordRead<DataRootMarker> retired = await readRecord(
          File(p.join(source, DataRootFileNames.marker)),
          DataRootMarker.fromJson,
        );
        expect(
          (retired as RecordFound<DataRootMarker>).record.state,
          MarkerState.retired,
        );

        // Again at the next start, while still held.
        expect(
          ((await (await process()).run()) as StartupReady).notice,
          MoveNotice.cleanupPending,
        );
        holder.closeSync();
        await expectOnDestination(await (await process()).run());
      },
      skip: Platform.isWindows ? false : 'an open file can be deleted on POSIX',
    );
  });

  group('a crash', () {
    const List<String> startSteps = <String>[
      'destinationReady',
      'recorded',
      'prepared',
      'destinationLease',
      'sourceLease',
      'manifest',
      'folder:indexes',
      'file:settings/settings.json',
      'chunk:indexes/0123/index.sqlite',
      'copied',
      'sourceRechecked',
      'destinationChecked',
      'marker',
      'validated',
    ];
    for (final String step in startSteps) {
      test('while starting, at $step, is rolled back at the next start, '
          'and again changes nothing', () async {
        await expectLater(
          startMove(await process(), hook: _crashAt(step)),
          throwsA(isA<_Crash>()),
        );
        final StartupState first = await (await process()).run();
        await expectBackOnSource(first);
        await expectBackOnSource(await (await process()).run());
      });
    }

    test('right after the switch, goes on to verification', () async {
      await expectLater(
        startMove(await process(), hook: _crashAt('switched')),
        throwsA(isA<_Crash>()),
      );
      final DataRootStartup next = await process();
      expect(await next.run(), isA<StartupVerifying>());
      await expectOnDestination(await next.finishVerification(passed: true));
    });

    const List<String> completeSteps = <String>[
      'completed',
      'retired',
      'sourceEmptied',
      'sourceLeaseRemoved',
      'sourceMarkerRemoved',
      'sourceRemoved',
      'destinationLeaseRemoved',
      'cleared',
    ];
    for (final String step in completeSteps) {
      test(
        'while completing, at $step, is finished at the next start',
        () async {
          await startMove(await process());
          final DataRootStartup verifying = await process(hook: _crashAt(step));
          expect(await verifying.run(), isA<StartupVerifying>());
          await expectLater(
            verifying.finishVerification(passed: true),
            throwsA(isA<_Crash>()),
          );
          await expectOnDestination(await (await process()).run());
          await expectOnDestination(await (await process()).run());
        },
      );
    }

    const List<String> rollbackSteps = <String>[
      'rollingBack',
      'discarded',
      'cleared',
    ];
    for (final String step in rollbackSteps) {
      test(
        'while rolling back, at $step, is finished at the next start',
        () async {
          await startMove(await process());
          final DataRootStartup verifying = await process(hook: _crashAt(step));
          expect(await verifying.run(), isA<StartupVerifying>());
          await expectLater(
            verifying.finishVerification(passed: false),
            throwsA(isA<_Crash>()),
          );
          await expectBackOnSource(await (await process()).run());
          await expectBackOnSource(await (await process()).run());
        },
      );
    }

    test('during recovery itself, is recovered by the next start', () async {
      await expectLater(
        startMove(await process(), hook: _crashAt('copied')),
        throwsA(isA<_Crash>()),
      );
      await expectLater(
        (await process(hook: _crashAt('discarded'))).run(),
        throwsA(isA<_Crash>()),
      );
      await expectBackOnSource(await (await process()).run());
    });

    test('during cleanup recovery, is finished by the next start', () async {
      await startMove(await process());
      final DataRootStartup verifying = await process(
        hook: _crashAt('sourceEmptied'),
      );
      await verifying.run();
      await expectLater(
        verifying.finishVerification(passed: true),
        throwsA(isA<_Crash>()),
      );
      await expectLater(
        (await process(hook: _crashAt('destinationLeaseRemoved'))).run(),
        throwsA(isA<_Crash>()),
      );
      await expectOnDestination(await (await process()).run());
    });
  });

  group('records that do not fit together', () {
    Future<RootMove> switched() async =>
        ((await startMove(await process())) as MoveSwitched).move;

    test('a destination holding another move\'s lease is not used or '
        'changed', () async {
      final RootMove move = await switched();
      final MigrationLease other = MigrationLease(
        moveId: MoveId('ffffffffffffffffffffffffffffffff'),
        role: LeaseRole.destination,
        otherRootId: sourceId,
        startedAt: _t,
      );
      await writeRecord(
        File(p.join(destination, DataRootFileNames.lease)),
        other.toJson(),
      );
      expect(await (await process()).run(), isA<StartupRootMidMove>());
      expect((await bootstrap()).move, move);
      expect(
        (await lease(destination) as RecordFound<MigrationLease>).record,
        other,
      );
    });

    test('a switched destination that is gone is rolled back', () async {
      await switched();
      await (await process()).release();
      Directory(destination).deleteSync(recursive: true);
      await expectBackOnSource(await (await process()).run());
    });

    test('a switched destination without its lease is rolled back and '
        'left as it is', () async {
      await switched();
      File(p.join(destination, DataRootFileNames.lease)).deleteSync();
      final StartupState state = await (await process()).run();
      expect((state as StartupReady).root, source);
      expect(await bootstrap(), original);
      expect(
        File(p.join(destination, 'vaults', 'registry.json')).existsSync(),
        isTrue,
        reason: 'not provably the copy, so not deleted',
      );
    });

    test('a source that is no longer the original stops recovery and '
        'deletes nothing', () async {
      await expectLater(
        startMove(await process(), hook: _crashAt('copied')),
        throwsA(isA<_Crash>()),
      );
      await writeRecord(
        File(p.join(source, DataRootFileNames.marker)),
        DataRootMarker(rootId: RootId.generate(), createdAt: _t).toJson(),
      );
      final StartupState state = await (await process()).run();
      expect(state, isA<StartupMigrationRecovery>());
      expect((await bootstrap()).move!.state, MoveState.copying);
      expect(await lease(destination), isA<RecordFound<MigrationLease>>());
      expect(
        File(p.join(destination, 'vaults', 'registry.json')).existsSync(),
        isTrue,
      );
    });

    test('a missing source stops recovery', () async {
      await expectLater(
        startMove(await process(), hook: _crashAt('copied')),
        throwsA(isA<_Crash>()),
      );
      await (await process()).release();
      Directory(source).renameSync(p.join(temp.path, 'Away'));
      expect(await (await process()).run(), isA<StartupRootUnavailable>());
      expect((await bootstrap()).move!.state, MoveState.copying);
    });

    test('a completed move whose destination is replaced stops, and the '
        'source is not deleted', () async {
      await startMove(await process());
      final DataRootStartup v = await process(hook: _crashAt('completed'));
      await v.run();
      await expectLater(
        v.finishVerification(passed: true),
        throwsA(isA<_Crash>()),
      );
      await (await process()).release();
      await writeRecord(
        File(p.join(destination, DataRootFileNames.marker)),
        DataRootMarker(rootId: RootId.generate(), createdAt: _t).toJson(),
      );
      expect(await (await process()).run(), isA<StartupWrongRoot>());
      expect(content.differencesFrom(await readRootManifest(source)), isEmpty);
      expect((await bootstrap()).move!.state, MoveState.complete);
    });

    test('a retired root that is not provably the source is left, and '
        'the move ends', () async {
      await startMove(await process());
      final DataRootStartup v = await process(hook: _crashAt('completed'));
      await v.run();
      await expectLater(
        v.finishVerification(passed: true),
        throwsA(isA<_Crash>()),
      );
      // Someone put something else where the source was.
      await (await process()).release();
      Directory(source).deleteSync(recursive: true);
      Directory(source).createSync();
      File(p.join(source, 'other.txt')).writeAsStringSync('not Plumo');
      final StartupState state = await (await process()).run();
      expect((state as StartupReady).root, destination);
      expect(File(p.join(source, 'other.txt')).readAsStringSync(), 'not Plumo');
      expect((await bootstrap()).move, isNull);
    });

    test(
      'the state machine refuses steps the bootstrap does not allow',
      () async {
        final RootMove move = await switched();
        final DataRootStartup s = await process();
        final StartupVerifying v = await s.run() as StartupVerifying;
        final RootMover m = mover();
        // Not a move the bootstrap records.
        final RootMove stranger = RootMove(
          id: MoveId('ffffffffffffffffffffffffffffffff'),
          state: MoveState.switched,
          source: move.source,
          destination: move.destination,
          startedAt: _t,
        );
        expect(
          await m.complete(
            stranger,
            instance: v.instance!,
            destination: v.locks!.destination,
          ),
          isA<MoveRefused>(),
        );
        expect(
          await m.rollBack(
            stranger,
            source: v.locks!.source,
            destination: v.locks!.destination,
          ),
          isA<MoveRefused>(),
        );
        // A complete move cannot be rolled back: its source is retired.
        await s.finishVerification(passed: true);
        expect((await bootstrap()).move, isNull);
        expect(
          await m.rollBack(move, source: v.locks!.source),
          isA<MoveRefused>(),
        );
        // A second start while one is recorded is refused.
        await writeRecord(
          File(at.bootstrapFile),
          Bootstrap(
            mode: RootMode.custom,
            customPath: destination,
            rootId: move.destination.rootId,
            move: move,
          ).toJson(),
        );
        expect(
          await m.start(
            instance: v.instance!,
            sourceLock: v.locks!.destination,
            bootstrap: await bootstrap(),
            destination: p.join(temp.path, 'Third'),
            rules: DestinationRules(
              source: destination,
              bootstrapFolder: at.bootstrapFolder,
              programFolder: p.join(temp.path, 'Program'),
              defaultRoot: at.defaultRoot,
            ),
            volumes: _Volumes(),
            manager: DataRootManager(const <DataArea>[]),
          ),
          isA<MoveNotDone>(),
        );
      },
    );
  });

  test('Android has no moves: its start is unchanged', () async {
    final DataRootStartup android = DataRootStartup.android(
      supportDirectory: () async => p.join(temp.path, 'support'),
    );
    final StartupState state = await android.run();
    expect(
      state,
      isA<StartupReady>()
          .having((StartupReady r) => r.layout, 'layout', AreaLayout.legacy)
          .having(
            (StartupReady r) => r.notice,
            'notice',
            anyOf(isNull, MoveNotice.moved),
          ),
    );
    expect(await android.finishVerification(passed: true), isA<StartupReady>());
    expect(Directory(p.join(temp.path, 'support')).existsSync(), isFalse);
  });
}
