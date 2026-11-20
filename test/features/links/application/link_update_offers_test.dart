import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/links/application/link_update_plan.dart';
import 'package:plumo/features/links/application/link_updater.dart';
import 'package:plumo/features/links/application/relocated_links.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/links/domain/link_update.dart';
import 'package:plumo/features/notes/application/note_document.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/search/application/note_catalog.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

import '../../../support/vault_fakes.dart';

VaultPath _p(String path) => VaultPath.parse(path);

final class _Crash implements Exception {}

/// A vault whose writes can fail for one note.
final class _Disk extends FakeVaultStorage {
  VaultPath? failWritesOf;

  @override
  Future<void> writeBytes(
    VaultPath file,
    List<int> bytes, {
    bool overwrite = true,
  }) {
    if (file == failWritesOf) {
      throw StorageIoFailure(file, 'Disk full');
    }
    return super.writeBytes(file, bytes, overwrite: overwrite);
  }
}

final class _BrokenCatalog implements NoteCatalog {
  @override
  Future<List<VaultPath>> notes() async =>
      throw const VaultUnavailable('drive removed');
}

/// Renames and moves through the note service, as the app makes them, and
/// the link updates they offer (ADR-011, section 8; ADR-013).
void main() {
  late Directory temp;
  late _Disk disk;
  late NoteService notes;
  late List<VaultPath> askedForSources;

  NoteService service({
    Future<Iterable<VaultPath>?> Function(VaultPath note)? sources,
    NoteCatalog? catalog,
  }) => NoteService(
    SerializedVaultStorage(disk),
    catalog: catalog,
    linkJournals: FileLinkUpdateJournals(temp),
    vault: 'v1',
    linkSources: sources,
  );

  setUp(() {
    temp = Directory.systemTemp.createTempSync('plumo_offers');
    askedForSources = <VaultPath>[];
    disk = _Disk()
      ..addFile('Work/Plan.md', '# Plan\n')
      ..addFile('a.md', 'See [[Plan]] and [[Work/Plan#Goals|goals]].\n')
      ..addFile('b.md', '[[Plan|the plan]]\r\n')
      ..addFile('c.md', 'Nothing here, `[[Plan]]` is code.\n');
    notes = service();
  });

  tearDown(() => temp.deleteSync(recursive: true));

  Future<LinksToUpdate> offerAfter(Future<VaultPath> move) async {
    await move;
    await notes.linkOffersReady();
    return notes.linkOffers.single as LinksToUpdate;
  }

  test('a rename offers to update the links it broke, and writes none of '
      'them until asked', () async {
    final LinksToUpdate offer = await offerAfter(
      notes.rename(_p('Work/Plan.md'), 'Roadmap'),
    );

    expect(offer.relocation.description, 'Rename "Plan" to "Roadmap"');
    expect(offer.links, 3);
    expect(offer.notes, 2);
    expect(offer.leftOut, 0);
    expect(
      disk.textOf('a.md'),
      'See [[Plan]] and [[Work/Plan#Goals|goals]].\n',
    );

    final LinkUpdatePlan plan = await notes.planLinkUpdate(offer.relocation);
    final LinkUpdateReport report = await notes.linkUpdates!.apply(plan);

    expect(report.failed, isEmpty);
    expect(
      disk.textOf('a.md'),
      'See [[Roadmap]] and [[Roadmap#Goals|goals]].\n',
    );
    expect(disk.textOf('b.md'), '[[Roadmap|the plan]]\r\n');
    expect(disk.textOf('c.md'), 'Nothing here, `[[Plan]]` is code.\n');
    final PendingLinkUpdate kept = (await notes.linkUpdates!.review()).single;
    expect(kept.journal!.status, JournalStatus.applied);
    expect(kept.journal!.description, 'Rename "Plan" to "Roadmap"');
  });

  test('Leave changes nothing', () async {
    final LinksToUpdate offer = await offerAfter(
      notes.rename(_p('Work/Plan.md'), 'Roadmap'),
    );
    final int writes = disk.writeCount;

    notes.dismissLinkOffer(offer);

    expect(notes.linkOffers, isEmpty);
    expect(disk.writeCount, writes);
    expect(disk.textOf('b.md'), '[[Plan|the plan]]\r\n');
    expect(await notes.linkUpdates!.review(), isEmpty);
  });

  test('a move that breaks no link offers nothing', () async {
    await notes.createFolder(VaultPath.root, 'Archive');
    // [[Plan]] still finds the only Plan; only a.md's path link breaks.
    final LinksToUpdate offer = await offerAfter(
      notes.move(_p('Work/Plan.md'), _p('Archive')),
    );
    expect(offer.links, 1);
    notes.dismissLinkOffer(offer);

    disk.addFile('lonely.md', 'no links\n');
    await notes.move(_p('lonely.md'), _p('Archive'));
    await notes.linkOffersReady();
    expect(notes.linkOffers, isEmpty);
  });

  test('a folder rename offers the path links into it', () async {
    final LinksToUpdate offer = await offerAfter(
      notes.rename(_p('Work'), 'Projects'),
    );
    expect(offer.relocation.description, 'Rename "Work" to "Projects"');
    expect(offer.links, 1);
    await notes.linkUpdates!.apply(
      await notes.planLinkUpdate(offer.relocation),
    );
    expect(disk.textOf('a.md'), 'See [[Plan]] and [[Plan#Goals|goals]].\n');
  });

  test('the index\'s sources are the notes looked at', () async {
    notes = service(
      sources: (VaultPath note) async {
        askedForSources.add(note);
        return <VaultPath>[_p('b.md')];
      },
    );
    final LinksToUpdate offer = await offerAfter(
      notes.rename(_p('Work/Plan.md'), 'Roadmap'),
    );

    expect(askedForSources, <VaultPath>[_p('Work/Plan.md')]);
    expect(offer.notes, 1, reason: 'a.md was not among the sources');
  });

  test('while the index cannot answer, every note is looked at', () async {
    notes = service(sources: (VaultPath note) async => null);
    final LinksToUpdate offer = await offerAfter(
      notes.rename(_p('Work/Plan.md'), 'Roadmap'),
    );
    expect(offer.notes, 2);
  });

  test('links that cannot be checked are reported, and the rename still '
      'happens', () async {
    notes = service(catalog: _BrokenCatalog());
    await notes.rename(_p('Work/Plan.md'), 'Roadmap');
    await notes.linkOffersReady();

    final LinksNotChecked offer = notes.linkOffers.single as LinksNotChecked;
    expect(offer.reason, contains('missing or cannot be read'));
    expect(disk.files.containsKey(_p('Work/Roadmap.md')), isTrue);
  });

  group('open notes', () {
    test(
      'unsaved edits are saved and planned, and the note shows the update',
      () async {
        final NoteLease lease = await notes.acquire(_p('b.md'));
        final NoteDocument b = lease.document;
        b.edit('[[Plan|the plan]] and [[Plan]]\r\n');

        final LinksToUpdate offer = await offerAfter(
          notes.rename(_p('Work/Plan.md'), 'Roadmap'),
        );
        expect(offer.links, 4, reason: 'the unsaved link counts too');
        await notes.linkUpdates!.apply(
          await notes.planLinkUpdate(offer.relocation),
        );

        expect(disk.textOf('b.md'), '[[Roadmap|the plan]] and [[Roadmap]]\r\n');
        expect(
          b.text,
          '[[Roadmap|the plan]] and [[Roadmap]]\r\n'.replaceAll('\r\n', '\n'),
        );
        expect(b.hasUnsavedChanges, isFalse);
        await lease.release();
      },
    );

    test('a note waiting for a Keep mine or Load from disk choice is left out '
        'and reported', () async {
      final NoteLease lease = await notes.acquire(_p('b.md'));
      final NoteDocument b = lease.document;
      b.edit('[[Plan]] mine\n');
      disk.files[_p('b.md')] = (await disk.readBytes(_p('a.md')));
      await b.flush();
      expect(b.state, SaveState.changedOnDisk);

      final LinksToUpdate offer = await offerAfter(
        notes.rename(_p('Work/Plan.md'), 'Roadmap'),
      );
      final LinkUpdatePlan plan = await notes.planLinkUpdate(offer.relocation);
      expect(
        plan.excluded.map((ExcludedNote x) => '${x.path}: ${x.reason}'),
        <String>['b.md: It is open with changes that are not saved.'],
      );
      final LinkUpdateReport report = await notes.linkUpdates!.apply(plan);
      expect(report.journal.excluded.single.path, _p('b.md'));
      expect(b.text, '[[Plan]] mine\n', reason: 'the editor keeps its text');
      await lease.release(discard: true);
    });
  });

  test(
    'a note that cannot be written is reported; the others are updated',
    () async {
      final LinksToUpdate offer = await offerAfter(
        notes.rename(_p('Work/Plan.md'), 'Roadmap'),
      );
      disk.failWritesOf = _p('a.md');

      final LinkUpdateReport report = await notes.linkUpdates!.apply(
        await notes.planLinkUpdate(offer.relocation),
      );

      expect(report.failed.single.path, _p('a.md'));
      expect(report.failed.single.outcome, NoteOutcome.writeFailed);
      expect(disk.textOf('b.md'), '[[Roadmap|the plan]]\r\n');
      disk.failWritesOf = null;
      final String id = report.journal.id;
      await notes.linkUpdates!.finish(id);
      expect(
        disk.textOf('a.md'),
        'See [[Roadmap]] and [[Roadmap#Goals|goals]].\n',
      );
    },
  );

  test('an update interrupted after a rename is recovered, and blocks the '
      'next until decided', () async {
    final LinksToUpdate offer = await offerAfter(
      notes.rename(_p('Work/Plan.md'), 'Roadmap'),
    );
    final LinkUpdater original = notes.linkUpdates!;
    notes.linkUpdates = LinkUpdater(
      storage: SerializedVaultStorage(disk),
      journals: FileLinkUpdateJournals(temp),
      vault: 'v1',
      checkpoint: (String step) async {
        if (step == 'note:b.md') {
          throw _Crash();
        }
      },
    );
    final LinkUpdatePlan plan = await notes.planLinkUpdate(offer.relocation);
    await expectLater(notes.linkUpdates!.apply(plan), throwsA(isA<_Crash>()));
    notes.linkUpdates = original;

    // Another rename now: its offer comes, but applying waits for a
    // decision on the interrupted one.
    final LinksToUpdate next = await () async {
      await notes.rename(_p('Work/Roadmap.md'), 'Goals');
      await notes.linkOffersReady();
      return notes.linkOffers.last as LinksToUpdate;
    }();
    await expectLater(
      notes.linkUpdates!.apply(await notes.planLinkUpdate(next.relocation)),
      throwsA(isA<LinkUpdateRefused>()),
    );

    final PendingLinkUpdate interrupted =
        (await notes.linkUpdates!.review()).single;
    expect(interrupted.awaitsDecision, isTrue);
    await notes.linkUpdates!.undo(interrupted.stored.id);
    expect(
      disk.textOf('a.md'),
      'See [[Plan]] and [[Work/Plan#Goals|goals]].\n',
    );
    expect(disk.textOf('b.md'), '[[Plan|the plan]]\r\n');
  });
}
