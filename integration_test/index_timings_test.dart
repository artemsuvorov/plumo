import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/index/application/vault_index.dart';
import 'package:plumo/features/index/application/vault_indexer.dart';
import 'package:plumo/features/index/data/vault_indexes.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import 'support/app_driver.dart';

/// M4 slice 3: how long each step of the index takes on the real platform,
/// on a generated vault, reported separately (ADR-012). Run it as a profile
/// build for figures close to a release:
///
///     flutter drive --profile --driver=test_driver/integration_test.dart ///       --target=integration_test/index_timings_test.dart -d <device>
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('timings');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('timings of each index step on a generated vault', (
    tester,
  ) async {
    const int count = 2000;
    final Directory vault = Directory(p.join(documents.path, 'Bench'))
      ..createSync(recursive: true);
    int bytes = 0;
    for (int i = 0; i < count; i++) {
      final Directory folder = Directory(p.join(vault.path, 'Folder ${i % 20}'))
        ..createSync(recursive: true);
      final String text = _note(i, count);
      bytes += utf8.encode(text).length;
      File(p.join(folder.path, 'Note $i.md')).writeAsStringSync(text);
    }
    const VaultId id = VaultId('00112233445566778899aabbccddeeff');
    final SerializedVaultStorage storage = SerializedVaultStorage(
      LocalVaultStorage(vault.path),
    );
    final Map<String, Object?> report = <String, Object?>{
      'platform': Platform.operatingSystem,
      'notes': count,
      'vaultBytes': bytes,
    };

    // What reading every note costs by itself, three ways, to tell the
    // index's own work from the file system's.
    final List<File> files = <File>[
      for (final FileSystemEntity e in vault.listSync(recursive: true))
        if (e is File) e,
    ];
    Stopwatch read = Stopwatch()..start();
    for (final File f in files) {
      f.readAsBytesSync();
    }
    report['readAllSyncMs'] = read.elapsedMilliseconds;
    read = Stopwatch()..start();
    for (final File f in files) {
      await f.readAsBytes();
    }
    report['readAllAsyncMs'] = read.elapsedMilliseconds;
    final LocalVaultStorage direct = LocalVaultStorage(vault.path);
    read = Stopwatch()..start();
    for (final File f in files) {
      await direct.readBytes(
        VaultPath.parse(p.relative(f.path, from: vault.path)),
      );
    }
    report['readAllThroughStorageMs'] = read.elapsedMilliseconds;

    // First open: a new index is built.
    VaultIndexes indexes = VaultIndexes(Directory(p.join(support.path, 'ix')));
    Stopwatch watch = Stopwatch()..start();
    VaultIndex index = await indexes.open(id, vault.path, storage);
    await index.idle();
    report['firstOpenWallMs'] = watch.elapsedMilliseconds;
    IndexTimings timings = await index.timings();
    report['firstOpen'] = timings.toJson();
    expect(timings.rebuild, isNotNull);
    expect(await index.notes(), hasLength(count));

    // One note saved through the app, until the index has it.
    watch = Stopwatch()..start();
    await storage.writeText(
      VaultPath.parse('Folder 0/Note 0.md'),
      '# Changed\n\nzebrafish',
    );
    await index.idle();
    report['oneSaveIndexedMs'] = watch.elapsedMicroseconds / 1000;

    // Reopen: quick, then full reconciliation and the integrity check,
    // each timed on its own; no rebuild.
    await indexes.closeAll();
    indexes = VaultIndexes(Directory(p.join(support.path, 'ix')));
    watch = Stopwatch()..start();
    index = await indexes.open(id, vault.path, storage);
    await index.idle();
    report['reopenWallMs'] = watch.elapsedMilliseconds;
    timings = await index.timings();
    report['reopen'] = timings.toJson();
    expect(timings.rebuild, isNull);
    expect(timings.reopen, isNotNull);
    expect(timings.fullReconcile, isNotNull);
    expect(timings.integrityCheck, isNotNull);

    // An explicit rebuild.
    await index.rebuild();
    report['rebuild'] = (await index.timings()).toJson();
    expect(await index.notes(), hasLength(count));
    await indexes.closeAll();

    // ignore: avoid_print
    print('INDEX_TIMINGS ${jsonEncode(report)}');
  });
}

/// A generated note of a few hundred words with headings and links.
String _note(int i, int count) {
  const List<String> words = <String>[
    'project',
    'garden',
    'meeting',
    'idea',
    'plan',
    'review',
    'travel',
    'список',
    'заметка',
    'ёжик',
    'поиск',
    'sync',
    'index',
    'design',
  ];
  final StringBuffer out = StringBuffer('# Note $i\n\n');
  for (int s = 0; s < 3; s++) {
    out.write('## Section $s\n\n');
    for (int w = 0; w < 120; w++) {
      out.write(words[(i * 7 + s * 13 + w) % words.length]);
      out.write(w % 40 == 39 ? '\n' : ' ');
    }
    out.write('See [[Note ${(i * 31 + s) % count}]].\n\n');
  }
  return out.toString();
}
