import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/links/application/link_update_plan.dart';
import 'package:plumo/features/links/application/relocated_links.dart';
import 'package:plumo/features/links/application/vault_scanner.dart';
import 'package:plumo/features/links/data/file_link_offer_store.dart';
import 'package:plumo/features/links/domain/link_update.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/links/data/isolate_vault_scanner.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../../support/vault_fakes.dart';

VaultPath _p(String path) => VaultPath.parse(path);

/// A scanner whose first listing waits for [release], so a test can act
/// while a rename holds the write queue for its snapshot.
final class _HeldScanner implements VaultScanner {
  _HeldScanner(this._inner);

  final VaultScanner _inner;
  final Completer<void> entered = Completer<void>();
  final Completer<void> release = Completer<void>();
  bool _held = false;

  @override
  Future<List<VaultPath>> listNotes() async {
    if (!_held) {
      _held = true;
      entered.complete();
      await release.future;
    }
    return _inner.listNotes();
  }

  @override
  Future<List<Object?>> planNotes(
    List<VaultPath> notes,
    NewTargetOf newTargetOf,
  ) => _inner.planNotes(notes, newTargetOf);
}

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('plumo_snapshot'));
  tearDown(() => temp.deleteSync(recursive: true));

  test('app writes during the snapshot wait for the move, are not in the '
      'snapshot, and are planned afterwards', () async {
    final FakeVaultStorage disk = FakeVaultStorage()
      ..addFile('Plan.md', '# Plan\n')
      ..addFile('a.md', 'old\n');
    final SerializedVaultStorage storage = SerializedVaultStorage(disk);
    final _HeldScanner scanner = _HeldScanner(InProcessVaultScanner(storage));
    final FileLinkOfferStore offers = FileLinkOfferStore(
      Directory(p.join(temp.path, 'offers')),
    );
    final NoteService notes = NoteService(
      storage,
      linkJournals: FileLinkUpdateJournals(Directory(p.join(temp.path, 'j'))),
      vault: 'v1',
      linkOffers: offers,
      linkScanner: scanner,
    );
    final NoteLease lease = await notes.acquire(_p('a.md'));

    final Future<VaultPath> renaming = notes.rename(_p('Plan.md'), 'Roadmap');
    await scanner.entered.future;

    // While the snapshot is taken, the app writes: a new note through the
    // storage, and an open note's save. Both link to the old name.
    final Future<void> creating = storage.writeBytes(
      _p('c.md'),
      utf8.encode('[[Plan]] new\n'),
      overwrite: false,
    );
    lease.document.edit('[[Plan|edited]]\n');
    final Future<bool> saving = lease.document.flush();
    for (int i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(disk.files.containsKey(_p('c.md')), isFalse, reason: 'waits');
    expect(disk.textOf('a.md'), 'old\n', reason: 'waits');
    expect(disk.files.containsKey(_p('Plan.md')), isTrue);

    scanner.release.complete();
    expect(await renaming, _p('Roadmap.md'));
    await creating;
    expect(await saving, isTrue);
    await notes.linkOffersReady();

    // The snapshot is the vault exactly as it was before the move.
    final Relocation saved = (await offers.load('v1'))
        .pending
        .single
        .relocation;
    expect(saved.notesBefore.toSet(), <VaultPath>{_p('Plan.md'), _p('a.md')});

    // Both writes happened after the move, and planning sees them.
    final LinksToUpdate offer = notes.linkOffers.single as LinksToUpdate;
    expect(offer.notes, 2);
    final LinkUpdatePlan plan = await notes.planLinkUpdate(offer.relocation);
    await notes.linkUpdates!.apply(plan);
    expect(disk.textOf('a.md'), '[[Roadmap|edited]]\n');
    expect(disk.textOf('c.md'), '[[Roadmap]] new\n');
    await lease.release();
  });

  test('the isolate scanner gives what the in-process one gives', () async {
    final Directory root = Directory(p.join(temp.path, 'vault'))..createSync();
    void write(String path, List<int> bytes) => File(p.join(root.path, path))
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    write('Plan.md', utf8.encode('# Plan\n'));
    write('a.md', utf8.encode('\uFEFF[[Plan]] and [[Plan#H|h]]\r\n'));
    write('Sub/b.md', utf8.encode('`[[Plan]]` [[Plan.md]]'));
    write('bad.md', <int>[0x5B, 0x5B, 0xFF, 0x5D, 0x5D]);
    write('.hidden/c.md', utf8.encode('[[Plan]]'));
    write('notes.txt', utf8.encode('[[Plan]]'));

    final VaultScanner isolate = IsolateVaultScanner(root.path);
    final VaultScanner local = InProcessVaultScanner(
      LocalVaultStorage(root.path),
    );
    final List<VaultPath> listed = (await isolate.listNotes())
      ..sort((VaultPath a, VaultPath b) => '$a'.compareTo('$b'));
    final List<VaultPath> expected = (await local.listNotes())
      ..sort((VaultPath a, VaultPath b) => '$a'.compareTo('$b'));
    expect(listed, expected);
    expect(listed.map((VaultPath v) => '$v'), <String>[
      'Plan.md',
      'Sub/b.md',
      'a.md',
      'bad.md',
    ]);

    final Relocation r = Relocation(
      from: _p('Plan.md'),
      to: _p('Roadmap.md'),
      notesBefore: listed,
    );
    String describe(Object? result) => switch (result) {
      final PlannedNote n =>
        '${n.path}: ${n.changes.map((LinkChange c) => '$c').join(', ')} '
            '${n.entry.updatedHash}',
      final ExcludedNote x => '${x.path}: ${x.reason}',
      _ => '-',
    };
    final List<VaultPath> now = r.notesAfter;
    expect(
      (await isolate.planNotes(now, relocatedTargets(r))).map(describe),
      (await local.planNotes(now, relocatedTargets(r))).map(describe),
    );
    expect(
      (await isolate.planNotes(now, relocatedTargets(r))).map(describe),
      contains('bad.md: It is not UTF-8 text.'),
    );
  });
}
