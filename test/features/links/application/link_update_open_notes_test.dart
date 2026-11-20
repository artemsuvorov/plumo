import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/links/application/link_update_plan.dart';
import 'package:plumo/features/links/application/link_updater.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/links/domain/link_update.dart';
import 'package:plumo/features/markdown/domain/wiki_link_locator.dart';
import 'package:plumo/features/notes/application/note_document.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

import '../../../support/vault_fakes.dart';

String? _rename(VaultPath note, LocatedWikiLink link) =>
    link.parts.target == 'Plan' ? 'Roadmap' : null;

/// A link update through the note service, with notes open in the app.
void main() {
  late Directory temp;
  late FakeVaultStorage disk;
  late NoteService notes;
  late LinkUpdater updater;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('plumo_open_notes');
    disk = FakeVaultStorage()
      ..addFile('a.md', '[[Plan]] a\n')
      ..addFile('b.md', '[[Plan]] b\n');
    notes = NoteService(
      SerializedVaultStorage(disk),
      linkJournals: FileLinkUpdateJournals(temp),
      vault: 'v1',
    );
    updater = notes.linkUpdates!;
  });

  tearDown(() => temp.deleteSync(recursive: true));

  Future<LinkUpdatePlan> plan() => updater.plan(
    description: 'Rename Plan to Roadmap',
    notes: <VaultPath>[VaultPath.parse('a.md'), VaultPath.parse('b.md')],
    newTargetOf: _rename,
  );

  test('an open note is saved first, and then shows the update', () async {
    final NoteLease lease = await notes.acquire(VaultPath.parse('a.md'));
    final NoteDocument a = lease.document;
    final LinkUpdatePlan planned = await plan();
    // Edited after the preview, but not saved yet: saving it makes the
    // file differ from the preview, so it is left out, not overwritten.
    a.edit('[[Plan]] a, edited\n');

    final LinkUpdateReport report = await updater.apply(planned);

    expect(disk.textOf('a.md'), '[[Plan]] a, edited\n');
    expect(a.text, '[[Plan]] a, edited\n');
    expect(
      report.journal.excluded.single.reason,
      'It changed after the preview.',
    );
    expect(disk.textOf('b.md'), '[[Roadmap]] b\n');
    await lease.release();
  });

  test('an open note without edits takes the new text', () async {
    final NoteLease lease = await notes.acquire(VaultPath.parse('a.md'));

    await updater.apply(await plan());

    expect(disk.textOf('a.md'), '[[Roadmap]] a\n');
    expect(lease.document.text, '[[Roadmap]] a\n');
    expect(lease.document.hasUnsavedChanges, isFalse);
    await updater.undo((await updater.review()).single.stored.id);
    expect(lease.document.text, '[[Plan]] a\n');
    await lease.release();
  });

  test('an open note that cannot be saved is left out', () async {
    final NoteLease lease = await notes.acquire(VaultPath.parse('a.md'));
    final LinkUpdatePlan planned = await plan();
    lease.document.edit('[[Plan]] a, unsaved\n');
    disk.failMutations = const StorageIoFailure(null, 'Disk full');

    // Saving a.md fails, so it is left out; b.md cannot be written
    // either, and is reported.
    final LinkUpdateReport report = await updater.apply(planned);
    expect(report.failed.single.path, VaultPath.parse('b.md'));
    expect(
      report.journal.excluded.map((ExcludedNote x) => '${x.path}: ${x.reason}'),
      contains('a.md: It is open with changes that are not saved.'),
    );
    expect(lease.document.text, '[[Plan]] a, unsaved\n');
    disk.failMutations = null;
    await lease.release(discard: true);
  });
}
