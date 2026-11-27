import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/data_root/application/data_root_manager.dart';
import 'package:plumo/features/data_root/application/root_copy.dart';
import 'package:plumo/features/data_root/data/data_root_files.dart';
import 'package:plumo/features/data_root/data/data_root_locks.dart';
import 'package:plumo/features/data_root/data/file_failures.dart';
import 'package:plumo/features/data_root/data/root_manifest_reader.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/data_root/domain/data_root_records.dart';
import 'package:plumo/features/data_root/domain/root_manifest.dart';

/// An area whose behavior a test sets.
final class _Area implements DataArea {
  _Area(this.name, this.group, this.paths);

  @override
  final String name;

  @override
  final AreaGroup group;

  @override
  final List<String> paths;

  Object? prepareError;
  AreaValidation result = const AreaValid();
  int prepared = 0;
  final List<String> validated = <String>[];

  @override
  Future<void> prepare() async {
    if (prepareError != null) {
      throw prepareError!;
    }
    prepared++;
  }

  @override
  Future<AreaValidation> validate(String root) async {
    validated.add(root);
    return result;
  }
}

/// The stand-in for a crash: an [Error], which the copy does not catch.
final class _Crash extends Error {
  _Crash(this.step);

  final String step;

  @override
  String toString() => 'crash at $step';
}

final RootId _sourceId = RootId('0123456789abcdef0123456789abcdef');
final RootId _destinationId = RootId('fedcba9876543210fedcba9876543210');

