import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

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
import 'package:plumo/features/vaults/domain/vault_storage.dart';

import '../../../support/vault_fakes.dart';

VaultPath _p(String path) => VaultPath.parse(path);

/// The index's view of the files: its reads wait while [paused] is set,
/// so a test can hold the index behind the files at a chosen point.
final class _PausableReads implements VaultStorage {
  _PausableReads(this._inner);

  final VaultStorage _inner;
  Completer<void>? paused;

  Future<void> _wait() async {
    final Completer<void>? gate = paused;
    if (gate != null) {
      await gate.future;
    }
  }

  @override
  Future<void> checkAccess() => _inner.checkAccess();

  @override
  Future<List<VaultEntry>> list(VaultPath directory) async {
    await _wait();
    return _inner.list(directory);
  }

  @override
  Future<VaultEntry?> stat(VaultPath path) async {
    await _wait();
    return _inner.stat(path);
  }

  @override
  Future<Uint8List> readBytes(VaultPath file) async {
    await _wait();
    return _inner.readBytes(file);
  }

  @override
  Future<String> readText(VaultPath file) async {
    await _wait();
    return _inner.readText(file);
  }

  @override
  Future<void> writeBytes(VaultPath f, List<int> b, {bool overwrite = true}) =>
      throw UnsupportedError('the index only reads');

  @override
  Future<void> writeText(VaultPath f, String t, {bool overwrite = true}) =>
      throw UnsupportedError('the index only reads');

  @override
  Future<void> createDirectory(VaultPath d) =>
      throw UnsupportedError('the index only reads');

  @override
  Future<void> move(VaultPath from, VaultPath to) =>
      throw UnsupportedError('the index only reads');

  @override
  Future<void> delete(VaultPath path, {bool recursive = false}) =>
      throw UnsupportedError('the index only reads');
}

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
    final _PausableReads indexReads = _PausableReads(storage);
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
