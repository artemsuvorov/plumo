import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/links/application/link_offer_store.dart';
import 'package:plumo/features/links/application/link_update_plan.dart';
import 'package:plumo/features/links/application/relocated_links.dart';
import 'package:plumo/features/links/data/file_link_offer_store.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

import '../../../support/vault_fakes.dart';

VaultPath _p(String path) => VaultPath.parse(path);

/// A vault whose moves can fail.
final class _Disk extends FakeVaultStorage {
  bool failMoves = false;

  @override
  Future<void> move(VaultPath from, VaultPath to) {
    if (failMoves) {
      throw StorageIoFailure(from, 'Access denied');
    }
    return super.move(from, to);
  }
}

/// A store whose saves can fail.
final class _Store implements LinkOfferStore {
  _Store(this._files);

  final FileLinkOfferStore _files;
  bool failSaves = false;

  @override
  Future<LoadedRelocations> load(String vault) => _files.load(vault);

  @override
  Future<void> save(String vault, List<PendingRelocation> pending) {
    if (failSaves) {
      throw const OfferSaveFailed('Disk full.');
    }
    return _files.save(vault, pending);
  }
}

/// Offers to update links after a rename or move survive the app closing,
/// and are recalculated from the files when the user acts on them.
void main() {
  late Directory temp;
  late _Disk disk;
  late _Store store;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('plumo_offer_restart');
    disk = _Disk()
      ..addFile('Plan.md', '# Plan\n')
      ..addFile('a.md', 'See [[Plan]].\n')
      ..addFile('b.md', 'nothing\n');
    store = _Store(FileLinkOfferStore(Directory(p.join(temp.path, 'offers'))));
  });

  tearDown(() => temp.deleteSync(recursive: true));

  /// The app, started (again) over the same files, journals, and offers.
  Future<NoteService> start() async {
    final NoteService notes = NoteService(
      SerializedVaultStorage(disk),
      linkJournals: FileLinkUpdateJournals(Directory(p.join(temp.path, 'j'))),
      vault: 'v1',
      linkOffers: store,
    );
    await notes.loadLinkOffers();
    await notes.linkOffersReady();
    return notes;
  }

  test('an offer is saved before the move, so closing the app at once does '
      'not lose it', () async {
    final NoteService first = await start();
    await first.rename(_p('Plan.md'), 'Roadmap');
    // Closed before the links were even counted: nothing awaited.

    final NoteService again = await start();
    final LinksToUpdate offer = again.linkOffers.single as LinksToUpdate;
    expect(offer.relocation.description, 'Rename "Plan" to "Roadmap"');
    expect(offer.links, 1);
  });

  test(
    'after a restart, Update links plans from the files as they are now',
    () async {
      final NoteService first = await start();
      await first.rename(_p('Plan.md'), 'Roadmap');
      await first.linkOffersReady();

      // While the app was closed, another program changed the notes.
      disk.files[_p('b.md')] = (await disk.readBytes(_p('a.md')));
      disk.addFile('c.md', '[[Plan#Top]] new\n');

      final NoteService again = await start();
      final LinksToUpdate offer = again.linkOffers.single as LinksToUpdate;
      expect(offer.notes, 3, reason: 'counted again at start');
      final LinkUpdatePlan plan = await again.planLinkUpdate(offer.relocation);
      expect(plan.notes.map((PlannedNote n) => '${n.path}'), <String>[
        'a.md',
        'b.md',
        'c.md',
      ]);
      await again.linkUpdates!.apply(plan);
      await again.dismissLinkOffer(offer);
      expect(disk.textOf('c.md'), '[[Roadmap#Top]] new\n');

      final NoteService third = await start();
      expect(third.linkOffers, isEmpty, reason: 'done is not offered again');
    },
  );

  test('Leave is remembered across a restart', () async {
    final NoteService first = await start();
    await first.rename(_p('Plan.md'), 'Roadmap');
    await first.linkOffersReady();
    await first.dismissLinkOffer(first.linkOffers.single);

    expect((await start()).linkOffers, isEmpty);
    expect(disk.textOf('a.md'), 'See [[Plan]].\n');
  });

  test('a move that breaks no link is forgotten once counted', () async {
    final NoteService first = await start();
    await first.rename(_p('b.md'), 'c');
    await first.linkOffersReady();
    expect(first.linkOffers, isEmpty);
    expect((await store.load('v1')).pending, isEmpty);
  });

  test('a move that fails leaves no offer', () async {
    final NoteService first = await start();
    disk.failMoves = true;
    await expectLater(
      first.rename(_p('Plan.md'), 'Roadmap'),
      throwsA(isA<StorageFailure>()),
    );
    expect((await store.load('v1')).pending, isEmpty);
    expect((await start()).linkOffers, isEmpty);
  });

  test('links follow a note renamed again before the first offer was '
      'decided', () async {
    final NoteService first = await start();
    await first.rename(_p('Plan.md'), 'Roadmap');
    await first.linkOffersReady();
    await first.rename(_p('Roadmap.md'), 'Goals');
    await first.linkOffersReady();

    final NoteService again = await start();
    // The first offer now leads [[Plan]] to Goals; the second has nothing:
    // no link led to Roadmap.
    final LinksToUpdate offer = again.linkOffers.single as LinksToUpdate;
    expect(offer.relocation.description, 'Rename "Plan" to "Roadmap"');
    await again.linkUpdates!.apply(
      await again.planLinkUpdate(offer.relocation),
    );
    expect(disk.textOf('a.md'), 'See [[Goals]].\n');
    await again.dismissLinkOffer(offer);
    expect(again.linkOffers, isEmpty);
    expect((await store.load('v1')).pending, isEmpty, reason: 'pruned');
  });

  test(
    'a moved note deleted since gets no links, and its offer goes',
    () async {
      final NoteService first = await start();
      await first.rename(_p('Plan.md'), 'Roadmap');
      await first.linkOffersReady();
      await first.delete(_p('Roadmap.md'));

      expect((await start()).linkOffers, isEmpty);
      expect(disk.textOf('a.md'), 'See [[Plan]].\n');
    },
  );

  test('a rename whose offer cannot be saved is not made', () async {
    final NoteService first = await start();
    store.failSaves = true;
    final int writes = disk.writeCount;

    await expectLater(
      first.rename(_p('Plan.md'), 'Roadmap'),
      throwsA(
        isA<NoteActionRejected>().having(
          (NoteActionRejected r) => r.message,
          'message',
          allOf(contains('Nothing was moved'), contains('Disk full')),
        ),
      ),
    );
    await first.linkOffersReady();

    expect(disk.files.containsKey(_p('Plan.md')), isTrue);
    expect(disk.files.containsKey(_p('Roadmap.md')), isFalse);
    expect(disk.writeCount, writes);
    expect(first.linkOffers, isEmpty, reason: 'no offer only in memory');

    // Once saving works again, the rename and its offer go through.
    store.failSaves = false;
    await first.rename(_p('Plan.md'), 'Roadmap');
    await first.linkOffersReady();
    expect((await store.load('v1')).pending, hasLength(1));
  });

  test('a folder move whose offer cannot be saved is not made', () async {
    disk.addFile('Work/x.md', '[[Plan]]\n');
    disk.addFile('Archive/keep.md', '');
    final NoteService first = await start();
    store.failSaves = true;

    await expectLater(
      first.move(_p('Work'), _p('Archive')),
      throwsA(isA<NoteActionRejected>()),
    );
    expect(disk.files.containsKey(_p('Work/x.md')), isTrue);
    expect(disk.files.containsKey(_p('Archive/Work/x.md')), isFalse);
  });

  test('saved offers that cannot be read are shown and kept aside', () async {
    final File saved = File(p.join(temp.path, 'offers', 'v1.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync('{"format":1,"pending":[{"id":');

    final NoteService notes = await start();

    final LinksNotChecked offer = notes.linkOffers.single as LinksNotChecked;
    expect(offer.reason, contains('could not be read'));
    expect(saved.existsSync(), isFalse);
    final List<File> aside = <File>[
      for (final FileSystemEntity e in Directory(
        p.join(temp.path, 'offers'),
      ).listSync())
        if (e is File) e,
    ];
    expect(aside.single.readAsStringSync(), '{"format":1,"pending":[{"id":');
    await notes.dismissLinkOffer(offer);
    expect(notes.linkOffers, isEmpty);
    expect(aside.single.existsSync(), isTrue, reason: 'never deleted');
  });
}
