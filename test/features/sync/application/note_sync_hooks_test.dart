import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/sync/application/note_sync_hooks.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../../support/vault_fakes.dart';

VaultPath _p(String path) => VaultPath.parse(path);

/// The sync step's hooks over the app's own state (doc 18, "Offers,
/// journals, and the report").
void main() {
  late Directory temp;
  late FakeVaultStorage disk;
  late NoteService notes;
  late NoteSyncHooks hooks;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('plumo_hooks');
    disk = FakeVaultStorage()
      ..addFile('Work/Plan.md', '# Plan\n')
      ..addFile('a.md', 'See [[Plan]].\n');
    final FileLinkUpdateJournals journals = FileLinkUpdateJournals(temp);
    notes = NoteService(
      SerializedVaultStorage(disk),
      linkJournals: journals,
      vault: 'v1',
    );
    hooks = NoteSyncHooks(notes: notes, journals: journals, vault: 'v1');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  test('no journal: nothing blocks', () async {
    expect(await hooks.blocker(), isNull);
  });

  test('a journal that cannot be read blocks, and says so', () async {
    Directory(p.join(temp.path, 'v1')).createSync();
    File(p.join(temp.path, 'v1', 'u1.json')).writeAsStringSync('not json');

    expect(await hooks.blocker(), contains('could not be read'));
  });

  test('saving open notes writes their unsaved edits', () async {
    final NoteLease lease = await notes.acquire(_p('a.md'));
    lease.document.edit('Edited.\n');

    await hooks.saveOpenNotes();

    expect(utf8.decode(disk.files[_p('a.md')]!), 'Edited.\n');
    await lease.release();
  });

  test(
    'offers are described, and counted again from the current files',
    () async {
      await notes.rename(_p('Work/Plan.md'), 'Goals');
      await notes.linkOffersReady();
      final Map<String, String> before = await hooks.pendingOffers();
      expect(before.values.single, contains('1 links in 1 notes'));

      // Sync rewrote the linking note so the link is gone.
      disk.addFile('a.md', 'No links now.\n');
      expect(await hooks.recountOffers(), isEmpty);
    },
  );

  test('a file sync wrote reloads an open note without edits', () async {
    final NoteLease lease = await notes.acquire(_p('a.md'));
    disk.addFile('a.md', 'From the other device.\n');

    await hooks.filesChanged(<String>['a.md']);

    expect(lease.document.text, 'From the other device.\n');
    await lease.release();
  });

  test('an open note with edits merges with what sync wrote', () async {
    disk.addFile('a.md', 'one\ntwo\nthree\n');
    final NoteLease lease = await notes.acquire(_p('a.md'));
    lease.document.edit('ONE\ntwo\nthree\n');
    disk.addFile('a.md', 'one\ntwo\nTHREE\n');

    await hooks.filesChanged(<String>['a.md']);

    expect(lease.document.text, 'ONE\ntwo\nTHREE\n');
    await lease.release();
  });
}
