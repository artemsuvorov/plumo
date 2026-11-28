// The Windows data root: Windows paths, known folders, and drive
// letters, which exist only there. Android has its own tests
// (data_root_android_test.dart), which run everywhere.
@TestOn('windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/application/cleanup_retrier.dart';
import 'package:plumo/features/data_root/application/data_root_manager.dart';
import 'package:plumo/features/data_root/application/data_root_startup.dart';
import 'package:plumo/features/data_root/application/destination_check.dart';
import 'package:plumo/features/data_root/application/root_copy.dart';
import 'package:plumo/features/data_root/data/data_root_files.dart';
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

/// The running app's areas: prepared by the move, then validating.
final class _Area implements DataArea {
  _Area();

  bool prepared = false;
  Object? prepareError;

  @override
  String get name => 'vaults';

  @override
  AreaGroup get group => AreaGroup.durable;

  @override
  List<String> get paths => const <String>['vaults'];

  @override
  Future<void> prepare() async {
    if (prepareError != null) {
      throw prepareError!;
    }
    prepared = true;
  }

  @override
  Future<AreaValidation> validate(String root) async => const AreaValid();
}

final class _Crash extends Error {
  _Crash(this.step);

  final String step;
}

final DateTime _t = DateTime.utc(2026, 11, 28, 12);

void main() {
  late Directory temp;
  late _Folders folders;
  late WindowsDataRootLocations at;
  late String first;
  late RootManifest content;
  final List<DataRootStartup> started = <DataRootStartup>[];

  setUp(() async {
    temp = Directory(
      Directory.systemTemp
          .createTempSync('plumo_change_')
          .resolveSymbolicLinksSync(),
    );
    final String local = p.join(temp.path, 'Local');
    Directory(local).createSync();
    Directory(p.join(temp.path, 'Roaming')).createSync();
    Directory(p.join(temp.path, 'Program')).createSync();
    folders = _Folders(local, p.join(temp.path, 'Roaming'));
    at = WindowsDataRootLocations(
      localAppData: local,
      roamingAppData: folders.roaming,
    );

    // The data root in use: a custom one, as a user might have.
    first = p.join(temp.path, 'First');
    final RootId id = RootId('0123456789abcdef0123456789abcdef');
    Directory(first).createSync();
    await writeRecord(
      File(p.join(first, DataRootFileNames.marker)),
      DataRootMarker(rootId: id, createdAt: _t).toJson(),
    );
    for (final (String path, String text) in <(String, String)>[
      ('vaults/registry.json', '{"version":1,"vaults":[]}'),
      ('settings/settings.json', '{"version":1}'),
      ('workspace/ж.json', '{}'),
      ('indexes/v/index.sqlite', 'database'),
    ]) {
      File(p.joinAll(<String>[first, ...path.split('/')]))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
    }
    content = await readRootManifest(first);
    Directory(at.bootstrapFolder).createSync(recursive: true);
    await writeRecord(
      File(at.bootstrapFile),
      Bootstrap(mode: RootMode.custom, customPath: first, rootId: id).toJson(),
    );
  });

  tearDown(() async {
    for (final DataRootStartup s in started) {
      await s.release();
    }
    started.clear();
    temp.deleteSync(recursive: true);
  });

  Future<DataRootStartup> process({StepHook? hook}) async {
    for (final DataRootStartup s in started) {
      await s.release();
    }
    started.clear();
    final DataRootStartup s = DataRootStartup.windows(
      knownFolders: folders,
      now: () => _t,
      moveHook: hook,
      volumes: _Volumes(),
      programFolder: p.join(temp.path, 'Program'),
    );
    started.add(s);
    return s;
  }

  Future<Bootstrap> bootstrap() async => (await readRecord(
    File(at.bootstrapFile),
    Bootstrap.fromJson,
  ) as RecordFound<Bootstrap>).record;

  /// Changes the location of a running [s] to [to], as Settings does.
  Future<StartupState> change(
    DataRootStartup s,
    String to, {
    _Area? area,
    List<MoveProgress>? progress,
  }) {
    return s.changeLocation(
      to,
      areas: DataRootManager(<DataArea>[area ?? _Area()]),
      onProgress: progress?.add,
    );
  }

  /// [root] is in use with everything [first] held, and nothing else of
  /// a move is left.
  Future<void> expectOn(StartupState state, String root, String gone) async {
    expect(
      state,
      isA<StartupReady>().having((StartupReady r) => r.root, 'root', root),
    );
    final Bootstrap b = await bootstrap();
    expect(b.move, isNull);
    expect(b.customPath, root);
    expect(content.differencesFrom(await readRootManifest(root)), isEmpty);
    expect(File(p.join(root, DataRootFileNames.lease)).existsSync(), isFalse);
    expect(Directory(gone).existsSync(), isFalse);
  }

  test('a folder is checked without anything being written', () async {
    final DataRootStartup s = await process();
    await s.run();
    final String next = p.join(temp.path, 'Next');
    expect(await s.checkNewLocation(next), isNull);
    expect(Directory(next).existsSync(), isFalse);
    final String full = p.join(temp.path, 'Full');
    Directory(full).createSync();
    File(p.join(full, 'mine.txt')).writeAsStringSync('x');
    expect(
      (await s.checkNewLocation(full))?.destination,
      DestinationProblem.notEmpty,
    );
    final String vault = p.join(temp.path, 'Vault');
    Directory(vault).createSync();
    expect(
      (await s.checkNewLocation(
        p.join(vault, 'data'),
        vaultFolders: <String>[vault],
      ))?.destination,
      DestinationProblem.vaultFolder,
    );
  });

  test('moves between temporary roots, verified, and back again', () async {
    final String second = p.join(temp.path, 'Second');
    final String third = p.join(temp.path, 'Third');

    DataRootStartup s = await process();
    await s.run();
    final _Area area = _Area();
    final List<MoveProgress> progress = <MoveProgress>[];
    final StartupState verifying = await change(
      s,
      second,
      area: area,
      progress: progress,
    );
    expect(area.prepared, isTrue, reason: 'the running stores are closed');
    expect(verifying, isA<StartupVerifying>());
    expect((await bootstrap()).move!.state, MoveState.switched);
    expect(Directory(first).existsSync(), isTrue, reason: 'kept until done');
    expect(progress.first, const MoveProgress(MovePhase.preparing));
    expect(progress.map((MoveProgress m) => m.phase).toSet(), <MovePhase>{
      MovePhase.preparing,
      MovePhase.copying,
      MovePhase.checking,
      MovePhase.switching,
    });
    expect(progress.last.filesCopied, content.files.length);

    final StartupState moved = await s.finishVerification(passed: true);
    expect((moved as StartupReady).notice, MoveNotice.moved);
    await expectOn(moved, second, first);

    // Again, from the new root, in a later run.
    s = await process();
    await s.run();
    await change(s, third);
    await expectOn(await s.finishVerification(passed: true), third, second);
  });

  test('a refused folder changes nothing and says why', () async {
    final String full = p.join(temp.path, 'Full');
    Directory(full).createSync();
    File(p.join(full, 'mine.txt')).writeAsStringSync('x');
    final DataRootStartup s = await process();
    await s.run();
    final StartupState state = await change(s, full);
    expect(
      state,
      isA<StartupReady>()
          .having((StartupReady r) => r.root, 'root', first)
          .having(
            (StartupReady r) => r.problem?.destination,
            'problem',
            DestinationProblem.notEmpty,
          ),
    );
    expect((await bootstrap()).move, isNull);
    expect(File(p.join(full, 'mine.txt')).readAsStringSync(), 'x');
  });

  test('a move that fails keeps the original and says why', () async {
    final DataRootStartup s = await process();
    await s.run();
    final StartupState state = await change(
      s,
      p.join(temp.path, 'Second'),
      area: _Area()..prepareError = StateError('busy'),
    );
    expect(
      state,
      isA<StartupReady>()
          .having((StartupReady r) => r.root, 'root', first)
          .having(
            (StartupReady r) => r.problem?.kind,
            'problem',
            SetupProblemKind.moveFailed,
          ),
    );
    expect((await bootstrap()).move, isNull);
    expect(content.differencesFrom(await readRootManifest(first)), isEmpty);
    expect(Directory(p.join(temp.path, 'Second')).existsSync(), isFalse);
  });

  test('a failed verification moves back to the original', () async {
    final DataRootStartup s = await process();
    await s.run();
    await change(s, p.join(temp.path, 'Second'));
    final StartupState state = await s.finishVerification(passed: false);
    expect(
      state,
      isA<StartupReady>()
          .having((StartupReady r) => r.root, 'root', first)
          .having((StartupReady r) => r.notice, 'notice', MoveNotice.undone),
    );
    expect((await bootstrap()).move, isNull);
    expect(content.differencesFrom(await readRootManifest(first)), isEmpty);
  });

  group('after a restart', () {
    test('a move stopped while copying is undone', () async {
      final DataRootStartup s = await process(
        hook: (String step) async {
          if (step == 'copied') {
            throw _Crash(step);
          }
        },
      );
      await s.run();
      await expectLater(
        change(s, p.join(temp.path, 'Second')),
        throwsA(isA<_Crash>()),
      );
      final StartupState state = await (await process()).run();
      expect((state as StartupReady).root, first);
      expect(state.notice, MoveNotice.undone);
      expect(content.differencesFrom(await readRootManifest(first)), isEmpty);
    });

    test(
      'a move stopped after the switch is verified, then finished',
      () async {
        final String second = p.join(temp.path, 'Second');
        final DataRootStartup s = await process(
          hook: (String step) async {
            if (step == 'switched') {
              throw _Crash(step);
            }
          },
        );
        await s.run();
        await expectLater(change(s, second), throwsA(isA<_Crash>()));
        final DataRootStartup next = await process();
        expect(await next.run(), isA<StartupVerifying>());
        await expectOn(
          await next.finishVerification(passed: true),
          second,
          first,
        );
      },
    );
  });

  group('cleanup', () {
    test(
      'a locked file keeps the move and both leases; retries finish it '
      'once the file is free',
      () async {
        final String second = p.join(temp.path, 'Second');
        final DataRootStartup s = await process();
        await s.run();
        await change(s, second);
        final RandomAccessFile holder = File(
          p.join(first, 'settings', 'settings.json'),
        ).openSync(mode: FileMode.append);
        final StartupState state = await s.finishVerification(passed: true);
        expect(
          state,
          isA<StartupReady>()
              .having((StartupReady r) => r.root, 'root', second)
              .having(
                (StartupReady r) => r.notice,
                'notice',
                MoveNotice.cleanupPending,
              ),
        );
        for (int i = 0; i < 3; i++) {
          expect(await s.retryCleanup(), CleanupAttempt.pending);
          expect((await bootstrap()).move!.state, MoveState.complete);
          expect(
            File(p.join(first, DataRootFileNames.lease)).existsSync(),
            isTrue,
          );
          expect(
            File(p.join(second, DataRootFileNames.lease)).existsSync(),
            isTrue,
          );
        }
        holder.closeSync();
        expect(await s.retryCleanup(), CleanupAttempt.done);
        await expectOn(await s.run(), second, first);
        expect(await s.retryCleanup(), CleanupAttempt.notNeeded);
      },
      skip: Platform.isWindows ? false : 'an open file can be deleted on POSIX',
    );

    test(
      'the retrier keeps trying, waiting longer each time, until the '
      'file is free',
      () async {
        final String second = p.join(temp.path, 'Second');
        final DataRootStartup s = await process();
        await s.run();
        await change(s, second);
        final RandomAccessFile holder = File(
          p.join(first, 'vaults', 'registry.json'),
        ).openSync(mode: FileMode.append);
        await s.finishVerification(passed: true);

        final List<(DateTime, CleanupAttempt)> attempts =
            <(DateTime, CleanupAttempt)>[];
        CleanupAttempt? ended;
        final CleanupRetrier retrier = CleanupRetrier(
          attempt: () async {
            final CleanupAttempt r = await s.retryCleanup();
            attempts.add((DateTime.now(), r));
            if (attempts.length == 4) {
              // The other program lets go.
              holder.closeSync();
            }
            return r;
          },
          first: const Duration(milliseconds: 20),
          longest: const Duration(milliseconds: 80),
          onFinished: (CleanupAttempt r) => ended = r,
        )..start();
        for (int i = 0; i < 500 && ended == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        retrier.stop();
        expect(ended, CleanupAttempt.done);
        expect(
          attempts.take(4).map(((DateTime, CleanupAttempt) a) => a.$2),
          everyElement(CleanupAttempt.pending),
        );
        expect(retrier.attempts, 5);
        // The waits grew: 20, 40, 80, then 80 ms.
        final Duration firstGap = attempts[1].$1.difference(attempts[0].$1);
        final Duration laterGap = attempts[3].$1.difference(attempts[2].$1);
        expect(laterGap, greaterThan(firstGap));
        expect(Directory(first).existsSync(), isFalse);
        expect((await bootstrap()).move, isNull);
      },
      skip: Platform.isWindows ? false : 'an open file can be deleted on POSIX',
    );

    test(
      'a later start also finishes it',
      () async {
        final String second = p.join(temp.path, 'Second');
        final DataRootStartup s = await process();
        await s.run();
        await change(s, second);
        final RandomAccessFile holder = File(
          p.join(first, 'vaults', 'registry.json'),
        ).openSync(mode: FileMode.append);
        await s.finishVerification(passed: true);
        holder.closeSync();
        final StartupState state = await (await process()).run();
        expect((state as StartupReady).notice, isNull);
        await expectOn(state, second, first);
      },
      skip: Platform.isWindows ? false : 'an open file can be deleted on POSIX',
    );

    test(
      'an old folder that is no longer ours is reported, not deleted',
      () async {
        final String second = p.join(temp.path, 'Second');
        final DataRootStartup s = await process(
          hook: (String step) async {
            if (step == 'completed') {
              // Someone replaced the old folder's marker meanwhile.
              await writeRecord(
                File(p.join(first, DataRootFileNames.marker)),
                DataRootMarker(
                  rootId: RootId.generate(),
                  createdAt: _t,
                ).toJson(),
              );
            }
          },
        );
        await s.run();
        await change(s, second);
        final StartupState state = await s.finishVerification(passed: true);
        expect((state as StartupReady).notice, MoveNotice.oldFolderLeft);
        expect(
          File(p.join(first, 'vaults', 'registry.json')).existsSync(),
          isTrue,
        );
        expect((await bootstrap()).move, isNull);
      },
    );
  });

  test('legacy Roaming data in use cannot be moved this way', () async {
    File(at.bootstrapFile).deleteSync();
    File(p.join(folders.roaming, 'settings.json'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(jsonEncode(<String, Object?>{}));
    final DataRootStartup s = await process();
    await s.useLegacyForNow();
    expect(
      (await s.checkNewLocation(p.join(temp.path, 'Next')))?.kind,
      SetupProblemKind.moveFailed,
    );
  });
}
