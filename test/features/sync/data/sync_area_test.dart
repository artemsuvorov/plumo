import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/core/write_gate.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/sync/data/git/git_vault_repository.dart';
import 'package:plumo/features/sync/data/json_sync_bindings.dart';
import 'package:plumo/features/sync/data/sync_area.dart';
import 'package:plumo/features/sync/domain/commit_messages.dart';
import 'package:plumo/features/sync/domain/history.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../support/git_fixtures.dart';

const String bindingId = '6f1d2c3b-4a59-4e8d-9c7b-1a2b3c4d5e6f';
const SyncBinding binding = SyncBinding(
  bindingId: bindingId,
  vault: VaultId('0123456789abcdef0123456789abcdef'),
  vaultId: StableVaultId('0f8e2c1a-6b9d-4e3f-a1c2-7d5e9b3a4c10'),
);

void main() {
  late String root;
  late JsonSyncBindings bindings;
  late SyncArea area;

  setUp(() {
    root = tempFolder('area').path;
    bindings = JsonSyncBindings(Directory(resolveAreaPath(root, 'sync')));
    area = SyncArea(bindings, path: 'sync');
  });

  /// A Git directory for [binding] with one revision, and its binding.
  Future<Revision> bound() async {
    final Directory vault = Directory(
      p.join(root, '..', 'v-${p.basename(root)}'),
    )..createSync();
    addTearDown(() => vault.deleteSync(recursive: true));
    writeText(vault.path, 'a.md', 'a\n');
    final GitVaultRepository repo = GitVaultRepository.create(
      gitDir: bindings.gitDirOf(bindingId),
      vaultRoot: vault.path,
      target: binding.target,
    );
    try {
      repo.stage(<String>['a.md']);
      final Revision first = repo.commitIndex(
        parents: <Revision>[],
        anchor: 't',
        message: CommitMessages.enableSync,
      );
      repo.advance(binding.target, expected: null, next: first);
      repo.deleteRef(GitRefs.anchor('t'));
      await bindings.save(binding.copyWith(firstRevision: first.id));
      return first;
    } finally {
      repo.close();
    }
  }

  Map<String, int> sizes() => <String, int>{
    for (final FileSystemEntity e in Directory(root).listSync(recursive: true))
      if (e is File) e.path: e.lengthSync(),
  };

  group('bindings', () {
    test('round-trip, every field', () async {
      const SyncBinding full = SyncBinding(
        bindingId: bindingId,
        vault: VaultId('0123456789abcdef0123456789abcdef'),
        vaultId: StableVaultId('0f8e2c1a-6b9d-4e3f-a1c2-7d5e9b3a4c10'),
        remoteUrl: 'https://example.invalid/r.git',
        firstRevision: 'aaaa',
        lastPushed: 'bbbb',
        uncertainPush: UncertainPush(expected: null, intended: 'cccc'),
      );

      await bindings.save(full);

      final BindingsRead read = await bindings.load();
      expect(read.bindings, <SyncBinding>[full]);
      expect(read.problems, isEmpty);
      expect(full.target, 'vaults/0f8e2c1a-6b9d-4e3f-a1c2-7d5e9b3a4c10');
    });

    test('none is no bindings, and reading creates nothing', () async {
      final BindingsRead read = await bindings.load();
      expect(read.bindings, isEmpty);
      expect(Directory(root).listSync(), isEmpty);
    });

    test('a damaged, newer, or misnamed binding is reported, kept', () async {
      await bindings.save(binding);
      final File good = File(
        p.join(bindings.folder.path, '$bindingId.binding.json'),
      );
      File(p.join(bindings.folder.path, 'x.binding.json'))
          .writeAsStringSync(good.readAsStringSync());
      File(
        p.join(
          bindings.folder.path,
          '1f1d2c3b-4a59-4e8d-9c7b-1a2b3c4d5e6f.binding.json',
        ),
      ).writeAsStringSync('{"format":9}');

      final BindingsRead read = await bindings.load();

      expect(read.bindings, <SyncBinding>[binding]);
      expect(read.problems.keys, hasLength(2));
    });
  });

  group('validation', () {
    test('no sync data is valid', () async {
      expect(await area.validate(root), isA<AreaValid>());
    });

    test('a binding with its Git directory is valid, and checking reads '
        'only', () async {
      await bound();
      final Map<String, int> before = sizes();

      expect(await area.validate(root), isA<AreaValid>());
      expect(sizes(), before);
    });

    test('a missing Git directory is invalid, never "no sync data"', () async {
      await bound();
      Directory(bindings.gitDirOf(bindingId)).deleteSync(recursive: true);

      final AreaValidation v = await area.validate(root);
      expect(v, isA<AreaInvalid>());
      expect((v as AreaInvalid).reason, contains('missing'));
    });

    test('a Git directory without a recorded revision is invalid', () async {
      await bound();
      await bindings.save(
        binding.copyWith(
          firstRevision: '1111111111111111111111111111111111111111',
        ),
      );

      final AreaValidation v = await area.validate(root);
      expect(
        (v as AreaInvalid).reason,
        contains('lacks the recorded revision'),
      );
    });

    test('a Git directory on another target is invalid', () async {
      await bound();
      File(p.join(bindings.gitDirOf(bindingId), 'HEAD'))
          .writeAsStringSync('ref: refs/heads/vaults/other\n');

      expect(await area.validate(root), isA<AreaInvalid>());
    });
  });

  test('an unreadable sync record is invalid, and kept', () async {
    await bound();
    final File record = File(
      p.join(bindings.folder.path, '$bindingId.record', 'record.json'),
    )..createSync(recursive: true);
    record.writeAsStringSync('{"format":');

    final AreaValidation v = await area.validate(root);

    expect((v as AreaInvalid).reason, contains('$bindingId.record'));
    expect(record.readAsStringSync(), '{"format":');
  });

  test('prepare stops sync work and closes the bindings', () async {
    int stops = 0;
    final SyncArea stopping = SyncArea(
      bindings,
      path: 'sync',
      stopWork: () async => stops++,
    );

    await stopping.prepare();
    await stopping.prepare();

    expect(stops, 2);
    await expectLater(
      bindings.save(binding),
      throwsA(isA<StoreClosedForMove>()),
    );
  });
}
