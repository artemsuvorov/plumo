import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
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
}
