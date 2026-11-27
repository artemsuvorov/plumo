import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/data/data_root_locks.dart';
import 'package:plumo/features/data_root/domain/data_root_records.dart';

import '../../../support/lock_child_process.dart';

void main() {
  late Directory temp;
  late String local;
  late String instanceLock;
  late String rootA;
  late String rootB;

  setUpAll(LockChild.compile);

  setUp(() {
    temp = Directory.systemTemp.createTempSync('plumo_locks_');
    // Stands in for %LOCALAPPDATA%; the real profile is never touched.
    local = p.join(temp.path, 'Local \u{1D49C}');
    Directory(local).createSync();
    instanceLock = p.join(local, 'Plumo', DataRootFileNames.instanceLock);
    rootA = p.join(temp.path, 'Root A');
    rootB = p.join(temp.path, 'Root \u{41F}');
    for (final String root in <String>[rootA, rootB]) {
      Directory(root).createSync();
      File(p.join(root, DataRootFileNames.marker)).writeAsStringSync('{}');
    }
  });

  tearDown(() => temp.deleteSync(recursive: true));

  Future<InstanceLock> takeInstance() async => (await acquireInstanceLock(
    instanceLock,
  ) as LockAcquired<InstanceLock>).lock;

  group('in one process', () {
    test('the instance lock is taken once, and again after release', () async {
      final InstanceLock lock = await takeInstance();
      expect(
        await acquireInstanceLock(instanceLock),
        isA<LockBusy<InstanceLock>>(),
      );
      await lock.release();
      await lock.release(); // idempotent
      final InstanceLock again = await takeInstance();
      await again.release();
    });

    test('a root lock needs a held instance lock', () async {
      final InstanceLock lock = await takeInstance();
      await lock.release();
      expect(() => acquireRootLock(lock, rootA), throwsStateError);
    });

    test('releasing the instance lock releases its root locks', () async {
      final InstanceLock lock = await takeInstance();
      final RootLock root =
          (await acquireRootLock(lock, rootA) as LockAcquired<RootLock>).lock;
      expect(await acquireRootLock(lock, rootA), isA<LockBusy<RootLock>>());
      await lock.release();
      expect(root.isHeld, isFalse);
      final InstanceLock again = await takeInstance();
      expect(
        await acquireRootLock(again, rootA),
        isA<LockAcquired<RootLock>>(),
      );
      await again.release();
    });

    test('an old lock file is no lock, and is left as it was', () async {
      // Left behind by a process that ended: existence means nothing.
      Directory(p.dirname(instanceLock)).createSync();
      File(instanceLock).writeAsStringSync('stale');
      final File rootLockFile = File(p.join(rootA, DataRootFileNames.rootLock))
        ..writeAsStringSync('stale');
      final InstanceLock lock = await takeInstance();
      expect(await acquireRootLock(lock, rootA), isA<LockAcquired<RootLock>>());
      await lock.release();
      expect(File(instanceLock).readAsStringSync(), 'stale');
      expect(rootLockFile.readAsStringSync(), 'stale');
    });

    test('creates the bootstrap folder for its lock, never above it', () async {
      final InstanceLock lock = await takeInstance();
      expect(Directory(p.dirname(instanceLock)).existsSync(), isTrue);
      await lock.release();

      final String nowhere = p.join(
        temp.path,
        'absent',
        'Plumo',
        'instance.lock',
      );
      expect(
        await acquireInstanceLock(nowhere),
        isA<LockUnavailable<InstanceLock>>(),
      );
      expect(Directory(p.join(temp.path, 'absent')).existsSync(), isFalse);
    });
  });

  group('roots that cannot be locked, with nothing created or changed', () {
    late InstanceLock lock;

    setUp(() async => lock = await takeInstance());
    tearDown(() => lock.release());

    List<String> listing(String folder) => <String>[
      for (final FileSystemEntity e in Directory(folder).listSync())
        p.basename(e.path),
    ]..sort();

    test('a missing folder is unavailable and not created', () async {
      final String missing = p.join(temp.path, 'gone', 'Data');
      expect(
        await acquireRootLock(lock, missing),
        isA<LockUnavailable<RootLock>>(),
      );
      expect(Directory(p.join(temp.path, 'gone')).existsSync(), isFalse);
    });

    test('a file where the folder should be is unavailable', () async {
      final File file = File(p.join(temp.path, 'a file'))
        ..writeAsStringSync('x');
      expect(
        await acquireRootLock(lock, file.path),
        isA<LockUnavailable<RootLock>>(),
      );
      expect(file.readAsStringSync(), 'x');
    });

    test('a missing drive is unavailable', () async {
      final String? free = <String>[
        for (int c = 'Z'.codeUnitAt(0); c >= 'D'.codeUnitAt(0); c--)
          String.fromCharCode(c),
      ].where((String d) => !Directory('$d:\\').existsSync()).firstOrNull;
      if (free == null) {
        markTestSkipped('every drive letter is in use');
        return;
      }
      expect(
        await acquireRootLock(lock, '$free:\\PlumoData'),
        isA<LockUnavailable<RootLock>>(),
      );
    }, skip: Platform.isWindows ? false : 'drive letters are Windows only');

    test(
      'a folder without a marker is not a data root; nothing is created',
      () async {
        final Directory other = Directory(p.join(temp.path, 'Someone else'))
          ..createSync();
        File(p.join(other.path, 'notes.txt')).writeAsStringSync('mine');
        expect(
          await acquireRootLock(lock, other.path),
          isA<LockNotADataRoot<RootLock>>(),
        );
        expect(listing(other.path), <String>['notes.txt']);
      },
    );

    test('a new root is locked before it has a marker', () async {
      final Directory created = Directory(p.join(temp.path, 'New'))
        ..createSync();
      expect(
        await acquireRootLock(lock, created.path, kind: RootKind.created),
        isA<LockAcquired<RootLock>>(),
      );
      expect(listing(created.path), <String>[DataRootFileNames.rootLock]);
    });

    test('a lock file that cannot be opened is inaccessible', () async {
      final File lockFile = File(p.join(rootA, DataRootFileNames.rootLock))
        ..writeAsStringSync('');
      Future<void> readOnly(bool on) => Platform.isWindows
          ? Process.run('attrib', <String>[on ? '+R' : '-R', lockFile.path])
          : Process.run('chmod', <String>[on ? '444' : '644', lockFile.path]);
      await readOnly(true);
      addTearDown(() => readOnly(false));
      expect(
        await acquireRootLock(lock, rootA),
        isA<LockInaccessible<RootLock>>(),
      );
      // The marker beside it is untouched.
      expect(
        File(p.join(rootA, DataRootFileNames.marker)).readAsStringSync(),
        '{}',
      );
    });

    test('a move to the same folder is refused before any lock', () async {
      expect(
        () => acquireMigrationLocks(lock, source: rootA, destination: rootA),
        throwsArgumentError,
      );
    });
  });

  group('with two real processes', () {
    test(
      'contention: a second instance is busy until the first releases',
      () async {
        final LockChild first = await LockChild.start(<Map<String, Object?>>[
          instanceStep(instanceLock),
          rootStep(rootA),
        ]);
        expect(first.outcomes, <String>['acquired', 'acquired']);

        final LockChild second = await LockChild.start(<Map<String, Object?>>[
          instanceStep(instanceLock),
        ]);
        expect(second.outcomes, <String>['busy']);
        await second.release();
        // This process is busy too, while the child holds the locks.
        expect(
          await acquireInstanceLock(instanceLock),
          isA<LockBusy<InstanceLock>>(),
        );

        await first.release();
        final LockChild third = await LockChild.start(<Map<String, Object?>>[
          instanceStep(instanceLock),
          rootStep(rootA),
        ]);
        expect(third.outcomes, <String>['acquired', 'acquired']);
        await third.release();
      },
    );

    test('another bootstrap still cannot use a root in use', () async {
      // Another Windows account: its own instance lock, the same root.
      final String otherInstance = p.join(
        temp.path,
        'Other',
        'Plumo',
        'i.lock',
      );
      Directory(p.join(temp.path, 'Other')).createSync();
      final LockChild first = await LockChild.start(<Map<String, Object?>>[
        instanceStep(instanceLock),
        rootStep(rootA),
      ]);
      final LockChild other = await LockChild.start(<Map<String, Object?>>[
        instanceStep(otherInstance),
        rootStep(rootA),
      ]);
      expect(other.outcomes, <String>['acquired', 'busy']);
      await other.release();
      await first.release();
    });

    test('termination releases every lock; the lock files stay', () async {
      final LockChild doomed = await LockChild.start(<Map<String, Object?>>[
        instanceStep(instanceLock),
        rootStep(rootA),
      ]);
      expect(doomed.outcomes, <String>['acquired', 'acquired']);
      await doomed.kill(
        released: <String>[
          instanceLock,
          p.join(rootA, DataRootFileNames.rootLock),
        ],
      );
      expect(File(instanceLock).existsSync(), isTrue);

      final LockChild next = await LockChild.start(<Map<String, Object?>>[
        instanceStep(instanceLock),
        rootStep(rootA),
      ]);
      expect(next.outcomes, <String>['acquired', 'acquired']);
      await next.release();
    });

    test('an exit without release frees the locks too', () async {
      final LockChild first = await LockChild.start(<Map<String, Object?>>[
        instanceStep(instanceLock),
        rootStep(rootA),
      ]);
      await first.exitWithoutRelease();
      final InstanceLock lock = await takeInstance();
      expect(await acquireRootLock(lock, rootA), isA<LockAcquired<RootLock>>());
      await lock.release();
    });

    test('concurrent startup: exactly one of several instances wins', () async {
      final List<LockChild> children = await Future.wait(<Future<LockChild>>[
        for (int i = 0; i < 4; i++)
          LockChild.start(<Map<String, Object?>>[
            instanceStep(instanceLock),
            rootStep(rootA),
          ]),
      ]);
      final List<List<String>> outcomes = <List<String>>[
        for (final LockChild c in children) c.outcomes,
      ];
      expect(
        outcomes.where((List<String> o) => o.first == 'acquired'),
        hasLength(1),
        reason: '$outcomes',
      );
      expect(
        outcomes.where((List<String> o) => o.first == 'acquired').single,
        <String>['acquired', 'acquired'],
      );
      expect(
        outcomes.where((List<String> o) => o.first == 'busy'),
        hasLength(3),
        reason: 'busy instances stop before any root lock',
      );
      for (final LockChild c in children) {
        await c.release();
      }
    });

    test('a move across a restart: one owner at every point', () async {
      final String otherInstance = p.join(
        temp.path,
        'Other',
        'Plumo',
        'i.lock',
      );
      Directory(p.join(temp.path, 'Other')).createSync();
      final String destination = p.join(temp.path, 'Destination');
      Directory(destination).createSync();

      // The moving instance holds both roots, source first.
      final LockChild mover = await LockChild.start(<Map<String, Object?>>[
        instanceStep(instanceLock),
        migrationStep(rootA, destination, kind: 'created'),
      ]);
      expect(mover.outcomes, <String>['acquired', 'acquired']);

      // Neither another instance nor another bootstrap gets in.
      final LockChild sameBootstrap = await LockChild.start(
        <Map<String, Object?>>[instanceStep(instanceLock)],
      );
      expect(sameBootstrap.outcomes, <String>['busy']);
      await sameBootstrap.release();
      for (final String root in <String>[rootA, destination]) {
        final LockChild outsider = await LockChild.start(<Map<String, Object?>>[
          instanceStep(otherInstance),
          rootStep(root, kind: 'created'),
        ]);
        expect(outsider.outcomes, <String>['acquired', 'busy'], reason: root);
        await outsider.release();
      }

      // The restart: the process ends and every lock goes with it. The
      // next instance takes them again, in the same order, and goes on.
      await mover.exitWithoutRelease();
      final LockChild resumed = await LockChild.start(<Map<String, Object?>>[
        instanceStep(instanceLock),
        migrationStep(rootA, destination, kind: 'created'),
      ]);
      expect(resumed.outcomes, <String>['acquired', 'acquired']);
      await resumed.release();
    });

    test('a busy destination leaves the source free again', () async {
      final String otherInstance = p.join(
        temp.path,
        'Other',
        'Plumo',
        'i.lock',
      );
      Directory(p.join(temp.path, 'Other')).createSync();
      final LockChild holder = await LockChild.start(<Map<String, Object?>>[
        instanceStep(otherInstance),
        rootStep(rootB),
      ]);
      final InstanceLock lock = await takeInstance();
      expect(
        await acquireMigrationLocks(lock, source: rootA, destination: rootB),
        isA<LockBusy<MigrationLocks>>(),
      );
      // The source was released when the destination failed.
      final LockChild prober = await LockChild.start(<Map<String, Object?>>[
        instanceStep(p.join(temp.path, 'Other', 'Plumo', 'j.lock')),
        rootStep(rootA),
      ]);
      expect(prober.outcomes, <String>['acquired', 'acquired']);
      await prober.release();
      await lock.release();
      await holder.release();
    });
  });
}
