import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/core/write_gate.dart';
import 'package:plumo/features/data_root/application/data_root_manager.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';

/// An area that records what was asked of it and answers as told.
final class _FakeArea implements DataArea {
  _FakeArea(
    this.name, {
    this.group = AreaGroup.durable,
    List<String>? paths,
    this.failPrepare = 0,
    this.answer = const AreaValid(),
    this.throwOnValidate = false,
  }) : paths = paths ?? <String>[name];

  @override
  final String name;
  @override
  final AreaGroup group;
  @override
  final List<String> paths;

  /// How many prepare calls fail before one succeeds.
  int failPrepare;
  AreaValidation answer;
  bool throwOnValidate;

  int prepared = 0;
  final List<String> validated = <String>[];

  @override
  Future<void> prepare() async {
    _log.add('prepare $name');
    if (failPrepare > 0) {
      failPrepare--;
      throw StateError('$name cannot stop');
    }
    prepared++;
  }

  @override
  Future<AreaValidation> validate(String root) async {
    _log.add('validate $name');
    validated.add(root);
    if (throwOnValidate) {
      throw const FileSystemException('unreadable');
    }
    return answer;
  }
}

final List<String> _log = <String>[];

void main() {
  setUp(_log.clear);

  _FakeArea area(
    String name, {
    AreaGroup group = AreaGroup.durable,
    List<String>? paths,
    int failPrepare = 0,
    AreaValidation answer = const AreaValid(),
    bool throwOnValidate = false,
  }) => _FakeArea(
    name,
    group: group,
    paths: paths,
    failPrepare: failPrepare,
    answer: answer,
    throwOnValidate: throwOnValidate,
  );

  group('registration', () {
    test('needs unique names and paths that do not overlap', () {
      expect(
        () => DataRootManager(<DataArea>[
          area('a'),
          area('a', paths: ['b']),
        ]),
        throwsArgumentError,
      );
      expect(
        () => DataRootManager(<DataArea>[
          area('links', paths: <String>['links']),
          area('offers', paths: <String>['links/offers']),
        ]),
        throwsArgumentError,
      );
      expect(
        () => DataRootManager(<DataArea>[
          area('a', paths: <String>['x/y']),
          area('b', paths: <String>['x/y']),
        ]),
        throwsArgumentError,
      );
      // Siblings under one folder are fine: links/journals, links/offers.
      expect(
        DataRootManager(<DataArea>[
          area('journals', paths: <String>['links/journals']),
          area('offers', paths: <String>['links/offers']),
        ]).areas,
        hasLength(2),
      );
    });

    test('paths are relative, with forward slashes', () {
      for (final String bad in <String>['', '/abs', r'a\b']) {
        expect(
          () => DataRootManager(<DataArea>[
            area('a', paths: <String>[bad]),
          ]),
          throwsArgumentError,
          reason: bad,
        );
      }
    });
  });

  group('prepare', () {
    test('runs in registration order, each area once', () async {
      final List<_FakeArea> areas = <_FakeArea>[
        area('a'),
        area('b'),
        area('c'),
      ];
      final DataRootManager manager = DataRootManager(areas);
      expect(await manager.prepare(), isA<PrepareDone>());
      expect(manager.prepared, isTrue);
      expect(_log, <String>['prepare a', 'prepare b', 'prepare c']);
      // Repeated: nothing is prepared again.
      expect(await manager.prepare(), isA<PrepareDone>());
      expect(_log, hasLength(3));
      expect(areas.map((_FakeArea a) => a.prepared), <int>[1, 1, 1]);
    });

    test('stops at the first failure, which blocks the move', () async {
      final _FakeArea c = area('c');
      final DataRootManager manager = DataRootManager(<DataArea>[
        area('a'),
        area('b', failPrepare: 1),
        c,
      ]);
      final PrepareResult result = await manager.prepare();
      expect(
        result,
        isA<PrepareFailed>()
            .having((PrepareFailed f) => f.area, 'area', 'b')
            .having((PrepareFailed f) => f.error, 'error', isA<StateError>()),
      );
      expect(manager.prepared, isFalse);
      expect(c.prepared, 0, reason: 'areas after the failure are untouched');
      expect(_log, <String>['prepare a', 'prepare b']);
    });

    test('a retry goes on from the area that failed', () async {
      final DataRootManager manager = DataRootManager(<DataArea>[
        area('a'),
        area('b', failPrepare: 1),
        area('c'),
      ]);
      await manager.prepare();
      _log.clear();
      expect(await manager.prepare(), isA<PrepareDone>());
      expect(_log, <String>['prepare b', 'prepare c']);
      expect(manager.prepared, isTrue);
    });
  });

  group('validate', () {
    test(
      'asks every area about the root, in order, and reports each',
      () async {
        final DataRootManager manager = DataRootManager(<DataArea>[
          area('registry'),
          area(
            'indexes',
            group: AreaGroup.rebuildable,
            answer: const AreaRebuildable('stale'),
          ),
          area('journals'),
        ]);
        final RootValidation result = await manager.validate('R');
        expect(_log, <String>[
          'validate registry',
          'validate indexes',
          'validate journals',
        ]);
        expect(result.results.keys, <String>[
          'registry',
          'indexes',
          'journals',
        ]);
        expect(result.allowsSwitch, isTrue);
        expect(result.toRebuild, <String>['indexes']);
        expect(result.blocking, isEmpty);
      },
    );

    test('one invalid durable area stops the move', () async {
      final DataRootManager manager = DataRootManager(<DataArea>[
        area('registry'),
        area('journals', answer: const AreaInvalid('damaged record')),
        area('offers'),
      ]);
      final RootValidation result = await manager.validate('R');
      expect(result.allowsSwitch, isFalse);
      expect(result.blocking, <String>['journals']);
      // Every area is still checked, for a complete report.
      expect(result.results, hasLength(3));
    });

    test('a check that throws is invalid for durable data only', () async {
      final DataRootManager manager = DataRootManager(<DataArea>[
        area('settings', throwOnValidate: true),
        area('indexes', group: AreaGroup.rebuildable, throwOnValidate: true),
        area(
          'logs',
          group: AreaGroup.logs,
          answer: const AreaInvalid('too old'),
        ),
      ]);
      final RootValidation result = await manager.validate('R');
      expect(result.results['settings'], isA<AreaInvalid>());
      expect(result.results['indexes'], isA<AreaRebuildable>());
      expect(result.results['logs'], isA<AreaRebuildable>());
      expect(result.blocking, <String>['settings']);
      expect(result.toRebuild, <String>['indexes', 'logs']);
    });

    test('is the same however often it is asked', () async {
      final DataRootManager manager = DataRootManager(<DataArea>[
        area('registry'),
        area(
          'indexes',
          group: AreaGroup.rebuildable,
          answer: const AreaRebuildable('stale'),
        ),
      ]);
      final RootValidation first = await manager.validate('R');
      final RootValidation second = await manager.validate('R');
      expect(second.blocking, first.blocking);
      expect(second.toRebuild, first.toRebuild);
    });
  });

  group('discarding rebuildable areas', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('plumo_manager_');
      Directory(p.join(root.path, 'indexes', 'v1')).createSync(recursive: true);
      File(p.join(root.path, 'indexes', 'v1', 'index.sqlite'))
          .writeAsStringSync('x');
      Directory(p.join(root.path, 'vaults')).createSync();
      File(p.join(root.path, 'vaults', 'registry.json'))
          .writeAsStringSync('{}');
      File(p.join(root.path, 'cache.bin')).writeAsStringSync('c');
    });

    tearDown(() => root.deleteSync(recursive: true));

    test('deletes only what was marked, and never durable data', () async {
      final DataRootManager manager = DataRootManager(<DataArea>[
        area('registry', paths: <String>['vaults/registry.json']),
        area(
          'indexes',
          group: AreaGroup.rebuildable,
          paths: <String>['indexes'],
        ),
        area(
          'cache',
          group: AreaGroup.rebuildable,
          paths: <String>['cache.bin'],
        ),
      ]);
      // Even a validation that marks the durable area is not obeyed.
      final RootValidation validation = RootValidation(<String, AreaValidation>{
        'registry': const AreaRebuildable('claimed'),
        'indexes': const AreaRebuildable('stale'),
        'cache': const AreaValid(),
      });
      expect(await manager.discardRebuildable(root.path, validation), <String>[
        'indexes',
      ]);
      expect(Directory(p.join(root.path, 'indexes')).existsSync(), isFalse);
      expect(File(p.join(root.path, 'cache.bin')).existsSync(), isTrue);
      expect(
        File(p.join(root.path, 'vaults', 'registry.json')).readAsStringSync(),
        '{}',
      );
    });

    test('a missing rebuildable area is fine, and a second call too', () async {
      final DataRootManager manager = DataRootManager(<DataArea>[
        area(
          'indexes',
          group: AreaGroup.rebuildable,
          paths: <String>['indexes'],
        ),
      ]);
      final RootValidation validation = RootValidation(<String, AreaValidation>{
        'indexes': const AreaRebuildable('stale'),
      });
      await manager.discardRebuildable(root.path, validation);
      expect(await manager.discardRebuildable(root.path, validation), <String>[
        'indexes',
      ]);
    });
  });

  group('the write gate', () {
    test('waits for writes in flight, then refuses new ones', () async {
      final WriteGate gate = WriteGate();
      final Completer<void> writing = Completer<void>();
      bool finished = false;
      final Future<void> write = gate.run(() async {
        await writing.future;
        finished = true;
      });
      bool closed = false;
      final Future<void> closing = gate.close().then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, isFalse, reason: 'a write is still in flight');
      expect(() => gate.run(() async {}), throwsA(isA<StoreClosedForMove>()));
      writing.complete();
      await write;
      await closing;
      expect(finished, isTrue);
      expect(closed, isTrue);
      await gate.close(); // repeated
      int swept = 0;
      gate.runSyncIfOpen(() => swept++);
      expect(swept, 0);
    });
  });
}
