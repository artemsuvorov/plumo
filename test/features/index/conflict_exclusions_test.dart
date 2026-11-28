import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/index/application/vault_indexer.dart';
import 'package:plumo/features/index/data/sqlite_index_store.dart';
import 'package:plumo/features/index/domain/backlink.dart';
import 'package:plumo/features/index/domain/search_hit.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/search/application/note_catalog.dart';
import 'package:plumo/features/sync/application/conflict_state.dart';
import 'package:plumo/features/sync/domain/conflict_data.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_change.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

VaultPath _p(String path) => VaultPath.parse(path);

Uint8List _b(String s) => Uint8List.fromList(utf8.encode(s));

/// A receiving device's view of a conflict (ADR-018, section 6): copies
/// stay out of link resolution, suggestions, quick open, backlinks, and
/// link updates; search finds them marked and last; renames wait.
void main() {
  late Directory dir;
  late SerializedVaultStorage storage;
  late VaultIndexer indexer;
  late ConflictWrites conflict;
  late String copy;

  void write(String path, List<int> bytes) {
    final File f = File(
      p.joinAll(<String>[dir.path, 'vault', ...path.split('/')]),
    );
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(bytes);
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('plumo_exclusions_');
    Directory(p.join(dir.path, 'vault')).createSync();
    storage = SerializedVaultStorage(
      LocalVaultStorage(p.join(dir.path, 'vault')),
    );
    conflict = conflictWritesOf(
      vaultId: '0f8e2c1a-6b9d-4e3f-a1c2-7d5e9b3a4c10',
      kind: ConflictKind.bothModified,
      basePath: 'Plan.md',
      baseBytes: _b('base\n'),
      a: (
        op: SideOp.modified,
        path: 'Plan.md',
        bytes: _b('plan mine, see [[Other]]\n'),
      ),
      b: (
        op: SideOp.modified,
        path: 'Plan.md',
        bytes: _b('plan theirs, see [[Other]]\n'),
      ),
    );
    copy = conflict.record.copy!.path!;
    // As a receiving device's apply writes them: record, copy, placed.
    write('Other.md', _b('links to [[Plan]]\n'));
    write(recordPathOf(conflict.record.conflictId), conflict.record.encode());
    write(copy, conflict.copyBytes!);
    write('Plan.md', conflict.placedBytes);
    final File db = File(p.join(dir.path, 'index.sqlite'));
    indexer = VaultIndexer(
      storage: storage,
      openStore: () => SqliteIndexStore.open(db),
      deleteStore: () => SqliteIndexStore.deleteFiles(db),
      isCorruption: isCorruption,
      retryDelay: Duration.zero,
    );
    await indexer.open();
    await indexer.idle();
  });

  tearDown(() async {
    await indexer.close();
    dir.deleteSync(recursive: true);
  });

  test('a copy is not offered as a note, and no link resolves to it', () {
    expect(indexer.notes(), <VaultPath>[_p('Other.md'), _p('Plan.md')]);
    final String copyTitle = p.basenameWithoutExtension(copy);
    expect(indexer.candidates(copyTitle), isEmpty);
    expect(indexer.candidates('Plan'), <VaultPath>[_p('Plan.md')]);
  });

  test('links inside a copy are not backlinks', () {
    final List<Backlink> back = indexer.backlinks(_p('Other.md'))!;
    expect(back.map((Backlink b) => b.source), <VaultPath>[_p('Plan.md')]);
  });

  test('search finds the copy, marked, after the other notes', () {
    final List<SearchHit> hits = indexer.search('plan')!;
    expect(hits.last.note, _p(copy));
    expect(hits.last.conflictCopy, isTrue);
    expect(hits.first.conflictCopy, isFalse);
  });

  test('a record that arrives later marks its copy then', () async {
    final File record = File(
      p.join(dir.path, 'vault', recordPathOf(conflict.record.conflictId)),
    );
    record.deleteSync();
    indexer.notify(EntryDeleted(_p(recordPathOf(conflict.record.conflictId))));
    await indexer.idle();
    expect(
      indexer.notes(),
      contains(_p(copy)),
      reason: 'only a record makes a copy',
    );

    record.writeAsBytesSync(conflict.record.encode());
    indexer.notify(FileWritten(_p(recordPathOf(conflict.record.conflictId))));
    await indexer.idle();
    expect(indexer.notes(), isNot(contains(_p(copy))));
  });

  test('walking the folders leaves copies out too', () async {
    expect(await listNotes(storage), isNot(contains(_p(copy))));
  });

  test('renaming, moving, or deleting a conflicted file waits for the '
      'resolution', () async {
    final NoteService notes = NoteService(
      storage,
      relocationGuard: (VaultPath path) async =>
          (await readConflictState(storage)).relocationBlocked(path),
    );

    for (final Future<Object?> Function() action
        in <Future<Object?> Function()>[
          () => notes.rename(_p('Plan.md'), 'Renamed'),
          () => notes.rename(_p(copy), 'Kept'),
          () => notes.delete(_p(copy)),
        ]) {
      await expectLater(
        action(),
        throwsA(
          isA<NoteActionRejected>().having(
            (NoteActionRejected e) => e.message,
            'message',
            'Resolve the conflict first.',
          ),
        ),
      );
    }
    // Unrelated notes move as before.
    expect(await notes.rename(_p('Other.md'), 'Elsewhere'), _p('Elsewhere.md'));

    // Once a resolution event exists, the guard lets go.
    write(
      '.plumo/conflicts/resolutions/${conflict.record.conflictId}-0123456789abcdef.json',
      _b('{}'),
    );
    expect(await notes.rename(_p('Plan.md'), 'Renamed'), _p('Renamed.md'));
  });
}
