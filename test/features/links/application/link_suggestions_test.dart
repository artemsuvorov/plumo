import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/index/application/in_process_vault_index.dart';
import 'package:plumo/features/index/application/vault_indexer.dart';
import 'package:plumo/features/index/data/sqlite_index_store.dart';
import 'package:plumo/features/links/application/link_suggestions.dart';
import 'package:plumo/features/links/application/relocated_links.dart';
import 'package:plumo/features/links/application/vault_scanner.dart';
import 'package:plumo/features/links/domain/link_resolution.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/search/application/note_catalog.dart';
import 'package:plumo/features/search/domain/title_search.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../../support/pausable_reads.dart';
import '../../../support/vault_fakes.dart';

VaultPath _p(String path) => VaultPath.parse(path);

void main() {
  group('the inserted target is decided from the files', () {
    late FakeVaultStorage disk;
    late VaultScanner scanner;

    setUp(() {
      disk = FakeVaultStorage()
        ..addFile('A/Plan.md', '')
        ..addFile('B/Roadmap.md', '')
        ..addFile('Notes.md', '');
      scanner = InProcessVaultScanner(SerializedVaultStorage(disk));
    });

    test('the bare title when it is unique', () async {
      expect(
        await revalidatedLinkTarget(
          scanner,
          _p('A/Plan.md'),
          from: _p('Notes.md'),
        ),
        'Plan',
      );
    });

    test('the shortest unique path when the title is taken', () async {
      disk.addFile('C/Plan.md', '');
      expect(
        await revalidatedLinkTarget(
          scanner,
          _p('A/Plan.md'),
          from: _p('Notes.md'),
        ),
        'A/Plan',
      );
    });

    test('nothing when the chosen note is gone', () async {
      disk.files.remove(_p('A/Plan.md'));
      expect(
        await revalidatedLinkTarget(
          scanner,
          _p('A/Plan.md'),
          from: _p('Notes.md'),
        ),
        isNull,
      );
    });

    test('nothing when not even the full path is unique', () async {
      disk.addFile('A/plan.md', '');
      expect(
        await revalidatedLinkTarget(
          scanner,
          _p('A/Plan.md'),
          from: _p('Notes.md'),
        ),
        isNull,
      );
    });
  });

  test('suggestions are ranked titles, at most a few', () {
    final List<VaultPath> notes = <VaultPath>[
      for (int i = 0; i < 20; i++) _p('Plan $i.md'),
      _p('Plan.md'),
    ];
    final List<TitleMatch> found = linkSuggestions(notes, 'plan');
    expect(found, hasLength(linkSuggestionLimit));
    expect(found.first.note, _p('Plan.md'));
  });

  group('with the index behind the files', () {
    late Directory temp;

    setUp(() => temp = Directory.systemTemp.createTempSync('plumo_suggest'));
    tearDown(() => temp.deleteSync(recursive: true));

    test('a duplicate title on disk that the index has not seen yet still '
        'gives a link that leads to the chosen note alone', () async {
      final FakeVaultStorage disk = FakeVaultStorage()
        ..addFile('Work/Plan.md', '# Plan\n')
        ..addFile('Notes.md', '');
      final SerializedVaultStorage storage = SerializedVaultStorage(disk);
      final PausableReads indexReads = PausableReads(storage);
      final File db = File(p.join(temp.path, 'index.sqlite'));
      final InProcessVaultIndex index = InProcessVaultIndex(
        VaultIndexer(
          storage: indexReads,
          openStore: () => SqliteIndexStore.open(db),
          deleteStore: () => SqliteIndexStore.deleteFiles(db),
          isCorruption: isCorruption,
          retryDelay: Duration.zero,
        ),
        fallback: WalkingNoteCatalog(storage),
      );
      storage.changes.listen(index.notify);
      await index.indexer.open();
      await index.idle();
      addTearDown(() async {
        if (!(indexReads.paused?.isCompleted ?? true)) {
          indexReads.paused!.complete();
        }
        await index.close();
      });
      final NoteService notes = NoteService(storage, catalog: index);

      // Another Plan reaches the disk; the index is held behind.
      indexReads.paused = Completer<void>();
      await storage.createDirectory(_p('Archive'));
      await storage.writeBytes(
        _p('Archive/Plan.md'),
        utf8.encode('# Old plan\n'),
        overwrite: false,
      );
      final List<VaultPath> indexed = await notes.catalog.notes();
      expect(indexed, isNot(contains(_p('Archive/Plan.md'))));

      // The suggestion list comes from the index: one Plan.
      final List<TitleMatch> shown = linkSuggestions(indexed, 'pla');
      expect(shown.map((TitleMatch m) => '${m.note}'), <String>[
        'Work/Plan.md',
      ]);

      // The link written for it is checked against the files: two Plans,
      // so the bare title would be ambiguous.
      final String? target = await notes.linkTargetFor(
        shown.single.note,
        from: _p('Notes.md'),
      );
      expect(target, 'Work/Plan');
      // From the index alone it would have been the bare title, which the
      // files make ambiguous.
      expect(
        newLinkTarget(
          shown.single.note,
          from: _p('Notes.md'),
          resolver: NoteLinkResolver(indexed),
        ),
        'Plan',
      );
      final NoteLinkResolver now = NoteLinkResolver(await listNotes(storage));
      final LinkResolution resolved = now.resolve(
        target!,
        from: _p('Notes.md'),
      );
      expect(resolved, isA<ResolvedLink>());
      expect((resolved as ResolvedLink).note, _p('Work/Plan.md'));
    });
  });
}
