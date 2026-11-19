import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_change.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

/// Records when each write starts and ends; each write waits for its gate.
class _GatedStorage implements VaultStorage {
  final List<String> events = <String>[];
  final Map<String, Completer<void>> gates = <String, Completer<void>>{};

  Completer<void> gate(String name) =>
      gates.putIfAbsent(name, Completer<void>.new);

  @override
  Future<void> writeText(
    VaultPath file,
    String text, {
    bool overwrite = true,
  }) async {
    events.add('start $text');
    await gate(text).future;
    events.add('end $text');
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

VaultPath _p(String path) => VaultPath.parse(path);

void main() {
  test('writes run one at a time in call order', () async {
    final _GatedStorage inner = _GatedStorage();
    final SerializedVaultStorage storage = SerializedVaultStorage(inner);

    final Future<void> first = storage.writeText(_p('a.md'), 'one');
    final Future<void> second = storage.writeText(_p('a.md'), 'two');
    await pumpEventQueue();
    expect(inner.events, <String>['start one']);

    inner.gate('two').complete();
    await pumpEventQueue();
    expect(inner.events, <String>['start one'], reason: 'two must wait');

    inner.gate('one').complete();
    await Future.wait(<Future<void>>[first, second]);
    expect(inner.events, <String>[
      'start one',
      'end one',
      'start two',
      'end two',
    ]);
  });

  test(
    'a barrier waits for earlier writes and holds back later ones',
    () async {
      final _GatedStorage inner = _GatedStorage();
      final SerializedVaultStorage storage = SerializedVaultStorage(inner);
      final Completer<void> releaseBarrier = Completer<void>();

      final Future<void> before = storage.writeText(_p('a.md'), 'before');
      final Future<void> barrier = storage.barrier((VaultStorage _) async {
        inner.events.add('barrier');
        await releaseBarrier.future;
      });
      final Future<void> after = storage.writeText(_p('a.md'), 'after');
      inner.gate('after').complete();

      await pumpEventQueue();
      expect(inner.events, <String>['start before']);

      inner.gate('before').complete();
      await pumpEventQueue();
      expect(inner.events, <String>['start before', 'end before', 'barrier']);

      releaseBarrier.complete();
      await Future.wait(<Future<void>>[before, barrier, after]);
      expect(inner.events.last, 'end after');
    },
  );

  test('a barrier is exclusive: check-then-create runs as one step', () async {
    final Directory temp = await Directory.systemTemp.createTemp('plumo_q_');
    addTearDown(() => temp.delete(recursive: true));
    final SerializedVaultStorage storage = SerializedVaultStorage(
      LocalVaultStorage(temp.path),
    );

    // Each task yields between its check and its write. Without exclusion
    // every task would see "absent" before any of them wrote.
    Future<bool> createIfAbsent(int i) {
      return storage.barrier((VaultStorage inner) async {
        if (await inner.stat(_p('n.md')) != null) {
          return false;
        }
        await Future<void>.delayed(const Duration(milliseconds: 2));
        await inner.writeText(_p('n.md'), 'task $i', overwrite: false);
        return true;
      });
    }

    final List<bool> created = await Future.wait(<Future<bool>>[
      for (int i = 0; i < 10; i++) createIfAbsent(i),
    ]);

    expect(created.where((bool c) => c), hasLength(1));
    expect(await storage.readText(_p('n.md')), 'task 0');
  });

  test('a write queued during a barrier waits for all of its steps', () async {
    final _GatedStorage inner = _GatedStorage();
    final SerializedVaultStorage storage = SerializedVaultStorage(inner);
    final Completer<void> checked = Completer<void>();

    final Future<void> barrier = storage.barrier((VaultStorage raw) async {
      inner.events.add('check');
      await checked.future;
      await raw.writeText(_p('a.md'), 'mutate');
    });
    final Future<void> other = storage.writeText(_p('a.md'), 'other');
    inner.gate('other').complete();
    inner.gate('mutate').complete();

    await pumpEventQueue();
    expect(inner.events, <String>['check'], reason: 'other must wait');

    checked.complete();
    await Future.wait(<Future<void>>[barrier, other]);
    expect(inner.events, <String>[
      'check',
      'start mutate',
      'end mutate',
      'start other',
      'end other',
    ]);
  });

  test('concurrent writes to a real file end with the last one', () async {
    final Directory temp = await Directory.systemTemp.createTemp('plumo_q_');
    addTearDown(() => temp.delete(recursive: true));
    final SerializedVaultStorage storage = SerializedVaultStorage(
      LocalVaultStorage(temp.path),
    );

    await Future.wait(<Future<void>>[
      for (int i = 0; i < 20; i++) storage.writeText(_p('n.md'), 'version $i'),
    ]);

    expect(await storage.readText(_p('n.md')), 'version 19');
    expect(await storage.list(VaultPath.root), hasLength(1));
  });

  test('a failed write does not stop later writes', () async {
    final Directory temp = await Directory.systemTemp.createTemp('plumo_q_');
    addTearDown(() => temp.delete(recursive: true));
    final SerializedVaultStorage storage = SerializedVaultStorage(
      LocalVaultStorage(temp.path),
    );

    final Future<void> failing = storage.writeText(_p('missing/n.md'), 'x');
    final Future<void> ok = storage.writeText(_p('n.md'), 'ok');

    await expectLater(failing, throwsA(isA<EntryNotFound>()));
    await ok;
    expect(await storage.readText(_p('n.md')), 'ok');
  });

  group('changes', () {
    late Directory temp;
    late SerializedVaultStorage storage;
    late List<String> reported;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('plumo_changes_');
      storage = SerializedVaultStorage(LocalVaultStorage(temp.path));
      reported = <String>[];
      storage.changes.listen((VaultChange c) => reported.add('$c'));
    });

    tearDown(() => temp.delete(recursive: true));

    test('every mutation that succeeded is reported, in order', () async {
      await storage.createDirectory(_p('a'));
      await storage.writeText(_p('a/n.md'), 'x');
      await storage.writeBytes(_p('a/m.md'), <int>[1]);
      await storage.move(_p('a'), _p('b'));
      await storage.delete(_p('b/m.md'));
      await pumpEventQueue();

      expect(reported, <String>[
        'folder a',
        'written a/n.md',
        'written a/m.md',
        'moved a -> b',
        'deleted b/m.md',
      ]);
    });

    test('mutations inside a barrier are reported too', () async {
      await storage.barrier((VaultStorage inner) async {
        await inner.writeText(_p('n.md'), 'x');
        await inner.move(_p('n.md'), _p('m.md'));
      });
      await pumpEventQueue();

      expect(reported, <String>['written n.md', 'moved n.md -> m.md']);
    });

    test('a failed mutation reports nothing', () async {
      await expectLater(
        storage.writeText(_p('missing/n.md'), 'x'),
        throwsA(isA<EntryNotFound>()),
      );
      await expectLater(
        storage.delete(_p('nothing.md')),
        throwsA(isA<EntryNotFound>()),
      );
      await pumpEventQueue();

      expect(reported, isEmpty);
    });

    test('a listener that never finishes does not hold up writes', () async {
      final Completer<void> never = Completer<void>();
      storage.changes.asyncMap((_) => never.future).listen((_) {});

      await storage.writeText(_p('a.md'), '1');
      await storage.writeText(_p('b.md'), '2');

      expect(await storage.readText(_p('b.md')), '2');
    });
  });
}
