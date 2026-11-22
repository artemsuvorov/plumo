import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/index/application/derive_indexed_note.dart';
import 'package:plumo/features/index/application/index_store.dart';
import 'package:plumo/features/index/data/sqlite_index_store.dart';
import 'package:plumo/features/index/domain/indexed_note.dart';
import 'package:plumo/features/index/domain/tag_summary.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:sqlite3/sqlite3.dart';

VaultPath _p(String path) => VaultPath.parse(path);

IndexedNote _note(String path, String text) =>
    deriveIndexedNote(_p(path), utf8.encode(text), modified: 1);

List<String> _names(IndexedNote note) => <String>[
  for (final IndexedTag tag in note.tags) tag.name,
];

void main() {
  group('deriving tags', () {
    test('front-matter tags first, then inline tags in source order', () {
      final IndexedNote note = _note(
        'a.md',
        '---\ntags: [Work, plumo/m1]\n---\n#later and #Work again\n',
      );
      expect(_names(note), <String>['Work', 'plumo/m1', 'later', 'Work']);
      expect(
        <bool>[for (final IndexedTag t in note.tags) t.inline],
        <bool>[false, false, true, true],
      );
      expect(note.tags.first.start, isNull);
      expect(note.tags.first.key, note.tags.last.key);
    });

    test('inline ranges are exact in the whole text', () {
      const String text =
          '---\n\u{1D49C}: \u{1F600}\ntags: [x]\n---\n'
          '\u{41F}\u{1F600} #\u{1D49C}b and #cafe\u{301}\n';
      final IndexedNote note = _note('a.md', text);
      for (final IndexedTag tag in note.tags.where(
        (IndexedTag t) => t.inline,
      )) {
        expect(text.substring(tag.start!, tag.end!), '#${tag.name}');
      }
      expect(_names(note), <String>['x', '\u{1D49C}b', 'cafe\u{301}']);
    });

    test('the parser decides the tags; disagreeing ranges are dropped', () {
      // The locator does not know reference links, so it reads a tag in
      // `[ #x][r]`; the parser makes that link text.
      final IndexedNote note = _note('a.md', '#a [ #x][r]\n\n[r]: https://a.b');
      expect(_names(note), <String>['a']);
      expect(note.tags.single.start, isNull);
      expect(_note('a.md', '#a #b').tags.first.start, 0);
    });

    test('a malformed block gives only inline tags', () {
      expect(_names(_note('a.md', '---\ntags: [a\n---\n#b\n')), <String>['b']);
    });

    test('unsupported values are no tags', () {
      expect(
        _names(_note('a.md', '---\ntags: [ok, 2024, "#x", a b]\n---\n')),
        <String>['ok'],
      );
    });

    test('a note that is not UTF-8 has none', () {
      final IndexedNote note = deriveIndexedNote(_p('a.md'), <int>[
        0xFF,
        0x23,
        0x61,
      ], modified: 1);
      expect(note.tags, isEmpty);
    });
  });

  group('the store', () {
    late Directory dir;
    late File file;
    late SqliteIndexStore store;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('plumo_tags_');
      file = File(p.join(dir.path, 'index.sqlite'));
      store = SqliteIndexStore.open(file);
    });

    tearDown(() {
      store.close();
      dir.deleteSync(recursive: true);
    });

    test('lists tags by key, labeled by their first occurrence', () {
      store.putAll(<IndexedNote>[
        _note('b.md', '#work #Work'),
        _note('a.md', '---\ntags: [WORK]\n---\n#work'),
        _note('c.md', '#Other'),
      ]);
      expect(store.tags(), <TagSummary>[
        const TagSummary(label: 'Other', key: 'other', noteCount: 1),
        const TagSummary(label: 'WORK', key: 'work', noteCount: 2),
      ]);
    });

    test('labels composed and decomposed spellings as one tag', () {
      store.putAll(<IndexedNote>[
        _note('a.md', '#cafe\u{301}'),
        _note('b.md', '#Caf\u{E9}'),
      ]);
      expect(store.tags(), <TagSummary>[
        TagSummary(label: 'cafe\u{301}', key: 'caf\u{E9}', noteCount: 2),
      ]);
      expect(store.notesWithTag('caf\u{E9}'), <VaultPath>[
        _p('a.md'),
        _p('b.md'),
      ]);
    });

    test('finds nested tags by whole levels', () {
      store.putAll(<IndexedNote>[
        _note('a.md', '#project'),
        _note('b.md', '#project/plumo'),
        _note('c.md', '#project/plumo/m1'),
        _note('d.md', '#projects #proj'),
      ]);
      expect(store.notesWithTag('project'), <VaultPath>[
        _p('a.md'),
        _p('b.md'),
        _p('c.md'),
      ]);
      expect(store.notesWithTag('project/plumo'), <VaultPath>[
        _p('b.md'),
        _p('c.md'),
      ]);
      expect(store.notesWithTag('proj'), <VaultPath>[_p('d.md')]);
      final Map<String, int> counts = <String, int>{
        for (final TagSummary t in store.tags()) t.key: t.noteCount,
      };
      expect(counts['project'], 3);
      expect(counts['project/plumo'], 2);
      expect(counts['proj'], 1);
    });

    test('nests below a supplementary or non-ASCII level', () {
      // SQLite counts characters and Dart UTF-16 units; the prefix match
      // must not mix the two.
      store.putAll(<IndexedNote>[
        _note('a.md', '#\u{1D49C}x/b'),
        _note('b.md', '#\u{1D49C}x'),
        _note('c.md', '#\u{1D49C}xy'),
        _note('d.md', '#\u{41F}/\u{1D49C}'),
      ]);
      expect(store.notesWithTag('\u{1D49C}x'), <VaultPath>[
        _p('a.md'),
        _p('b.md'),
      ]);
      expect(store.notesWithTag('\u{43F}'), <VaultPath>[_p('d.md')]);
    });

    test('forgets the tags of a removed or changed note', () {
      store.putAll(<IndexedNote>[_note('a.md', '#x'), _note('b.md', '#x')]);
      store.remove(_p('a.md'));
      expect(store.notesWithTag('x'), <VaultPath>[_p('b.md')]);
      store.putAll(<IndexedNote>[_note('b.md', '#y')]);
      expect(store.notesWithTag('x'), isEmpty);
      expect(store.tags().single.key, 'y');
    });

    test('an index built in another order dumps the same tags', () {
      final List<IndexedNote> notes = <IndexedNote>[
        _note('a.md', '---\ntags: [x]\n---\n#y #\u{1D49C}z'),
        _note('b.md', '#Y'),
      ];
      store.putAll(notes);
      final File other = File(p.join(dir.path, 'other.sqlite'));
      final SqliteIndexStore second = SqliteIndexStore.open(other);
      second.putAll(notes.reversed);
      expect(second.dump(), store.dump());
      expect(store.dump(), contains('[t, a.md, 0, x, x, 0, null, null]'));
      second.close();
    });
  });

  test('an index of schema version 2 is rebuilt', () {
    final Directory dir = Directory.systemTemp.createTempSync('plumo_tags_');
    final File file = File(p.join(dir.path, 'index.sqlite'));
    SqliteIndexStore.open(file).close();
    sqlite3.open(file.path)
      ..execute('PRAGMA user_version = 2')
      ..close();
    expect(() => SqliteIndexStore.open(file), throwsA(isA<IndexUnusable>()));
    SqliteIndexStore.deleteFiles(file);
    dir.deleteSync(recursive: true);
  });
}
