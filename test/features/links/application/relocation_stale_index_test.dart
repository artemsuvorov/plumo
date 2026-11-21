import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/index/application/in_process_vault_index.dart';
import 'package:plumo/features/index/application/vault_indexer.dart';
import 'package:plumo/features/index/data/sqlite_index_store.dart';
import 'package:plumo/features/index/domain/backlink.dart';
import 'package:plumo/features/links/application/relocated_links.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/search/application/note_catalog.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../../support/pausable_reads.dart';
import '../../../support/vault_fakes.dart';

VaultPath _p(String path) => VaultPath.parse(path);

/// A link saved while the index is behind is still found when its target
/// is renamed: relocation planning never relies on the index.
void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('plumo_stale'));
  tearDown(() => temp.deleteSync(recursive: true));

  test('a link saved but not yet indexed is updated when its target is '
      'renamed', () async {
    final FakeVaultStorage disk = FakeVaultStorage()
      ..addFile('Plan.md', '# Plan\n')
      ..addFile('a.md', 'no links yet\n');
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
    final NoteService notes = NoteService(
      storage,
      catalog: index,
      linkJournals: FileLinkUpdateJournals(Directory(p.join(temp.path, 'j'))),
      vault: 'v1',
    );

    // The index is now held behind: the save below reaches the file, not
    // the index, which still answers from what it has.
    indexReads.paused = Completer<void>();
    final NoteLease lease = await notes.acquire(_p('a.md'));
    lease.document.edit('See [[Plan]].\n');
    expect(await lease.document.flush(), isTrue);
    await lease.release();
    expect(disk.textOf('a.md'), 'See [[Plan]].\n');
    final List<Backlink>? indexed = await index.backlinks(_p('Plan.md'));
    expect(indexed, isEmpty, reason: 'the index has not seen the link');

    await notes.rename(_p('Plan.md'), 'Roadmap');
    await notes.linkOffersReady();

    final LinksToUpdate offer = notes.linkOffers.single as LinksToUpdate;
    expect(offer.links, 1);
    expect(offer.notes, 1);
    await notes.linkUpdates!.apply(
      await notes.planLinkUpdate(offer.relocation),
    );
    expect(disk.textOf('a.md'), 'See [[Roadmap]].\n');
  });
}
