import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/index/application/vault_index.dart';
import 'package:plumo/features/index/application/vault_indexer.dart';
import 'package:plumo/features/index/data/vault_indexes.dart';
import 'package:plumo/features/index/domain/backlink.dart';
import 'package:plumo/features/index/domain/search_hit.dart';
import 'package:plumo/features/index/domain/tag_summary.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

VaultPath _p(String path) => VaultPath.parse(path);

/// The index as the app runs it: in a background isolate over real files
/// and a real database, fed by the vault storage's change events.
void main() {
  late Directory root;
  late Directory vaultDir;
  late Directory support;
  late SerializedVaultStorage storage;
  late VaultIndexes indexes;
  const VaultId id = VaultId('0123456789abcdef0123456789abcdef');

  setUp(() {
    root = Directory.systemTemp.createTempSync('plumo_isolate_');
    vaultDir = Directory(p.join(root.path, 'vault'))..createSync();
    support = Directory(p.join(root.path, 'indexes'));
    File(p.join(vaultDir.path, 'a.md')).writeAsStringSync('# A\n\n[[b]]');
    Directory(p.join(vaultDir.path, 'Work')).createSync();
    File(p.join(vaultDir.path, 'Work', 'b.md')).writeAsStringSync('# B');
    storage = SerializedVaultStorage(LocalVaultStorage(vaultDir.path));
    indexes = VaultIndexes(support);
  });

  tearDown(() async {
    await indexes.forget(id);
    root.deleteSync(recursive: true);
  });

  test('builds, follows the app\'s changes, and reopens quickly', () async {
    VaultIndex index = await indexes.open(id, vaultDir.path, storage);
    await index.idle();
    expect(await index.notes(), <VaultPath>[_p('Work/b.md'), _p('a.md')]);
    IndexTimings timings = await index.timings();
    expect(timings.rebuild, isNotNull, reason: 'a new index is built');

    final NoteService notes = NoteService(storage, catalog: index);
    await notes.createNote(_p('Work'), 'Fresh');
    await notes.rename(_p('a.md'), 'Alpha');
    await index.idle();
    expect(await notes.catalog.notes(), <VaultPath>[
      _p('Alpha.md'),
      _p('Work/Fresh.md'),
      _p('Work/b.md'),
    ]);
    // Search and backlinks come from the isolate too, after the rename.
    final List<SearchHit>? hits = await index.search('alph');
    expect(hits!.map((SearchHit h) => '${h.note} ${h.inTitle}'), <String>[
      'Alpha.md true',
    ]);
    final List<Backlink>? back = await index.backlinks(_p('Work/b.md'));
    expect(back!.map((Backlink b) => '${b.source}'), <String>['Alpha.md']);
    expect(
      back.single.context.substring(
        back.single.contextStart,
        back.single.contextEnd,
      ),
      'b',
    );

    await index.close();
    // Another program adds a note while the app is closed.
    File(p.join(vaultDir.path, 'Outside.md')).writeAsStringSync('hello');
    indexes = VaultIndexes(support);
    index = await indexes.open(id, vaultDir.path, storage);
    await index.idle();

    timings = await index.timings();
    expect(timings.rebuild, isNull, reason: 'an intact index is reopened');
    expect(timings.reopen, isNotNull);
    expect(timings.quickReconcile, isNotNull);
    expect(timings.fullReconcile, isNotNull);
    expect(timings.integrityCheck, isNotNull);
    expect(await index.notes(), contains(_p('Outside.md')));
  });

  test('answers tag questions from the isolate', () async {
    File(p.join(vaultDir.path, 'Work', 'c.md'))
        .writeAsStringSync('---\ntags: [Plumo]\n---\n#plumo/m1 #\u{1D49C}');
    final VaultIndex index = await indexes.open(id, vaultDir.path, storage);
    await index.idle();
    expect(await index.tags(), <TagSummary>[
      const TagSummary(label: 'Plumo', key: 'plumo', noteCount: 1),
      const TagSummary(label: 'plumo/m1', key: 'plumo/m1', noteCount: 1),
      const TagSummary(label: '\u{1D49C}', key: '\u{1D49C}', noteCount: 1),
    ]);
    expect(await index.notesWithTag('PLUMO'), <VaultPath>[_p('Work/c.md')]);
    await index.close();
  });

  test('a rebuild reports its work and keeps answering', () async {
    final VaultIndex index = await indexes.open(id, vaultDir.path, storage);
    await index.idle();
    final List<bool> busy = <bool>[];
    index.busyChanges.listen(busy.add);

    await index.rebuild();
    await index.idle();

    expect(busy, containsAllInOrder(<bool>[true, false]));
    expect(await index.notes(), hasLength(2));
  });

  test('forgetting a vault deletes its index; orphans are swept', () async {
    final VaultIndex index = await indexes.open(id, vaultDir.path, storage);
    await index.idle();
    expect(indexes.folderOf(id).existsSync(), isTrue);
    final Directory orphan = indexes.folderOf(
      const VaultId('ffffffffffffffffffffffffffffffff'),
    )..createSync(recursive: true);

    indexes.sweep(<VaultId>{id});
    expect(orphan.existsSync(), isFalse);
    expect(indexes.folderOf(id).existsSync(), isTrue);

    await indexes.forget(id);
    expect(indexes.folderOf(id).existsSync(), isFalse);
  });
}
