import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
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

import '../../../support/lock_child_process.dart';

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
  DriveKind kind = DriveKind.fixed;

  @override
  Future<VolumeFacts> inspect(String folder) async =>
      VolumeFacts(kind: kind, fileSystem: 'NTFS', freeBytes: 1 << 40);
}

/// An area that checks its file is there and is JSON, as the registry
/// does; [failing] makes it fail.
final class _Area implements DataArea {
  _Area(this.path);

  final String path;
  static bool failing = false;

  @override
  String get name => 'vaults';

  @override
  AreaGroup get group => AreaGroup.durable;

  @override
  List<String> get paths => <String>[path];

  @override
  Future<void> prepare() async {}

  @override
  Future<AreaValidation> validate(String root) async {
    if (failing) {
      return const AreaInvalid('damaged');
    }
    final File file = File(resolveAreaPath(root, path));
    if (!file.existsSync()) {
      return const AreaValid();
    }
    try {
      jsonDecode(file.readAsStringSync());
      return const AreaValid();
    } on FormatException {
      return const AreaInvalid('not JSON');
    }
  }
}

final class _Crash extends Error {
  _Crash(this.step);

  final String step;

  @override
  String toString() => 'crash at $step';
}

final DateTime _t = DateTime.utc(2026, 11, 28, 12);

/// A drive letter that is not in use, or null.
String? _missingDrive() {
  for (final String letter in 'QRSTUVWXYZ'.split('')) {
    if (!Directory('$letter:\\').existsSync()) {
      return letter;
    }
  }
  return null;
}

