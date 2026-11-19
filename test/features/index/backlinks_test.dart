import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/index/application/vault_indexer.dart';
import 'package:plumo/features/index/data/sqlite_index_store.dart';
import 'package:plumo/features/index/domain/backlink.dart';
import 'package:plumo/features/links/domain/link_context.dart';
import 'package:plumo/features/links/domain/link_resolution.dart';
import 'package:plumo/features/markdown/data/markdown_package_parser.dart';
import 'package:plumo/features/markdown/domain/markdown_document.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/search/application/note_catalog.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

import '../../support/links_vault.dart';
import '../../support/vault_fakes.dart';

VaultPath _p(String path) => VaultPath.parse(path);

/// A backlink as tests compare it: source, link number, other meanings.
String _key(Backlink b) =>
    '${b.source}#${b.position}${b.ambiguous ? ' also ${b.alsoMeans}' : ''}';

void main() {
  late Directory dir;
  int stores = 0;

  setUp(() => dir = Directory.systemTemp.createTempSync('plumo_backlinks_'));
  tearDown(() => dir.deleteSync(recursive: true));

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

  /// Backlinks computed the slow way: every link of every note resolved
  /// with NoteLinkResolver.
  Future<Map<VaultPath, List<String>>> bruteForce(
    VaultStorage storage,
    String Function(VaultPath) textOf,
  ) async {
    final List<VaultPath> notes = await listNotes(storage);
    final NoteLinkResolver resolver = NoteLinkResolver(notes);
    final Map<VaultPath, List<String>> out = <VaultPath, List<String>>{
      for (final VaultPath n in notes) n: <String>[],
    };
    for (final VaultPath source
        in notes..sort((a, b) => '$a'.compareTo('$b'))) {
      final List<WikiLinkInline> links = wikiLinksOf(
        parseMarkdown(textOf(source)),
      );
      for (final (int i, WikiLinkInline link) in links.indexed) {
        if (link.parts.target.trim().isEmpty) {
          continue; // [[#Heading]]: within the note, not a backlink
        }
        switch (resolver.resolve(link.parts.target, from: source)) {
          case ResolvedLink(:final VaultPath note):
            out[note]!.add('$source#$i');
          case AmbiguousLink(:final List<VaultPath> candidates):
            for (final VaultPath c in candidates) {
              out[c]!.add(
                '$source#$i also ${<VaultPath>[for (final x in candidates)
                  if (x != c) x]}',
              );
            }
          case UnresolvedLink() || InvalidLink():
            break;
        }
      }
    }
    return out;
  }

  test('every note of links_vault: equal to resolving every link', () async {
    final LocalVaultStorage storage = LocalVaultStorage(linksVaultPath);
    final VaultIndexer indexer = indexerOver(storage);
    await indexer.open();

    final Map<VaultPath, List<String>> expected = await bruteForce(
      storage,
      (VaultPath n) => linksVaultNote('$n'),
    );
    int total = 0;
    for (final MapEntry<VaultPath, List<String>> e in expected.entries) {
      expect(indexer.backlinks(e.key)!.map(_key), e.value, reason: '${e.key}');
      total += e.value.length;
    }
    expect(total, greaterThan(10));
    // Spot checks of what the user sees.
    expect(
      indexer.backlinks(_p('Work/Plan.md'))!.map(_key),
      containsAll(<String>[
        'Home.md#0 also [Personal/Plan.md]',
        'Home.md#1',
        'Work/Sub/Deep.md#0 also [Personal/Plan.md]',
        'Work/Sub/Deep.md#1',
      ]),
    );
    final Backlink back = indexer
        .backlinks(_p('Home.md'))!
        .firstWhere((Backlink b) => b.source == _p('Ideas.md'));
    expect(back.context.substring(back.contextStart, back.contextEnd), 'Home');
    expect(back.context, startsWith('Back home: Home.'));
    await indexer.close();
  });

  group('backlinks follow every change', () {
    late FakeVaultStorage disk;
    late SerializedVaultStorage app;
    late NoteService notes;
    late VaultIndexer indexer;

    setUp(() async {
      disk = FakeVaultStorage()
        ..addFile('Target.md', '# Target')
        ..addFile('Source.md', 'See [[target]] and [[Work/Other]].')
        ..addFile('Work/Other.md', 'other');
      app = SerializedVaultStorage(disk);
      notes = NoteService(app);
      indexer = indexerOver(disk);
      app.changes.listen(indexer.notify);
      await indexer.open();
    });

    tearDown(() => indexer.close());

    Future<List<String>> backlinksOf(String note) async {
      await indexer.idle();
      return indexer.backlinks(_p(note))!.map(_key).toList();
    }

    Future<void> expectBruteForce() async {
      await indexer.idle();
      final Map<VaultPath, List<String>> expected = await bruteForce(
        disk,
        (VaultPath n) => disk.textOf('$n')!,
      );
      for (final MapEntry<VaultPath, List<String>> e in expected.entries) {
        expect(
          indexer.backlinks(e.key)!.map(_key),
          e.value,
          reason: '${e.key}',
        );
      }
    }

    test('create, edit, rename, move, and delete', () async {
      expect(await backlinksOf('Target.md'), <String>['Source.md#0']);

      // A new note linking to the target.
      await notes.createNote(VaultPath.root, 'Fresh');
      await app.writeText(_p('Fresh.md'), '[[Target|the target]] again');
      expect(await backlinksOf('Target.md'), <String>[
        'Fresh.md#0',
        'Source.md#0',
      ]);

      // An edit that removes the link.
      await app.writeText(_p('Source.md'), 'No link now. [[Work/Other]]');
      expect(await backlinksOf('Target.md'), <String>['Fresh.md#0']);

      // A move keeps a bare-title link; a path link follows the path.
      await notes.createFolder(VaultPath.root, 'Archive');
      await notes.move(_p('Target.md'), _p('Archive'));
      expect(await backlinksOf('Archive/Target.md'), <String>['Fresh.md#0']);
      await notes.move(_p('Work/Other.md'), _p('Archive'));
      expect(await backlinksOf('Archive/Other.md'), isEmpty);

      // A rename breaks the title link; a note taking the old name gets it.
      await notes.rename(_p('Archive/Target.md'), 'Renamed');
      expect(await backlinksOf('Archive/Renamed.md'), isEmpty);
      await notes.createNote(VaultPath.root, 'Target');
      expect(await backlinksOf('Target.md'), <String>['Fresh.md#0']);

      // Deleting the source removes its backlinks.
      await notes.delete(_p('Fresh.md'));
      expect(await backlinksOf('Target.md'), isEmpty);
      await expectBruteForce();
    });

    test(
      'a second note of the same title makes links ambiguous, both ways',
      () async {
        await notes.createFolder(VaultPath.root, 'Copy');
        await notes.createNote(_p('Copy'), 'Target');
        expect(await backlinksOf('Target.md'), <String>[
          'Source.md#0 also [Copy/Target.md]',
        ]);
        expect(await backlinksOf('Copy/Target.md'), <String>[
          'Source.md#0 also [Target.md]',
        ]);

        await notes.delete(_p('Copy/Target.md'));
        expect(await backlinksOf('Target.md'), <String>['Source.md#0']);
        await expectBruteForce();
      },
    );

    test('names in another Unicode form or case', () async {
      disk.addFile('Cafe\u0301.md', 'x');
      await app.writeText(_p('Menu.md'), 'Lunch at [[CAF\u00C9]].');
      await indexer.reconcile(full: true);
      expect(await backlinksOf('Cafe\u0301.md'), <String>['Menu.md#0']);
    });

    test('a heading link within a note is not a backlink', () async {
      await app.writeText(
        _p('Target.md'),
        '# Target\n\n[[#Target]] [[Target]]',
      );
      expect(await backlinksOf('Target.md'), <String>[
        'Source.md#0',
        'Target.md#1',
      ]);
    });

    test('no answer while the index cannot be trusted', () async {
      final VaultIndexer fresh = indexerOver(disk);
      expect(fresh.backlinks(_p('Target.md')), isNull, reason: 'not opened');
      await fresh.close();
    });
  });

  group('link context', () {
    List<String> contexts(String markdown) => <String>[
      for (final LinkContext c in linkContextsOf(parseMarkdown(markdown))) '$c',
    ];

    test('the plain text of the block, the link marked', () {
      expect(
        contexts(
          '# Head [[A]]\n\nSee **[[b|B]]** and `x` [[c#h]].\n\n'
          '| col |\n| --- |\n| [[d]] cell |',
        ),
        <String>[
          'Head [A]',
          // Two links in one paragraph: one context each.
          'See [B] and x c#h.',
          'See B and x [c#h].',
          '[d] cell',
        ],
      );
    });

    test('long blocks are shortened around the link', () {
      final String words = List<String>.filled(60, 'word').join(' ');
      final List<LinkContext> c = linkContextsOf(
        parseMarkdown('$words [[Target]] $words'),
      );
      expect(c.single.text.length, lessThan(200));
      expect(c.single.text, startsWith('\u2026'));
      expect(c.single.text, endsWith('\u2026'));
      expect(c.single.text.substring(c.single.start, c.single.end), 'Target');
    });
  });
}
