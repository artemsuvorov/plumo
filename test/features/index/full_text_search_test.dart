import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/index/application/vault_indexer.dart';
import 'package:plumo/features/index/data/sqlite_index_store.dart';
import 'package:plumo/features/index/domain/search_hit.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

import '../../support/vault_fakes.dart';

VaultPath _p(String path) => VaultPath.parse(path);

void main() {
  late Directory dir;
  late FakeVaultStorage disk;
  late SerializedVaultStorage app;
  late NoteService notes;
  late VaultIndexer indexer;
  int stores = 0;

  VaultIndexer indexerOver(VaultStorage storage) {
    final File file = File(p.join(dir.path, 'index${stores++}.sqlite'));
    return VaultIndexer(
      storage: storage,
      openStore: () => SqliteIndexStore.open(file),
      deleteStore: () => SqliteIndexStore.deleteFiles(file),
      isCorruption: isCorruption,
      retryDelay: Duration.zero,
    );
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('plumo_search_');
    disk = FakeVaultStorage()
      ..addFile('Garden plan.md', 'Nothing to see.')
      ..addFile('Other.md', 'The garden plan for spring.')
      ..addFile('Garden.md', 'A plan, later.')
      ..addFolder('Work')
      ..addFile('Work/Meeting.md', 'Notes about planning and gardens.')
      ..addFile('Unrelated.md', 'Bicycles.');
    app = SerializedVaultStorage(disk);
    notes = NoteService(app);
    indexer = indexerOver(disk);
    app.changes.listen(indexer.notify);
    await indexer.open();
  });

  tearDown(() async {
    await indexer.close();
    dir.deleteSync(recursive: true);
  });

  Future<List<String>> found(String query) async {
    await indexer.idle();
    return <String>[
      for (final SearchHit hit in indexer.search(query)!) '${hit.note}',
    ];
  }

  group('what matches', () {
    test('every word, as a word or its start, in title or text', () async {
      expect(await found('gard pla'), <String>[
        'Garden plan.md',
        'Garden.md',
        'Other.md',
        'Work/Meeting.md',
      ]);
      expect(await found('garden zebra'), isEmpty, reason: 'all words needed');
      expect(await found('arden'), isEmpty, reason: 'starts of words only');
    });

    test('letter case does not matter', () async {
      expect(await found('GARDEN PLAN'), await found('garden plan'));
      expect(await found('BICYC'), <String>['Unrelated.md']);
    });

    test('nothing typed is read as search syntax', () async {
      for (final String query in <String>[
        'NOT garden',
        '"garden',
        'garden*',
        'title:garden',
        '-garden',
        'garden OR bicycles',
        '(garden',
        '^garden',
      ]) {
        expect(() => indexer.search(query), returnsNormally, reason: query);
      }
      expect(
        await found('garden OR bicycles'),
        isEmpty,
        reason: 'or is a word',
      );
      expect(await found('   '), isEmpty);
      expect(await found('***'), isEmpty);
    });
  });

  group('order', () {
    test('notes with every word in the title come first', () async {
      await indexer.idle();
      final List<SearchHit> hits = indexer.search('garden plan')!;
      expect(hits.first.note, _p('Garden plan.md'));
      expect(hits.first.inTitle, isTrue);
      expect(hits.skip(1).every((SearchHit h) => !h.inTitle), isTrue);
      // Garden.md has "garden" in its title but "plan" only in its text:
      // not a title match.
      expect(
        hits.firstWhere((SearchHit h) => h.note == _p('Garden.md')).inTitle,
        isFalse,
      );
    });

    test('equal notes are ordered by path, the same every time', () async {
      disk
        ..addFile('b/Same.md', 'twin text')
        ..addFile('a/Same.md', 'twin text')
        ..addFile('c/Same.md', 'twin text');
      await indexer.reconcile(full: true);
      final List<String> first = await found('twin');
      expect(first, <String>['a/Same.md', 'b/Same.md', 'c/Same.md']);
      for (int i = 0; i < 5; i++) {
        expect(await found('twin'), first);
      }
    });
  });

  group('Unicode and Cyrillic', () {
    setUp(() async {
      disk
        ..addFile(
          '\u0421\u043F\u0438\u0441\u043E\u043A \u0434\u0435\u043B.md',
          '\u041A\u0443\u043F\u0438\u0442\u044C \u0451\u043B\u043A\u0443 \u0438 \u043C\u043E\u0439 \u044F\u0449\u0438\u043A.',
        )
        ..addFile(
          '\u0415\u0434\u0430.md',
          '\u041C\u043E\u0438 \u043A\u043D\u0438\u0433\u0438 \u0438 \u0435\u043B\u043A\u0430.',
        )
        // Decomposed: й as и plus a combining breve, é as e plus an accent.
        ..addFile(
          'Decomposed.md',
          'Cafe\u0301 and \u0438\u0306\u043E\u0434 here.',
        )
        ..addFile('Ligature.md', 'A \uFB01le.');
      await indexer.reconcile(full: true);
    });

    test('Cyrillic ignores case and finds starts of words', () async {
      expect(await found('\u0421\u041F\u0418\u0421\u041E\u041A'), <String>[
        '\u0421\u043F\u0438\u0441\u043E\u043A \u0434\u0435\u043B.md',
      ]);
      expect(await found('\u0441\u043F\u0438\u0441 \u0434\u0435'), <String>[
        '\u0421\u043F\u0438\u0441\u043E\u043A \u0434\u0435\u043B.md',
      ]);
      expect(await found('\u041A\u041D\u0418\u0413'), <String>[
        '\u0415\u0434\u0430.md',
      ]);
    });

    test(
      '\u0451 and \u0435, \u0439 and \u0438 stay different letters',
      () async {
        expect(await found('\u0451\u043B\u043A\u0443'), <String>[
          '\u0421\u043F\u0438\u0441\u043E\u043A \u0434\u0435\u043B.md',
        ]);
        expect(await found('\u0435\u043B\u043A\u0430'), <String>[
          '\u0415\u0434\u0430.md',
        ]);
        expect(await found('\u043C\u043E\u0439'), <String>[
          '\u0421\u043F\u0438\u0441\u043E\u043A \u0434\u0435\u043B.md',
        ]);
        expect(await found('\u043C\u043E\u0438'), <String>[
          '\u0415\u0434\u0430.md',
        ]);
      },
    );

    test('composed and decomposed text match either way', () async {
      // Typed composed, stored decomposed.
      expect(await found('caf\u00E9'), <String>['Decomposed.md']);
      expect(await found('\u0439\u043E\u0434'), <String>['Decomposed.md']);
      // Typed decomposed.
      expect(await found('\u0438\u0306\u043E\u0434'), <String>[
        'Decomposed.md',
      ]);
      // The decomposed й is not read as и.
      expect(await found('\u0438\u043E\u0434'), isEmpty);
    });

    test('compatibility characters are not folded', () async {
      expect(await found('\uFB01le'), <String>['Ligature.md']);
      expect(await found('file'), isEmpty);
    });
  });

  group('the index follows the notes', () {
    test('create, edit, rename, move, and delete', () async {
      await notes.createNote(VaultPath.root, 'Kites');
      await app.writeText(_p('Kites.md'), 'Flying in the wind.');
      expect(await found('wind'), <String>['Kites.md']);
      expect(await found('kite'), <String>['Kites.md']);

      await app.writeText(_p('Kites.md'), 'Grounded now.');
      expect(await found('wind'), isEmpty);
      expect(await found('grounded'), <String>['Kites.md']);

      await notes.rename(_p('Kites.md'), 'Paper planes');
      expect(await found('kite'), isEmpty);
      expect(await found('paper'), <String>['Paper planes.md']);

      await notes.move(_p('Paper planes.md'), _p('Work'));
      expect(await found('grounded'), <String>['Work/Paper planes.md']);

      await notes.delete(_p('Work'));
      expect(await found('grounded'), isEmpty);
      expect(await found('planning'), isEmpty);
    });

    test('an incremental index answers like a rebuilt one', () async {
      await notes.createNote(VaultPath.root, 'Extra garden');
      await app.writeText(_p('Other.md'), 'No garden here any more.');
      await notes.rename(_p('Garden.md'), 'Plot');
      await notes.delete(_p('Unrelated.md'));
      await indexer.idle();

      final VaultIndexer fresh = indexerOver(disk);
      await fresh.open();
      for (final String query in <String>[
        'garden',
        'gard pla',
        'plot',
        'bicycle',
        'extra',
        'later',
      ]) {
        expect(
          indexer.search(query)!.map((SearchHit h) => '$h ${h.snippet}'),
          fresh.search(query)!.map((SearchHit h) => '$h ${h.snippet}'),
          reason: query,
        );
      }
      await fresh.close();
    });

    test('no answer while the index cannot be trusted', () async {
      final VaultIndexer unopened = indexerOver(disk);
      expect(unopened.search('garden'), isNull);
      await unopened.close();
    });
  });

  test('a snippet shows the words around a match on one line', () async {
    disk.files[_p('Other.md')] = Uint8List.fromList(
      '# Spring\n\nThe   garden\nplan for spring.'.codeUnits,
    );
    await indexer.reconcile(full: true);
    final SearchHit hit = indexer
        .search('garden')!
        .firstWhere((SearchHit h) => h.note == _p('Other.md'));
    expect(hit.snippet, isNot(contains('\n')));
    expect(hit.snippet, contains('The garden plan'));
    final (int start, int end) = hit.matched.single;
    expect(hit.snippet.substring(start, end), 'garden');
  });
}
