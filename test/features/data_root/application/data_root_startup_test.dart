import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/application/data_root_startup.dart';
import 'package:plumo/features/data_root/application/destination_check.dart';
import 'package:plumo/features/data_root/data/data_root_files.dart';
import 'package:plumo/features/data_root/data/data_root_locks.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/data_root/domain/data_root_records.dart';
import 'package:plumo/features/data_root/domain/known_folders.dart';

import '../../../support/lock_child_process.dart';

/// Known folders over temporary folders: the real profile is never read.
final class _Folders implements KnownFolders {
  _Folders(this.local, this.roaming);

  final String local;
  final String roaming;
  KnownFolder? failing;

  @override
  KnownFolderLookup lookup(KnownFolder folder) => folder == failing
      ? KnownFolderUnavailable(folder, 'HRESULT 0x80070002')
      : KnownFolderFound(
          folder,
          folder == KnownFolder.localAppData ? local : roaming,
        );
}

final DateTime _t = DateTime.utc(2026, 11, 28, 12);

void main() {
  late Directory temp;
  late _Folders folders;
  late WindowsDataRootLocations at;
  final List<DataRootStartup> started = <DataRootStartup>[];

  setUpAll(LockChild.compile);

  setUp(() {
    temp = Directory.systemTemp.createTempSync('plumo_startup_');
    final String local = p.join(temp.path, 'Local');
    final String roaming = p.join(temp.path, 'Roaming \u{1D49C}');
    Directory(local).createSync();
    Directory(roaming).createSync();
    folders = _Folders(local, roaming);
    at = WindowsDataRootLocations(localAppData: local, roamingAppData: roaming);
  });

  tearDown(() async {
    for (final DataRootStartup s in started) {
      await s.release();
    }
    started.clear();
    temp.deleteSync(recursive: true);
  });

  /// This process's startup: one per test, as the app has one.
  DataRootStartup startup() {
    if (started.isEmpty) {
      started.add(
        DataRootStartup.windows(knownFolders: folders, now: () => _t),
      );
    }
    return started.single;
  }

  /// Every file and folder under [path], relative, sorted.
  List<String> tree(String path) => <String>[
    for (final FileSystemEntity e in Directory(path).listSync(recursive: true))
      p.relative(e.path, from: path),
  ]..sort();

  Future<RootId> makeRoot(
    String path, {
    RootId? id,
    DataRootMarker? marker,
  }) async {
    final RootId rootId = id ?? RootId.generate();
    Directory(path).createSync(recursive: true);
    await writeRecord(
      File(p.join(path, DataRootFileNames.marker)),
      (marker ?? DataRootMarker(rootId: rootId, createdAt: _t)).toJson(),
    );
    return rootId;
  }

  Future<void> writeBootstrap(Bootstrap bootstrap) async {
    Directory(at.bootstrapFolder).createSync(recursive: true);
    await writeRecord(File(at.bootstrapFile), bootstrap.toJson());
  }

  group('without a bootstrap', () {
    test('a first launch asks the user and creates no data root', () async {
      final StartupState state = await startup().run();
      expect(
        state,
        isA<StartupSetupNeeded>()
            .having(
              (StartupSetupNeeded s) => s.defaultRoot,
              'root',
              at.defaultRoot,
            )
            .having(
              (StartupSetupNeeded s) => s.defaultRootFound,
              'found',
              isFalse,
            ),
      );
      // Only the instance lock beside where the bootstrap will be.
      expect(tree(folders.local), <String>[
        'Plumo',
        p.join('Plumo', 'instance.lock'),
      ]);
      expect(tree(folders.roaming), isEmpty);
    });

    test('setting up the default root is explicit, and then ready', () async {
      final DataRootStartup s = startup();
      final StartupState state = await s.setUpDefaultRoot();
      expect(
        state,
        isA<StartupReady>()
            .having((StartupReady r) => r.root, 'root', at.defaultRoot)
            .having((StartupReady r) => r.layout, 'layout', AreaLayout.dataRoot)
            .having((StartupReady r) => r.legacy, 'legacy', isFalse),
      );
      final Bootstrap bootstrap = (await readRecord(
        File(at.bootstrapFile),
        Bootstrap.fromJson,
      ) as RecordFound<Bootstrap>).record;
      final DataRootMarker marker = (await readRecord(
        File(p.join(at.defaultRoot, DataRootFileNames.marker)),
        DataRootMarker.fromJson,
      ) as RecordFound<DataRootMarker>).record;
      expect(bootstrap.mode, RootMode.standard);
      expect(bootstrap.rootId, marker.rootId);
      expect(marker.state, MarkerState.active);

      // The next start uses it, and a second setup does not replace it.
      await s.release();
      expect(await startup().run(), isA<StartupReady>());
    });

    test('a default folder with other content is not taken over', () async {
      Directory(at.defaultRoot).createSync(recursive: true);
      File(p.join(at.defaultRoot, 'mine.txt')).writeAsStringSync('x');
      expect(
        await startup().setUpDefaultRoot(),
        isA<StartupSetupNeeded>().having(
          (StartupSetupNeeded s) => s.problem?.destination,
          'problem',
          DestinationProblem.notEmpty,
        ),
      );
      expect(tree(at.defaultRoot), <String>['mine.txt']);
      expect(File(at.bootstrapFile).existsSync(), isFalse);
    });

    test('Roaming data of an earlier version is offered to move, or used '
        'as it is for now', () async {
      final String legacy = at.legacyRoot;
      Directory(p.join(legacy, 'indexes')).createSync(recursive: true);
      File(p.join(legacy, 'vault_registry.json')).writeAsStringSync('{}');
      final List<String> before = tree(legacy);
      expect(
        await startup().run(),
        isA<StartupSetupNeeded>().having(
          (StartupSetupNeeded s) => s.legacyRoot,
          'legacy',
          legacy,
        ),
      );
      final StartupState state = await startup().useLegacyForNow();
      expect(
        state,
        isA<StartupReady>()
            .having((StartupReady r) => r.root, 'root', legacy)
            .having((StartupReady r) => r.layout, 'layout', AreaLayout.legacy)
            .having((StartupReady r) => r.legacy, 'legacy', isTrue),
      );
      // Nothing written into it, no bootstrap, no default root.
      expect(tree(legacy), before);
      expect(File(at.bootstrapFile).existsSync(), isFalse);
      expect(Directory(at.defaultRoot).existsSync(), isFalse);
    });

    test('an empty Roaming folder is no earlier data', () async {
      Directory(at.legacyRoot).createSync(recursive: true);
      expect(await startup().run(), isA<StartupSetupNeeded>());
    });

    test(
      'a marked default root without a bootstrap is never replaced',
      () async {
        // A reinstall, or a setup interrupted before its bootstrap.
        final RootId id = await makeRoot(at.defaultRoot);
        File(p.join(at.legacyRoot, 'settings.json'))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('{}');
        final StartupState state = await startup().run();
        expect(
          state,
          isA<StartupSetupNeeded>().having(
            (StartupSetupNeeded s) => s.defaultRootFound,
            'found',
            isTrue,
          ),
        );
        // Set-up refuses: it never creates over a root that is there.
        expect(await startup().setUpDefaultRoot(), isA<StartupSetupNeeded>());
        final DataRootMarker marker = (await readRecord(
          File(p.join(at.defaultRoot, DataRootFileNames.marker)),
          DataRootMarker.fromJson,
        ) as RecordFound<DataRootMarker>).record;
        expect(marker.rootId, id);
        expect(File(at.bootstrapFile).existsSync(), isFalse);
      },
    );

    test('a failed known-folder lookup stops with nothing created', () async {
      folders.failing = KnownFolder.roamingAppData;
      expect(await startup().run(), isA<StartupFoldersUnavailable>());
      expect(tree(folders.local), isEmpty);
    });
  });

  group('with a bootstrap', () {
    test('a custom root is used once its marker matches', () async {
      final String custom = p.join(temp.path, 'D drive', 'Plumo Data');
      final RootId id = await makeRoot(custom);
      await writeBootstrap(
        Bootstrap(mode: RootMode.custom, customPath: custom, rootId: id),
      );
      final StartupState state = await startup().run();
      expect(
        state,
        isA<StartupReady>().having((StartupReady r) => r.root, 'root', custom),
      );
      expect((state as StartupReady).instance!.roots.single.root, custom);
    });

    test('an unreadable bootstrap is reported and never overwritten', () async {
      Directory(at.bootstrapFolder).createSync(recursive: true);
      File(at.bootstrapFile).writeAsStringSync('{"version": 1, "mo');
      expect(await startup().run(), isA<StartupBootstrapUnreadable>());
      expect(File(at.bootstrapFile).readAsStringSync(), '{"version": 1, "mo');
      expect(Directory(at.defaultRoot).existsSync(), isFalse);
    });

    test('a bootstrap from a newer Plumo asks for an update', () async {
      Directory(at.bootstrapFolder).createSync(recursive: true);
      File(at.bootstrapFile).writeAsStringSync('{"version": 7}');
      expect(await startup().run(), isA<StartupNeedsNewerPlumo>());
    });

    test('a missing root is unavailable, and nothing is created', () async {
      final String custom = p.join(temp.path, 'unplugged', 'Data');
      await writeBootstrap(
        Bootstrap(
          mode: RootMode.custom,
          customPath: custom,
          rootId: RootId.generate(),
        ),
      );
      expect(
        await startup().run(),
        isA<StartupRootUnavailable>().having(
          (StartupRootUnavailable s) => s.root,
          'root',
          custom,
        ),
      );
      expect(Directory(p.join(temp.path, 'unplugged')).existsSync(), isFalse);
    });

    test('a root on a missing drive is unavailable', () async {
      final String? free = <String>[
        for (int c = 'Z'.codeUnitAt(0); c >= 'D'.codeUnitAt(0); c--)
          String.fromCharCode(c),
      ].where((String d) => !Directory('$d:\\').existsSync()).firstOrNull;
      if (free == null) {
        markTestSkipped('every drive letter is in use');
        return;
      }
      await writeBootstrap(
        Bootstrap(
          mode: RootMode.custom,
          customPath: '$free:\\PlumoData',
          rootId: RootId.generate(),
        ),
      );
      expect(await startup().run(), isA<StartupRootUnavailable>());
    }, skip: Platform.isWindows ? false : 'Windows only');

    test('a root that went missing is used again on Try again', () async {
      final RootId id = RootId.generate();
      await writeBootstrap(Bootstrap(mode: RootMode.standard, rootId: id));
      final DataRootStartup s = startup();
      expect(await s.run(), isA<StartupRootUnavailable>());
      await makeRoot(at.defaultRoot, id: id); // the drive is back
      expect(await s.run(), isA<StartupReady>());
    });

    test('a folder without a marker is not taken, and not changed', () async {
      Directory(at.defaultRoot).createSync(recursive: true);
      File(p.join(at.defaultRoot, 'other.txt')).writeAsStringSync('x');
      await writeBootstrap(
        Bootstrap(mode: RootMode.standard, rootId: RootId.generate()),
      );
      expect(await startup().run(), isA<StartupNotADataRoot>());
      expect(tree(at.defaultRoot), <String>['other.txt']);
    });

    test(
      'a marker of another root, or unreadable, is the wrong root',
      () async {
        final RootId expected = RootId.generate();
        final RootId other = await makeRoot(at.defaultRoot);
        await writeBootstrap(
          Bootstrap(mode: RootMode.standard, rootId: expected),
        );
        expect(
          await startup().run(),
          isA<StartupWrongRoot>()
              .having((StartupWrongRoot s) => s.expected, 'expected', expected)
              .having((StartupWrongRoot s) => s.found, 'found', other),
        );
        File(p.join(at.defaultRoot, DataRootFileNames.marker))
            .writeAsStringSync('torn');
        expect(
          await startup().run(),
          isA<StartupWrongRoot>().having(
            (StartupWrongRoot s) => s.found,
            'found',
            isNull,
          ),
        );
      },
    );

    test('a retired root names its successor and is not used', () async {
      final RootId id = RootId.generate();
      final RootId next = RootId.generate();
      await makeRoot(
        at.defaultRoot,
        marker: DataRootMarker(rootId: id, createdAt: _t).retiredFor(next),
      );
      await writeBootstrap(Bootstrap(mode: RootMode.standard, rootId: id));
      expect(
        await startup().run(),
        isA<StartupRootRetired>().having(
          (StartupRootRetired s) => s.successor,
          'successor',
          next,
        ),
      );
    });

    test('a marker from a newer Plumo asks for an update', () async {
      final RootId id = RootId.generate();
      Directory(at.defaultRoot).createSync(recursive: true);
      File(p.join(at.defaultRoot, DataRootFileNames.marker))
          .writeAsStringSync('{"version": 4}');
      await writeBootstrap(Bootstrap(mode: RootMode.standard, rootId: id));
      expect(await startup().run(), isA<StartupNeedsNewerPlumo>());
    });

    test('a root holding a lease of a move it does not know is busy', () async {
      final RootId id = await makeRoot(at.defaultRoot);
      await writeBootstrap(Bootstrap(mode: RootMode.standard, rootId: id));
      final File lease = File(p.join(at.defaultRoot, DataRootFileNames.lease));
      await writeRecord(
        lease,
        MigrationLease(
          moveId: MoveId.generate(),
          role: LeaseRole.source,
          otherRootId: RootId.generate(),
          startedAt: _t,
        ).toJson(),
      );
      expect(await startup().run(), isA<StartupRootMidMove>());
      lease.writeAsStringSync('torn');
      expect(await startup().run(), isA<StartupRootMidMove>());
    });

    test('a root whose lock file cannot be opened is inaccessible', () async {
      final RootId id = await makeRoot(at.defaultRoot);
      await writeBootstrap(Bootstrap(mode: RootMode.standard, rootId: id));
      final File lock = File(p.join(at.defaultRoot, DataRootFileNames.rootLock))
        ..writeAsStringSync('');
      Future<void> readOnly(bool on) => Platform.isWindows
          ? Process.run('attrib', <String>[on ? '+R' : '-R', lock.path])
          : Process.run('chmod', <String>[on ? '444' : '644', lock.path]);
      await readOnly(true);
      addTearDown(() => readOnly(false));
      expect(await startup().run(), isA<StartupRootInaccessible>());
    });
  });

  group('an unfinished root change', () {
    late RootId source;
    late RootId destination;
    late String destinationPath;

    setUp(() async {
      destinationPath = p.join(temp.path, 'New Root');
      source = await makeRoot(at.defaultRoot);
      destination = await makeRoot(destinationPath);
    });

    RootMove move(MoveState state) => RootMove(
      id: MoveId('00112233445566778899aabbccddeeff'),
      state: state,
      source: RootLocation(path: at.defaultRoot, rootId: source),
      destination: RootLocation(path: destinationPath, rootId: destination),
      startedAt: _t,
    );

    Bootstrap bootstrapIn(MoveState state) => Bootstrap(
      mode: state.usesDestination ? RootMode.custom : RootMode.standard,
      customPath: state.usesDestination ? destinationPath : null,
      rootId: state.usesDestination ? destination : source,
      move: state == MoveState.complete ? null : move(state),
    );

    Future<void> leaseDestination() => writeRecord(
      File(p.join(destinationPath, DataRootFileNames.lease)),
      MigrationLease(
        moveId: move(MoveState.switched).id,
        role: LeaseRole.destination,
        otherRootId: source,
        startedAt: _t,
      ).toJson(),
    );

    test('copying or rolling back is undone before anything opens', () async {
      for (final MoveState state in <MoveState>[
        MoveState.copying,
        MoveState.rollingBack,
      ]) {
        await writeBootstrap(bootstrapIn(state));
        final DataRootStartup s = startup();
        expect(
          await s.run(),
          isA<StartupReady>()
              .having((StartupReady r) => r.root, 'root', at.defaultRoot)
              .having(
                (StartupReady r) => r.notice,
                'notice',
                MoveNotice.undone,
              ),
          reason: state.json,
        );
        final RecordRead<Bootstrap> after = await readRecord(
          File(at.bootstrapFile),
          Bootstrap.fromJson,
        );
        expect(
          (after as RecordFound<Bootstrap>).record.move,
          isNull,
          reason: state.json,
        );
        await s.release();
      }
    });

    test(
      'once switched, the destination is verified, with both roots locked',
      () async {
        await writeBootstrap(bootstrapIn(MoveState.switched));
        await leaseDestination();
        final StartupState state = await startup().run();
        expect(
          state,
          isA<StartupVerifying>()
              .having((StartupVerifying v) => v.root, 'root', destinationPath)
              .having(
                (StartupVerifying v) => v.layout,
                'layout',
                AreaLayout.dataRoot,
              ),
        );
        // Another bootstrap gets into neither root.
        Directory(p.join(temp.path, 'Other')).createSync();
        for (final String root in <String>[at.defaultRoot, destinationPath]) {
          final LockChild outsider = await LockChild.start(
            <Map<String, Object?>>[
              instanceStep(p.join(temp.path, 'Other', 'Plumo', 'i.lock')),
              rootStep(root),
            ],
          );
          expect(outsider.outcomes, <String>['acquired', 'busy'], reason: root);
          await outsider.release();
        }
      },
    );

    test('a switched move whose destination is not the copy is undone, '
        'and the destination is left as it is', () async {
      await writeBootstrap(bootstrapIn(MoveState.switched));
      final RootId other = await makeRoot(
        destinationPath,
        id: RootId.generate(),
      );
      final StartupState state = await startup().run();
      expect(
        state,
        isA<StartupReady>()
            .having((StartupReady r) => r.root, 'root', at.defaultRoot)
            .having((StartupReady r) => r.notice, 'notice', MoveNotice.undone),
      );
      final RecordRead<DataRootMarker> marker = await readRecord(
        File(p.join(destinationPath, DataRootFileNames.marker)),
        DataRootMarker.fromJson,
      );
      expect((marker as RecordFound<DataRootMarker>).record.rootId, other);
    });
  });

  group('competing instances', () {
    test('a second instance is told Plumo is already running', () async {
      final LockChild running = await LockChild.start(<Map<String, Object?>>[
        instanceStep(at.instanceLockFile),
      ]);
      expect(running.outcomes, <String>['acquired']);
      expect(await startup().run(), isA<StartupAlreadyRunning>());
      await running.release();
      expect(await startup().run(), isA<StartupSetupNeeded>());
    });

    test('a root used through another bootstrap is busy, then free', () async {
      final RootId id = await makeRoot(at.defaultRoot);
      await writeBootstrap(Bootstrap(mode: RootMode.standard, rootId: id));
      Directory(p.join(temp.path, 'Other')).createSync();
      final LockChild other = await LockChild.start(<Map<String, Object?>>[
        instanceStep(p.join(temp.path, 'Other', 'Plumo', 'i.lock')),
        rootStep(at.defaultRoot),
      ]);
      final DataRootStartup s = startup();
      expect(await s.run(), isA<StartupRootBusy>());
      await other.release();
      expect(await s.run(), isA<StartupReady>());
    });

    test('a killed instance leaves nothing that blocks the next', () async {
      final RootId id = await makeRoot(at.defaultRoot);
      await writeBootstrap(Bootstrap(mode: RootMode.standard, rootId: id));
      final LockChild doomed = await LockChild.start(<Map<String, Object?>>[
        instanceStep(at.instanceLockFile),
        rootStep(at.defaultRoot),
      ]);
      await doomed.kill(
        released: <String>[
          at.instanceLockFile,
          p.join(at.defaultRoot, DataRootFileNames.rootLock),
        ],
      );
      expect(await startup().run(), isA<StartupReady>());
    });
  });

  test('Android keeps its support directory and creates nothing', () async {
    final Directory support = Directory(p.join(temp.path, 'files'))
      ..createSync();
    File(p.join(support.path, 'vault_registry.json')).writeAsStringSync('{}');
    final StartupState state = await DataRootStartup.android(
      supportDirectory: () async => support.path,
    ).run();
    expect(
      state,
      isA<StartupReady>()
          .having((StartupReady r) => r.root, 'root', support.path)
          .having((StartupReady r) => r.layout, 'layout', AreaLayout.legacy)
          .having((StartupReady r) => r.instance, 'locks', isNull),
    );
    expect(tree(support.path), <String>['vault_registry.json']);
  });

  test('the instance lock stays held across attempts, roots do not', () async {
    final RootId id = await makeRoot(at.defaultRoot);
    await writeBootstrap(Bootstrap(mode: RootMode.standard, rootId: id));
    final DataRootStartup s = startup();
    final StartupReady first = await s.run() as StartupReady;
    final StartupReady second = await s.run() as StartupReady;
    expect(identical(first.instance, second.instance), isTrue);
    expect(second.instance!.roots, hasLength(1));
    await s.release();
    expect(second.instance!.isHeld, isFalse);
    final LockAttempt<InstanceLock> again = await acquireInstanceLock(
      at.instanceLockFile,
    );
    expect(again, isA<LockAcquired<InstanceLock>>());
    await (again as LockAcquired<InstanceLock>).lock.release();
  });
}
