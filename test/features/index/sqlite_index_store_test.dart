import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/index/application/derive_indexed_note.dart';
import 'package:plumo/features/index/application/index_store.dart';
import 'package:plumo/features/index/data/sqlite_index_store.dart';
import 'package:plumo/features/index/domain/indexed_note.dart';
import 'package:plumo/features/index/domain/search_hit.dart';
import 'package:plumo/features/links/domain/link_resolution.dart';
import 'package:plumo/features/markdown/data/markdown_package_parser.dart';
import 'package:plumo/features/markdown/domain/markdown_document.dart';
import 'package:plumo/features/search/application/note_catalog.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../support/links_vault.dart';

VaultPath _p(String path) => VaultPath.parse(path);

IndexedNote _note(String path, String text, {int modified = 1}) =>
    deriveIndexedNote(_p(path), utf8.encode(text), modified: modified);

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('plumo_index_');
    file = File(p.join(dir.path, 'index.sqlite'));
  });

  tearDown(() => dir.deleteSync(recursive: true));

  group('deriving a note', () {
    test('headings, links with positions, hash, and keys', () {
      final IndexedNote n = _note(
        'Work/Caf\u00E9.md',
        '# Top\n\nSee [[Plan#Next|the plan]] and `[[not]]`.\n',
      );
      expect(n.title, 'Caf\u00E9');
      expect(n.titleKey, 'caf\u00E9');
      expect(n.pathKeys, <String>['work', 'caf\u00E9.md']);
      expect(n.headings.single.key, 'top');
      final IndexedLink link = n.links.single;
      expect(
        <Object?>[link.target, link.heading, link.label],
        <Object?>['Plan', 'Next', 'the plan'],
      );
      expect(
        n.text.substring(link.start!, link.end!),
        '[[Plan#Next|the plan]]',
      );
      expect(n.hash, hasLength(64));
    });

    test('a decomposed name has the same keys as a composed one', () {
      expect(
        _note('Cafe\u0301.md', '').titleKey,
        _note('Caf\u00E9.md', '').titleKey,
      );
    });

    test('a file that is not UTF-8 is still a note, without text', () {
      final IndexedNote n = deriveIndexedNote(_p('bin.md'), <int>[
        0xFF,
        0xFE,
      ], modified: 0);
      expect(n.readable, isFalse);
      expect(n.title, 'bin');
      expect(n.links, isEmpty);
    });

    test('links lose their positions when parser and locator disagree', () {
      final IndexedNote n = _note(
        'a.md',
        '[see [[a]]][ref]\n\n[[b]]\n\n[ref]: https://example.com\n',
      );
      expect(n.links.map((IndexedLink l) => l.target), <String>['b']);
      expect(n.links.single.start, isNull);
    });

    test('only visible Markdown files are indexed notes', () {
      expect(isIndexedNotePath(_p('a/b.md')), isTrue);
      expect(isIndexedNotePath(_p('a/b.MD')), isTrue);
      expect(isIndexedNotePath(_p('.hidden/b.md')), isFalse);
      expect(isIndexedNotePath(_p('a/.b.md')), isFalse);
      expect(isIndexedNotePath(_p('a/b.txt')), isFalse);
    });
  });

  group('the store', () {
    test('keeps notes across a reopen and replaces by path', () {
      SqliteIndexStore store = SqliteIndexStore.open(file);
      store.putAll(<IndexedNote>[_note('a.md', 'one'), _note('b/c.md', 'two')]);
      store.putAll(<IndexedNote>[_note('a.md', 'three')]);
      store.close();

      store = SqliteIndexStore.open(file);
      expect(store.notes(), <VaultPath>[_p('a.md'), _p('b/c.md')]);
      expect(_found(store, 'three'), <VaultPath>[_p('a.md')]);
      expect(_found(store, 'one'), isEmpty);
      expect(store.complete, isTrue);
      store.close();
    });

    test('removes a folder by its path, not by a shared prefix', () {
      final SqliteIndexStore store = SqliteIndexStore.open(file);
      store.putAll(<IndexedNote>[
        _note('Work/a.md', ''),
        _note('Work/Sub/b.md', ''),
        _note('Work2/c.md', ''),
        _note('Work.md', ''),
      ]);
      store.removeWithin(_p('Work'));
      expect(store.notes(), <VaultPath>[_p('Work.md'), _p('Work2/c.md')]);
      expect(store.dump(), contains('orphan text rows: 0'));
      store.close();
    });

    test('the same notes give the same dump in any order', () {
      final List<IndexedNote> notes = <IndexedNote>[
        _note('a.md', '# A\n\n[[b]]'),
        _note('b.md', '# B\n\n[[a#A|x]]'),
        _note('c/d.md', 'text'),
      ];
      final SqliteIndexStore one = SqliteIndexStore.open(file);
      one.putAll(notes);
      final SqliteIndexStore two = SqliteIndexStore.open(
        File(p.join(dir.path, 'two.sqlite')),
      );
      for (final IndexedNote n in notes.reversed) {
        two.putAll(<IndexedNote>[n]);
      }
      two.putAll(<IndexedNote>[_note('x.md', '')]);
      two.remove(_p('x.md'));
      expect(two.dump(), one.dump());
      one.close();
      two.close();
    });

    test('a cleared index is incomplete until marked complete', () {
      SqliteIndexStore store = SqliteIndexStore.open(file);
      store.putAll(<IndexedNote>[_note('a.md', '')]);
      store.clear();
      expect(store.notes(), isEmpty);
      store.close();
      // A crash during a rebuild is seen on the next open.
      store = SqliteIndexStore.open(file);
      expect(store.complete, isFalse);
      store.markComplete();
      expect(store.complete, isTrue);
      store.close();
    });

    test('Cyrillic and accented search ignores case, not letters', () {
      final SqliteIndexStore store = SqliteIndexStore.open(file);
      store.putAll(<IndexedNote>[
        _note(
          'a.md',
          '\u0421\u043F\u0438\u0441\u043E\u043A \u0434\u0435\u043B \u0438 \u0451\u0436\u0438\u043A',
        ),
        _note('b.md', 'Caf\u00E9'),
      ]);
      expect(_found(store, '\u0421\u041F\u0418\u0421'), <VaultPath>[
        _p('a.md'),
      ]);
      expect(_found(store, '\u0435\u0436\u0438\u043A'), isEmpty);
      expect(_found(store, 'cafe'), <VaultPath>[_p('b.md')]);
      expect(_found(store, 'NOT "x" OR*'), isEmpty, reason: 'no FTS syntax');
      store.close();
    });
  });

  group('lookups resolve exactly as NoteLinkResolver', () {
    test('every link of the links_vault fixture', () async {
      final SqliteIndexStore store = SqliteIndexStore.open(file);
      final List<VaultPath> notes = await listNotes(
        LocalVaultStorage(linksVaultPath),
      );
      store.putAll(<IndexedNote>[
        for (final VaultPath note in notes)
          deriveIndexedNote(
            note,
            File(p.joinAll(<String>[linksVaultPath, ...note.segments]))
                .readAsBytesSync(),
            modified: 0,
          ),
      ]);
      final NoteLinkResolver resolver = NoteLinkResolver(notes);
      int checked = 0;
      for (final VaultPath note in notes) {
        for (final WikiLinkInline link in wikiLinksOf(
          parseMarkdown(linksVaultNote('$note')),
        )) {
          if (link.parts.target.isEmpty) {
            continue; // The note itself; no lookup involved.
          }
          expect(
            store.candidates(link.parts.target),
            _candidatesOf(resolver.resolve(link.parts.target, from: note)),
            reason: '${link.parts} in $note',
          );
          checked++;
        }
      }
      expect(checked, greaterThan(20));
      store.close();
    });

    test('names in other Unicode forms and cases', () {
      final SqliteIndexStore store = SqliteIndexStore.open(file);
      final List<VaultPath> notes = <VaultPath>[
        _p('Cafe\u0301.md'),
        _p('\u0415\u0308\u043B\u043A\u0430/\u0419\u043E\u0434.md'),
        _p('Work/Q1/Plan.md'),
        _p('plan.md'),
        _p('\uFB01le.md'),
      ];
      store.putAll(<IndexedNote>[
        for (final VaultPath n in notes) _note('$n', ''),
      ]);
      final NoteLinkResolver resolver = NoteLinkResolver(notes);
      for (final String target in <String>[
        'CAF\u00C9',
        '\u0401\u043B\u043A\u0430/\u0418\u0306\u043E\u0434',
        'q1/plan.md',
        'Plan',
        '/PLAN',
        'file',
        '\uFB01LE',
        '1/Plan',
        'a/../b',
      ]) {
        expect(
          store.candidates(target),
          _candidatesOf(resolver.resolve(target, from: _p('x.md'))),
          reason: target,
        );
      }
      store.close();
    });
  });

  group('unusable indexes are refused, to be rebuilt', () {
    test('a file that is not a database', () {
      file.writeAsBytesSync(List<int>.filled(4096, 0x41));
      expect(() => SqliteIndexStore.open(file), throwsA(isA<IndexUnusable>()));
      SqliteIndexStore.deleteFiles(file);
      SqliteIndexStore.open(file).close();
    });

    test('another schema or derivation version', () {
      SqliteIndexStore.open(file).close();
      Database db = sqlite3.open(file.path)
        ..execute('PRAGMA user_version = 99');
      db.close();
      expect(() => SqliteIndexStore.open(file), throwsA(isA<IndexUnusable>()));

      SqliteIndexStore.deleteFiles(file);
      SqliteIndexStore.open(file).close();
      db = sqlite3.open(file.path)
        ..execute("UPDATE meta SET value = '0' WHERE key = 'derivation'");
      db.close();
      expect(() => SqliteIndexStore.open(file), throwsA(isA<IndexUnusable>()));
    });

    test('damage found only by the integrity check', () {
      final SqliteIndexStore store = SqliteIndexStore.open(file);
      store.putAll(<IndexedNote>[
        for (int i = 0; i < 300; i++)
          _note('n$i.md', List<String>.filled(50, 'word $i').join(' ')),
      ]);
      store.close();
      sqlite3.open(file.path)
        ..execute('PRAGMA wal_checkpoint(TRUNCATE)')
        ..close();
      final RandomAccessFile raf = file.openSync(mode: FileMode.append);
      final int length = raf.lengthSync();
      for (int at = length ~/ 3; at < length * 2 ~/ 3; at += 4096) {
        raf.setPositionSync(at + 100);
        raf.writeFromSync(List<int>.generate(64, (int i) => (i * 37) & 0xff));
      }
      raf.closeSync();

      String? problem;
      try {
        final SqliteIndexStore damaged = SqliteIndexStore.open(file);
        problem = damaged.integrityProblem();
        damaged.close();
      } on IndexUnusable catch (error) {
        problem = error.reason;
      } on SqliteException catch (error) {
        expect(isCorruption(error), isTrue);
        problem = error.message;
      }
      expect(problem, isNotNull);
    });
  });
}

List<VaultPath> _candidatesOf(LinkResolution resolution) =>
    switch (resolution) {
      ResolvedLink(:final VaultPath note) => <VaultPath>[note],
      AmbiguousLink(:final List<VaultPath> candidates) => candidates,
      UnresolvedLink() || InvalidLink() => const <VaultPath>[],
    };

/// The notes [store] finds for [query], in order.
List<VaultPath> _found(SqliteIndexStore store, String query) =>
    store.search(query).map((SearchHit h) => h.note).toList();