void main() {
  late Directory base;
  late String source;
  late String destination;
  late InstanceLock instance;
  late MigrationLocks locks;
  late RootMove move;
  late _Area registry;
  late _Area indexes;
  late RootManifest original;

  String at(String root, String relative) =>
      p.joinAll(<String>[root, ...relative.split('/')]);

  void write(String root, String relative, List<int> bytes) {
    File(at(root, relative))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
  }

  Future<void> lock() async {
    final LockAttempt<InstanceLock> taken = await acquireInstanceLock(
      p.join(base.path, 'local', 'Plumo', 'instance.lock'),
    );
    instance = (taken as LockAcquired<InstanceLock>).lock;
    final LockAttempt<MigrationLocks> both = await acquireMigrationLocks(
      instance,
      source: source,
      destination: destination,
      destinationKind: RootKind.created,
    );
    locks = (both as LockAcquired<MigrationLocks>).lock;
  }

  setUp(() async {
    base = Directory.systemTemp.createTempSync('plumo_root_copy_');
    Directory(p.join(base.path, 'local')).createSync();
    source = p.join(base.path, 'source');
    destination = p.join(base.path, 'destination');
    Directory(source).createSync();
    Directory(destination).createSync();
    await writeRecord(
      File(p.join(source, DataRootFileNames.marker)),
      DataRootMarker(rootId: _sourceId, createdAt: DateTime.utc(2026)).toJson(),
    );
    write(source, 'vaults/registry.json', utf8.encode('{"version":1}'));
    write(source, 'settings/settings.json', <int>[
      0xEF,
      0xBB,
      0xBF,
      0x7B,
      0x7D,
    ]);
    write(
      source,
      'indexes/0123/index.sqlite',
      List<int>.generate((1 << 20) * 2 + 5, (int i) => i & 255),
    );
    write(source, 'workspace/ж.json', utf8.encode('{}\r\n'));
    Directory(at(source, 'links/journals')).createSync(recursive: true);
    original = await readRootManifest(source);
    move = RootMove(
      id: MoveId('00112233445566778899aabbccddeeff'),
      state: MoveState.copying,
      source: RootLocation(path: source, rootId: _sourceId),
      destination: RootLocation(path: destination, rootId: _destinationId),
      startedAt: DateTime.utc(2026, 11, 28),
    );
    registry = _Area('vaults', AreaGroup.durable, <String>['vaults']);
    indexes = _Area('indexes', AreaGroup.rebuildable, <String>['indexes']);
    await lock();
  });

  tearDown(() async {
    await instance.release();
    base.deleteSync(recursive: true);
  });

  RootCopy copier({StepHook? hook}) => RootCopy(
    manager: DataRootManager(<DataArea>[indexes, registry]),
    hook: hook,
    now: () => DateTime.utc(2026, 11, 28, 12),
  );

  Future<RecordRead<MigrationLease>> lease(String root) => readRecord(
    File(p.join(root, DataRootFileNames.lease)),
    MigrationLease.fromJson,
  );

  /// The source holds what it held, byte for byte, and its marker.
  Future<void> expectSourceUntouched() async {
    expect(original.differencesFrom(await readRootManifest(source)), isEmpty);
    final RecordRead<DataRootMarker> marker = await readRecord(
      File(p.join(source, DataRootFileNames.marker)),
      DataRootMarker.fromJson,
    );
    expect((marker as RecordFound<DataRootMarker>).record.rootId, _sourceId);
  }

  /// The destination holds its lock file only, and no lease is left.
  Future<void> expectCleanedUp() async {
    expect(
      Directory(destination).listSync().map((e) => p.basename(e.path)),
      <String>[DataRootFileNames.rootLock],
    );
    expect(await lease(source), isA<RecordMissing<MigrationLease>>());
  }

  test('copies, verifies, marks, and validates the destination', () async {
    final CopyOutcome outcome = await copier().copy(move, locks);
    expect(outcome, isA<CopyVerified>());
    expect(registry.prepared, 1);
    expect(indexes.prepared, 1);
    expect(registry.validated, <String>[destination]);
    expect(
      original.differencesFrom(await readRootManifest(destination)),
      isEmpty,
    );
    final RecordRead<DataRootMarker> marker = await readRecord(
      File(p.join(destination, DataRootFileNames.marker)),
      DataRootMarker.fromJson,
    );
    expect(
      (marker as RecordFound<DataRootMarker>).record,
      DataRootMarker(
        rootId: _destinationId,
        createdAt: DateTime.utc(2026, 11, 28, 12),
      ),
    );
    final MigrationLease sourceLease =
        (await lease(source) as RecordFound<MigrationLease>).record;
    expect(sourceLease.role, LeaseRole.source);
    expect(sourceLease.otherRootId, _destinationId);
    final MigrationLease destinationLease =
        (await lease(destination) as RecordFound<MigrationLease>).record;
    expect(destinationLease.role, LeaseRole.destination);
    expect(destinationLease.moveId, move.id);
    await expectSourceUntouched();
  });

  test(
    'a rebuildable area that fails is dropped in the destination only',
    () async {
      indexes.result = const AreaRebuildable('damaged');
      final CopyOutcome outcome = await copier().copy(move, locks);
      expect((outcome as CopyVerified).discarded, <String>['indexes']);
      expect(Directory(at(destination, 'indexes')).existsSync(), isFalse);
      await expectSourceUntouched();
    },
  );

  test('a legacy layout is copied onto the data-root layout and validated '
      'there', () async {
    // The Roaming folder's layout before ADR-016.
    for (final String path in <String>[
      'vaults',
      'settings',
      'workspace',
      'indexes',
      'links',
    ]) {
      Directory(at(source, path)).deleteSync(recursive: true);
    }
    write(source, 'vault_registry.json', utf8.encode('{"version":1}'));
    write(source, 'settings.json', utf8.encode('{}'));
    write(source, 'workspace/v.json', utf8.encode('{}'));
    write(source, 'indexes/v/index.sqlite', <int>[1, 2, 3]);
    write(source, 'link_updates/v/j.json', utf8.encode('{}'));
    write(source, 'link_offers/v.json', utf8.encode('[]'));
    write(source, 'unknown.bin', <int>[9]);
    original = await readRootManifest(source);
    final _Area target = _Area('vaults', AreaGroup.durable, <String>[
      'vaults/registry.json',
    ]);
    final CopyOutcome outcome = await RootCopy(
      manager: DataRootManager(<DataArea>[indexes, registry]),
      destinationAreas: DataRootManager(<DataArea>[target]),
      map: legacyToDataRoot,
    ).copy(move, locks);
    expect(outcome, isA<CopyVerified>());
    expect(target.validated, <String>[destination]);
    expect(registry.validated, isEmpty, reason: 'its layout is the source');
    expect((await readRootManifest(destination)).files.keys.toSet(), <String>{
      'vaults/registry.json',
      'settings/settings.json',
      'workspace/v.json',
      'indexes/v/index.sqlite',
      'links/journals/v/j.json',
      'links/offers/v.json',
      'unknown.bin',
    });
    await expectSourceUntouched();
  });

  group('stops before writing anything', () {
    Future<void> expectNothingWritten(
      CopyOutcome outcome,
      CopyProblem problem,
    ) async {
      expect(
        outcome,
        isA<CopyNotDone>()
            .having((n) => n.problem, 'problem', problem)
            .having((n) => n.cleanedUp, 'cleanedUp', isTrue),
      );
      await expectSourceUntouched();
      await expectCleanedUp();
    }

    test('when the move is not copying', () async {
      await expectNothingWritten(
        await copier().copy(move.withState(MoveState.switched), locks),
        CopyProblem.notReady,
      );
    });

    test('when a lock was released', () async {
      await locks.destination.release();
      await expectNothingWritten(
        await copier().copy(move, locks),
        CopyProblem.notReady,
      );
    });

    test('when the source is not the move\'s source', () async {
      await writeRecord(
        File(p.join(source, DataRootFileNames.marker)),
        DataRootMarker(
          rootId: _destinationId,
          createdAt: DateTime.utc(2026),
        ).toJson(),
      );
      original = await readRootManifest(source);
      expect(
        (await copier().copy(move, locks) as CopyNotDone).problem,
        CopyProblem.notReady,
      );
      await expectCleanedUp();
    });

    test('when the destination is not empty', () async {
      write(destination, 'theirs.txt', utf8.encode('keep'));
      final CopyOutcome outcome = await copier().copy(move, locks);
      expect((outcome as CopyNotDone).problem, CopyProblem.notReady);
      expect(File(at(destination, 'theirs.txt')).readAsStringSync(), 'keep');
      expect(await lease(destination), isA<RecordMissing<MigrationLease>>());
      await expectSourceUntouched();
    });

    test('when an area cannot be prepared', () async {
      registry.prepareError = StateError('busy');
      await expectNothingWritten(
        await copier().copy(move, locks),
        CopyProblem.prepareFailed,
      );
    });
  });

  group('stops and cleans up', () {
    Future<void> expectStopped(
      CopyOutcome outcome,
      CopyProblem problem, {
      FileFailureKind? kind,
    }) async {
      expect(
        outcome,
        isA<CopyNotDone>()
            .having((n) => n.problem, 'problem', problem)
            .having((n) => n.kind, 'kind', kind)
            .having((n) => n.cleanedUp, 'cleanedUp', isTrue),
      );
      await expectCleanedUp();
    }

    test('when the source changes during the copy', () async {
      final CopyOutcome outcome = await copier(
        hook: (String step) async {
          if (step == 'copied') {
            write(source, 'settings/settings.json', utf8.encode('{"x":1}'));
          }
        },
      ).copy(move, locks);
      await expectStopped(outcome, CopyProblem.sourceChanged);
      expect(
        File(at(source, 'settings/settings.json')).readAsStringSync(),
        '{"x":1}',
        reason: "the source's own change is kept",
      );
    });

    test('when a file is added to the source during the copy', () async {
      final CopyOutcome outcome = await copier(
        hook: (String step) async {
          if (step == 'copied') {
            write(source, 'workspace/new.json', utf8.encode('{}'));
          }
        },
      ).copy(move, locks);
      await expectStopped(outcome, CopyProblem.sourceChanged);
    });

    test('when the copy is incomplete', () async {
      final CopyOutcome outcome = await copier(
        hook: (String step) async {
          if (step == 'sourceRechecked') {
            // Truncated, as by a write the drive lost.
            final RandomAccessFile f = File(
              at(destination, 'indexes/0123/index.sqlite'),
            ).openSync(mode: FileMode.append);
            f.truncateSync(10);
            f.closeSync();
          }
        },
      ).copy(move, locks);
      await expectStopped(outcome, CopyProblem.copyMismatch);
      await expectSourceUntouched();
    });

    test('when a copied file goes missing', () async {
      final CopyOutcome outcome = await copier(
        hook: (String step) async {
          if (step == 'sourceRechecked') {
            File(at(destination, 'vaults/registry.json')).deleteSync();
          }
        },
      ).copy(move, locks);
      await expectStopped(outcome, CopyProblem.copyMismatch);
    });

    test('when the drive is full', () async {
      final CopyOutcome outcome = await copier(
        hook: (String step) async {
          if (step == 'chunk:indexes/0123/index.sqlite') {
            throw const FileSystemException(
              'write failed',
              'index.sqlite',
              OSError('There is not enough space on the disk.', 112),
            );
          }
        },
      ).copy(move, locks);
      await expectStopped(
        outcome,
        CopyProblem.copyFailed,
        kind: FileFailureKind.diskFull,
      );
      await expectSourceUntouched();
    }, skip: Platform.isWindows ? false : 'Windows error code');

    test('when writing is denied', () async {
      final CopyOutcome outcome = await copier(
        hook: (String step) async {
          if (step == 'folder:settings') {
            throw const FileSystemException(
              'create failed',
              'settings',
              OSError('Access is denied.', 5),
            );
          }
        },
      ).copy(move, locks);
      await expectStopped(
        outcome,
        CopyProblem.copyFailed,
        kind: FileFailureKind.permissionDenied,
      );
    }, skip: Platform.isWindows ? false : 'Windows error code');

    test('when a path is too long', () async {
      final CopyOutcome outcome = await copier(
        hook: (String step) async {
          if (step == 'file:workspace/ж.json') {
            throw const FileSystemException(
              'open failed',
              'x',
              OSError('The filename or extension is too long.', 206),
            );
          }
        },
      ).copy(move, locks);
      await expectStopped(
        outcome,
        CopyProblem.copyFailed,
        kind: FileFailureKind.pathTooLong,
      );
    }, skip: Platform.isWindows ? false : 'Windows error code');

    test('when a source file is locked by another program', () async {
      final RandomAccessFile holder = File(at(source, 'settings/settings.json'))
          .openSync(mode: FileMode.append);
      holder.lockSync(FileLock.exclusive);
      try {
        await expectStopped(
          await copier().copy(move, locks),
          CopyProblem.sourceUnreadable,
          kind: FileFailureKind.locked,
        );
      } finally {
        holder.closeSync();
      }
      await expectSourceUntouched();
    }, skip: Platform.isWindows ? false : 'POSIX locks are advisory');

    test('when the source holds a junction, which is not followed', () async {
      final Directory outside = Directory(p.join(base.path, 'outside'))
        ..createSync();
      File(p.join(outside.path, 'private.txt')).writeAsStringSync('outside');
      Link(at(source, 'workspace/away')).createSync(outside.path);
      await expectStopped(
        await copier().copy(move, locks),
        CopyProblem.sourceHasLink,
      );
      expect(
        File(p.join(outside.path, 'private.txt')).readAsStringSync(),
        'outside',
      );
      Link(at(source, 'workspace/away')).deleteSync();
    });

    test('when a durable area finds the copy invalid', () async {
      registry.result = const AreaInvalid('damaged');
      await expectStopped(
        await copier().copy(move, locks),
        CopyProblem.destinationInvalid,
      );
      await expectSourceUntouched();
    });

    test(
      'keeping the leases while something cannot be removed',
      () async {
        RandomAccessFile? holder;
        final CopyOutcome outcome = await copier(
          hook: (String step) async {
            if (step == 'sourceRechecked') {
              // Another program holds a copied file open, as an antivirus
              // scanner might, then the copy fails.
              holder = File(at(destination, 'vaults/registry.json'))
                  .openSync(mode: FileMode.append);
              File(at(destination, 'settings/settings.json'))
                  .writeAsStringSync('x');
            }
          },
        ).copy(move, locks);
        holder?.closeSync();
        expect(
          outcome,
          isA<CopyNotDone>()
              .having((n) => n.problem, 'problem', CopyProblem.copyMismatch)
              .having((n) => n.cleanedUp, 'cleanedUp', isFalse)
              .having(
                (n) => n.leftovers,
                'leftovers',
                contains('vaults/registry.json'),
              ),
        );
        expect(await lease(destination), isA<RecordFound<MigrationLease>>());
        expect(await lease(source), isA<RecordFound<MigrationLease>>());
        // Later, with nothing holding it, the copy is discarded.
        expect(await copier().discard(move, locks), isA<Discarded>());
        await expectCleanedUp();
        await expectSourceUntouched();
      },
      skip: Platform.isWindows ? false : 'an open file can be deleted on POSIX',
    );
  });

  group('interrupted', () {
    const List<String> steps = <String>[
      'prepared',
      'destinationLease',
      'sourceLease',
      'manifest',
      'folder:indexes',
      'folder:links/journals',
      'file:settings/settings.json',
      'chunk:indexes/0123/index.sqlite',
      'copied',
      'sourceRechecked',
      'destinationChecked',
      'marker',
      'validated',
    ];

    for (final String crashAt in steps) {
      test('at $crashAt: the source is untouched, the copy is discarded, '
          'and a new copy succeeds', () async {
        await expectLater(
          copier(
            hook: (String step) async {
              if (step == crashAt) {
                throw _Crash(step);
              }
            },
          ).copy(move, locks),
          throwsA(isA<_Crash>()),
        );
        await expectSourceUntouched();

        // The process ends: its locks go. The next one takes them again.
        await instance.release();
        await lock();
        expect(await copier().discard(move, locks), isA<Discarded>());
        await expectCleanedUp();
        await expectSourceUntouched();

        expect(await copier().copy(move, locks), isA<CopyVerified>());
        expect(
          original.differencesFrom(await readRootManifest(destination)),
          isEmpty,
        );
      });
    }
  });

  group('discarding', () {
    test('is refused when the destination lease names another move', () async {
      await writeRecord(
        File(p.join(destination, DataRootFileNames.lease)),
        MigrationLease(
          moveId: MoveId('ffffffffffffffffffffffffffffffff'),
          role: LeaseRole.destination,
          otherRootId: _sourceId,
          startedAt: DateTime.utc(2026),
        ).toJson(),
      );
      write(destination, 'vaults/registry.json', utf8.encode('theirs'));
      expect(await copier().discard(move, locks), isA<DiscardRefused>());
      expect(
        File(at(destination, 'vaults/registry.json')).existsSync(),
        isTrue,
      );
    });

    test('is refused without a lease when anything is there', () async {
      write(destination, 'notes.txt', utf8.encode('mine'));
      expect(await copier().discard(move, locks), isA<DiscardRefused>());
      expect(File(at(destination, 'notes.txt')).readAsStringSync(), 'mine');
    });

    test('is refused when the destination lease is unreadable', () async {
      File(p.join(destination, DataRootFileNames.lease))
          .writeAsStringSync('{"vers');
      write(destination, 'vaults/registry.json', utf8.encode('x'));
      expect(await copier().discard(move, locks), isA<DiscardRefused>());
      expect(
        File(at(destination, 'vaults/registry.json')).existsSync(),
        isTrue,
      );
    });

    test('removes a link in the copy as a link, never its target', () async {
      expect(await copier().copy(move, locks), isA<CopyVerified>());
      final Directory outside = Directory(p.join(base.path, 'outside'))
        ..createSync();
      File(p.join(outside.path, 'private.txt')).writeAsStringSync('outside');
      Link(at(destination, 'workspace/away')).createSync(outside.path);
      expect(await copier().discard(move, locks), isA<Discarded>());
      expect(
        File(p.join(outside.path, 'private.txt')).readAsStringSync(),
        'outside',
      );
      await expectCleanedUp();
    });

    test("leaves another move's source lease alone", () async {
      final MigrationLease other = MigrationLease(
        moveId: MoveId('ffffffffffffffffffffffffffffffff'),
        role: LeaseRole.source,
        otherRootId: _destinationId,
        startedAt: DateTime.utc(2026),
      );
      await writeRecord(
        File(p.join(source, DataRootFileNames.lease)),
        other.toJson(),
      );
      expect(await copier().discard(move, locks), isA<Discarded>());
      expect(
        (await lease(source) as RecordFound<MigrationLease>).record,
        other,
      );
    });

    test('needs the locks of the move\'s roots', () async {
      await locks.source.release();
      expect(await copier().discard(move, locks), isA<DiscardRefused>());
    });
  });
}