void main() {
  late Directory temp;
  late _Folders folders;
  late WindowsDataRootLocations at;
  late _Volumes volumes;
  late String program;
  final List<DataRootStartup> started = <DataRootStartup>[];

  setUpAll(LockChild.compile);

  setUp(() {
    _Area.failing = false;
    temp = Directory(
      Directory.systemTemp
          .createTempSync('plumo_setup_')
          .resolveSymbolicLinksSync(),
    );
    final String local = p.join(temp.path, 'Local');
    final String roaming = p.join(temp.path, 'Roaming');
    Directory(local).createSync();
    Directory(roaming).createSync();
    program = p.join(temp.path, 'Program');
    Directory(program).createSync();
    folders = _Folders(local, roaming);
    at = WindowsDataRootLocations(localAppData: local, roamingAppData: roaming);
    volumes = _Volumes();
  });

  tearDown(() async {
    for (final DataRootStartup s in started) {
      await s.release();
    }
    started.clear();
    temp.deleteSync(recursive: true);
  });

  /// A new Plumo process; the ones before it have ended.
  Future<DataRootStartup> process({StepHook? hook}) async {
    for (final DataRootStartup s in started) {
      await s.release();
    }
    started.clear();
    final DataRootStartup s = DataRootStartup.windows(
      knownFolders: folders,
      now: () => _t,
      moveHook: hook,
      volumes: volumes,
      programFolder: program,
      areasOver: (String root, AreaLayout layout) =>
          DataRootManager(<DataArea>[_Area(layout.registry)]),
    );
    started.add(s);
    return s;
  }

  Future<RecordRead<Bootstrap>> bootstrap() =>
      readRecord(File(at.bootstrapFile), Bootstrap.fromJson);

  Future<RootId> makeRoot(String path, {DataRootMarker? marker}) async {
    final RootId id = RootId.generate();
    Directory(path).createSync(recursive: true);
    await writeRecord(
      File(p.join(path, DataRootFileNames.marker)),
      (marker ?? DataRootMarker(rootId: id, createdAt: _t)).toJson(),
    );
    File(p.join(path, 'vaults', 'registry.json'))
      ..parent.createSync()
      ..writeAsStringSync('{"version":1,"vaults":[]}');
    return marker?.rootId ?? id;
  }

  List<String> tree(String path) => <String>[
    for (final FileSystemEntity e in Directory(path).listSync(recursive: true))
      p.relative(e.path, from: path),
  ]..sort();

  Matcher setupWith(SetupProblemKind kind) => isA<StartupSetupNeeded>().having(
    (StartupSetupNeeded s) => s.problem?.kind,
    'problem',
    kind,
  );

  group('a fresh installation', () {
    test('offers setup and creates nothing until the user chooses', () async {
      final StartupState state = await (await process()).run();
      expect(
        state,
        isA<StartupSetupNeeded>()
            .having(
              (StartupSetupNeeded s) => s.defaultRootFound,
              'found',
              false,
            )
            .having((StartupSetupNeeded s) => s.legacyRoot, 'legacy', isNull),
      );
      expect(Directory(at.defaultRoot).existsSync(), isFalse);
      expect(File(at.bootstrapFile).existsSync(), isFalse);
    });

    test('a new root at the default place', () async {
      final StartupState state = await (await process()).setUpNewRoot();
      expect((state as StartupReady).root, at.defaultRoot);
      final Bootstrap b = (await bootstrap() as RecordFound<Bootstrap>).record;
      expect(b.mode, RootMode.standard);
    });

    test('a new root at a chosen place, on any local drive', () async {
      final String chosen = p.join(temp.path, 'D', 'Plumo Data');
      Directory(p.dirname(chosen)).createSync();
      final StartupState state = await (await process()).setUpNewRoot(chosen);
      expect((state as StartupReady).root, chosen);
      final Bootstrap b = (await bootstrap() as RecordFound<Bootstrap>).record;
      expect(b.mode, RootMode.custom);
      expect(b.customPath, chosen);
      expect(tree(chosen), <String>[
        DataRootFileNames.marker,
        DataRootFileNames.rootLock,
      ]);
    });

    test('a new root is never put over anything', () async {
      final String chosen = p.join(temp.path, 'Mine');
      Directory(chosen).createSync();
      File(p.join(chosen, 'notes.txt')).writeAsStringSync('mine');
      final DataRootStartup s = await process();
      expect(
        await s.setUpNewRoot(chosen),
        isA<StartupSetupNeeded>().having(
          (StartupSetupNeeded n) => n.problem?.destination,
          'problem',
          DestinationProblem.notEmpty,
        ),
      );
      expect(tree(chosen), <String>['notes.txt']);
      expect(File(at.bootstrapFile).existsSync(), isFalse);
      for (final String reserved in <String>[
        at.bootstrapFolder,
        p.join(at.bootstrapFolder, 'Other'),
        p.join(program, 'data'),
      ]) {
        expect(
          await s.setUpNewRoot(reserved),
          setupWith(SetupProblemKind.destinationRefused),
          reason: reserved,
        );
      }
      volumes.kind = DriveKind.network;
      expect(
        await s.setUpNewRoot(p.join(temp.path, 'Share')),
        setupWith(SetupProblemKind.destinationRefused),
      );
      expect(File(at.bootstrapFile).existsSync(), isFalse);
    });

    test('the problem is shown once, then setup is as before', () async {
      final DataRootStartup s = await process();
      await s.setUpNewRoot(p.join(temp.path, 'nothing', 'Data'));
      expect(
        await s.run(),
        isA<StartupSetupNeeded>().having(
          (StartupSetupNeeded n) => n.problem,
          'problem',
          isNull,
        ),
      );
    });
  });

  group('after a Windows reinstall', () {
    test('the data folder found at the default place is checked, then '
        'used', () async {
      final RootId id = await makeRoot(at.defaultRoot);
      final DataRootStartup s = await process();
      expect(
        await s.run(),
        isA<StartupSetupNeeded>().having(
          (StartupSetupNeeded n) => n.defaultRootFound,
          'found',
          isTrue,
        ),
      );
      final StartupState verifying = await s.useExistingRoot(at.defaultRoot);
      expect(
        verifying,
        isA<StartupVerifying>()
            .having((StartupVerifying v) => v.adopting, 'adopting', id)
            .having((StartupVerifying v) => v.move, 'move', isNull),
      );
      expect(
        await bootstrap(),
        isA<RecordMissing<Bootstrap>>(),
        reason: 'no bootstrap before the check passes',
      );
      final StartupState state = await s.finishVerification(passed: true);
      expect((state as StartupReady).root, at.defaultRoot);
      expect(
        (await bootstrap() as RecordFound<Bootstrap>).record,
        Bootstrap(mode: RootMode.standard, rootId: id),
      );
    });

    test('a data folder on another drive is browsed for, checked, and '
        'used', () async {
      final String other = p.join(temp.path, 'D', 'PlumoData');
      final RootId id = await makeRoot(other);
      final DataRootStartup s = await process();
      expect(await s.useExistingRoot(other), isA<StartupVerifying>());
      final StartupState state = await s.finishVerification(passed: true);
      expect((state as StartupReady).root, other);
      expect(
        (await bootstrap() as RecordFound<Bootstrap>).record,
        Bootstrap(mode: RootMode.custom, customPath: other, rootId: id),
      );
    });

    test('a folder whose data does not pass is not used', () async {
      final String other = p.join(temp.path, 'D', 'PlumoData');
      await makeRoot(other);
      final List<String> before = tree(other)
        ..remove(DataRootFileNames.rootLock);
      final DataRootStartup s = await process();
      await s.useExistingRoot(other);
      expect(
        await s.finishVerification(passed: false),
        setupWith(SetupProblemKind.failedChecks),
      );
      expect(File(at.bootstrapFile).existsSync(), isFalse);
      expect(tree(other)..remove(DataRootFileNames.rootLock), before);
    });

    test('an interrupted check leaves no bootstrap, and setup again', () async {
      await makeRoot(at.defaultRoot);
      final DataRootStartup s = await process();
      await s.useExistingRoot(at.defaultRoot);
      // The process ends during the check.
      final StartupState state = await (await process()).run();
      expect(state, isA<StartupSetupNeeded>());
      expect(File(at.bootstrapFile).existsSync(), isFalse);
    });
  });

  group('a folder that cannot be used', () {
    Future<void> refused(String path, SetupProblemKind kind) async {
      final List<String>? before =
          !path.startsWith(r'\') && Directory(path).existsSync()
          ? tree(path)
          : null;
      expect(
        await (await process()).useExistingRoot(path),
        setupWith(kind),
        reason: path,
      );
      expect(File(at.bootstrapFile).existsSync(), isFalse);
      if (before != null) {
        expect(tree(path), before, reason: 'nothing was written in it');
      }
    }

    test('without a marker', () async {
      final String folder = p.join(temp.path, 'Photos');
      Directory(folder).createSync();
      File(p.join(folder, 'a.jpg')).writeAsStringSync('x');
      await refused(folder, SetupProblemKind.notADataRoot);
    });

    test('with an unreadable marker', () async {
      final String folder = p.join(temp.path, 'Torn');
      Directory(folder).createSync();
      File(p.join(folder, DataRootFileNames.marker)).writeAsStringSync('{"v');
      await refused(folder, SetupProblemKind.notADataRoot);
    });

    test('that was retired by a move', () async {
      final String folder = p.join(temp.path, 'Old');
      await makeRoot(
        folder,
        marker: DataRootMarker(
          rootId: RootId.generate(),
          createdAt: _t,
          state: MarkerState.retired,
          successor: RootId.generate(),
        ),
      );
      await refused(folder, SetupProblemKind.retired);
    });

    test('in the middle of a move', () async {
      final String folder = p.join(temp.path, 'Moving');
      final RootId id = await makeRoot(folder);
      await writeRecord(
        File(p.join(folder, DataRootFileNames.lease)),
        MigrationLease(
          moveId: MoveId.generate(),
          role: LeaseRole.source,
          otherRootId: RootId.generate(),
          startedAt: _t,
        ).toJson(),
      );
      expect(id, isNotNull);
      await refused(folder, SetupProblemKind.midMove);
    });

    test('from a newer Plumo', () async {
      final String folder = p.join(temp.path, 'Newer');
      Directory(folder).createSync();
      File(p.join(folder, DataRootFileNames.marker))
          .writeAsStringSync('{"version": 99}');
      await refused(folder, SetupProblemKind.newerPlumo);
    });

    test('that is gone, or on a drive that is not there', () async {
      await refused(p.join(temp.path, 'Gone'), SetupProblemKind.unavailable);
      final String? letter = _missingDrive();
      if (letter != null) {
        await refused('$letter:\\PlumoData', SetupProblemKind.unavailable);
      }
    });

    test('that is a file', () async {
      final String file = p.join(temp.path, 'file');
      File(file).writeAsStringSync('x');
      await refused(file, SetupProblemKind.notAFolder);
    });

    test('on a network share', () async {
      await refused(r'\\server\share\Plumo', SetupProblemKind.notLocal);
      final String folder = p.join(temp.path, 'Mapped');
      await makeRoot(folder);
      volumes.kind = DriveKind.network;
      await refused(folder, SetupProblemKind.notLocal);
    });

    test("Plumo's own folders", () async {
      await refused(at.bootstrapFolder, SetupProblemKind.reservedFolder);
      await refused(program, SetupProblemKind.reservedFolder);
    });

    test('in use by another Plumo', () async {
      final String folder = p.join(temp.path, 'Busy');
      await makeRoot(folder);
      Directory(p.join(temp.path, 'Other')).createSync();
      final LockChild other = await LockChild.start(<Map<String, Object?>>[
        instanceStep(p.join(temp.path, 'Other', 'Plumo', 'i.lock')),
        rootStep(folder),
      ]);
      try {
        expect(
          await (await process()).useExistingRoot(folder),
          setupWith(SetupProblemKind.busy),
        );
      } finally {
        await other.release();
      }
    });
  });

  group('an upgrade from the Roaming folder', () {
    late RootManifest legacyContent;

    setUp(() async {
      void write(String relative, String text) {
        File(p.joinAll(<String>[at.legacyRoot, ...relative.split('/')]))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(text);
      }

      write('vault_registry.json', '{"version":1,"vaults":[]}');
      write('settings.json', '{"version":1}');
      write('workspace/v.json', '{}');
      write('indexes/v/index.sqlite', 'database');
      write('link_offers/v.json', '[]');
      write('not plumo.txt', 'left alone');
      legacyContent = await readRootManifest(at.legacyRoot);
    });

    Future<void> expectStillLegacy(StartupState state) async {
      expect(
        state,
        isA<StartupSetupNeeded>().having(
          (StartupSetupNeeded s) => s.legacyRoot,
          'legacy',
          at.legacyRoot,
        ),
      );
      expect(File(at.bootstrapFile).existsSync(), isFalse);
      expect(
        legacyContent.differencesFrom(await readRootManifest(at.legacyRoot)),
        isEmpty,
      );
      expect(
        File(p.join(at.legacyRoot, DataRootFileNames.lease)).existsSync(),
        isFalse,
      );
    }

    Future<void> expectMoved(StartupState state) async {
      expect(
        state,
        isA<StartupReady>()
            .having((StartupReady r) => r.root, 'root', at.defaultRoot)
            .having((StartupReady r) => r.layout, 'layout', AreaLayout.dataRoot)
            .having(
              (StartupReady r) => r.notice,
              'notice',
              anyOf(isNull, MoveNotice.moved),
            ),
      );
      final Bootstrap b = (await bootstrap() as RecordFound<Bootstrap>).record;
      expect(b.mode, RootMode.standard);
      expect(b.move, isNull);
      expect(
        legacyContent
            .mapped(legacyToDataRoot)
            .differencesFrom(await readRootManifest(at.defaultRoot)),
        isEmpty,
      );
      // Only what is not Plumo's is left in the Roaming folder.
      expect(tree(at.legacyRoot), <String>['not plumo.txt']);
    }

    test(
      'is offered, and nothing is written before the user chooses',
      () async {
        await expectStillLegacy(await (await process()).run());
      },
    );

    test('moves it with the verified move, then removes it', () async {
      final DataRootStartup s = await process();
      final StartupState verifying = await s.moveLegacyData();
      expect(
        verifying,
        isA<StartupVerifying>()
            .having((StartupVerifying v) => v.root, 'root', at.defaultRoot)
            .having(
              (StartupVerifying v) => v.move?.legacySource,
              'legacy',
              isTrue,
            ),
      );
      // Until verified, the Roaming folder is untouched.
      expect(
        legacyContent.differencesFrom(await readRootManifest(at.legacyRoot)),
        isEmpty,
      );
      await expectMoved(await s.finishVerification(passed: true));
      await expectMoved(await (await process()).run());
    });

    test('a failed verification leaves it as it was, and says so', () async {
      final DataRootStartup s = await process();
      await s.moveLegacyData();
      final StartupState state = await s.finishVerification(passed: false);
      expect((state as StartupSetupNeeded).notice, MoveNotice.undone);
      await expectStillLegacy(state);
      expect(
        Directory(at.defaultRoot).listSync().map((e) => p.basename(e.path)),
        everyElement(DataRootFileNames.rootLock),
      );
    });

    test('a copy that does not validate is undone at once', () async {
      _Area.failing = true;
      final StartupState state = await (await process()).moveLegacyData();
      expect(state, setupWith(SetupProblemKind.moveFailed));
      await expectStillLegacy(state);
    });

    test(
      'is refused over a data folder already at the default place',
      () async {
        await makeRoot(at.defaultRoot);
        expect(
          await (await process()).moveLegacyData(),
          setupWith(SetupProblemKind.destinationRefused),
        );
        await expectStillLegacy(await (await process()).run());
      },
    );

    test('can be used as it is for now, writing nothing', () async {
      final StartupState state = await (await process()).useLegacyForNow();
      expect(
        state,
        isA<StartupReady>()
            .having((StartupReady r) => r.legacy, 'legacy', isTrue)
            .having((StartupReady r) => r.layout, 'layout', AreaLayout.legacy),
      );
      await expectStillLegacy(await (await process()).run());
    });

    test(
      'a Roaming folder holding a lease without a bootstrap is busy',
      () async {
        await writeRecord(
          File(p.join(at.legacyRoot, DataRootFileNames.lease)),
          MigrationLease(
            moveId: MoveId.generate(),
            role: LeaseRole.source,
            otherRootId: RootId.generate(),
            startedAt: _t,
          ).toJson(),
        );
        expect(await (await process()).run(), isA<StartupRootMidMove>());
      },
    );

    group('interrupted', () {
      StepHook crashAt(String step) => (String at) async {
        if (at == step) {
          throw _Crash(at);
        }
      };

      for (final String step in <String>[
        'destinationReady',
        'recorded',
        'destinationLease',
        'sourceLease',
        'copied',
        'marker',
        'validated',
      ]) {
        test('while copying, at $step: undone at the next start', () async {
          await expectLater(
            (await process(hook: crashAt(step))).moveLegacyData(),
            throwsA(isA<_Crash>()),
          );
          final StartupState state = await (await process()).run();
          await expectStillLegacy(state);
          await expectStillLegacy(await (await process()).run());
        });
      }

      test('right after the switch: verified at the next start', () async {
        await expectLater(
          (await process(hook: crashAt('switched'))).moveLegacyData(),
          throwsA(isA<_Crash>()),
        );
        final DataRootStartup s = await process();
        expect(await s.run(), isA<StartupVerifying>());
        await expectMoved(await s.finishVerification(passed: true));
      });

      for (final String step in <String>[
        'completed',
        'sourceEmptied',
        'sourceLeaseRemoved',
        'sourceRemoved',
        'destinationLeaseRemoved',
        'cleared',
      ]) {
        test(
          'while completing, at $step: finished at the next start',
          () async {
            final DataRootStartup s = await process(hook: crashAt(step));
            await s.moveLegacyData();
            await expectLater(
              s.finishVerification(passed: true),
              throwsA(isA<_Crash>()),
            );
            await expectMoved(await (await process()).run());
            await expectMoved(await (await process()).run());
          },
        );
      }

      for (final String step in <String>[
        'rollingBack',
        'discarded',
        'cleared',
      ]) {
        test(
          'while rolling back, at $step: finished at the next start',
          () async {
            final DataRootStartup s = await process(hook: crashAt(step));
            await s.moveLegacyData();
            await expectLater(
              s.finishVerification(passed: false),
              throwsA(isA<_Crash>()),
            );
            await expectStillLegacy(await (await process()).run());
          },
        );
      }
    });
  });

  test('Android keeps its support directory, and offers no setup', () async {
    final String support = p.join(temp.path, 'files');
    final DataRootStartup android = DataRootStartup.android(
      supportDirectory: () async => support,
    );
    for (final Future<StartupState> Function() step
        in <Future<StartupState> Function()>[
          android.run,
          android.setUpNewRoot,
          () => android.useExistingRoot(temp.path),
          android.moveLegacyData,
          android.useLegacyForNow,
        ]) {
      expect(
        await step(),
        isA<StartupReady>()
            .having((StartupReady r) => r.root, 'root', support)
            .having((StartupReady r) => r.layout, 'layout', AreaLayout.legacy),
      );
    }
    expect(Directory(support).existsSync(), isFalse);
  });
}
