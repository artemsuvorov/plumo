import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/notes/application/note_document.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

VaultPath _p(String path) => VaultPath.parse(path);

Matcher _rejected([String? message]) => throwsA(
  isA<NoteActionRejected>().having(
    (NoteActionRejected e) => e.message,
    'message',
    message ?? anything,
  ),
);

void main() {
  late Directory root;
  late SerializedVaultStorage storage;
  late NoteService notes;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('plumo_notes_');
    storage = SerializedVaultStorage(LocalVaultStorage(root.path));
    notes = NoteService(storage);
  });

  tearDown(() => root.delete(recursive: true));

  final List<NoteLease> leases = <NoteLease>[];

  /// Opens [path] through a lease that is released after the test.
  Future<NoteDocument> open(String path) async {
    final NoteLease lease = await notes.acquire(_p(path));
    leases.add(lease);
    return lease.document;
  }

  tearDown(() async {
    for (final NoteLease lease in leases) {
      await lease.release(discard: true);
    }
    leases.clear();
  });

  Future<List<String>> names([String folder = '']) async {
    final List<VaultEntry> entries = await storage.list(_p(folder));
    return entries.map((VaultEntry e) => e.path.name).toList()..sort();
  }

  group('createNote', () {
    test('creates an empty .md file and returns its path', () async {
      final VaultPath note = await notes.createNote(VaultPath.root, ' Idea ');

      expect(note, _p('Idea.md'));
      expect(File(p.join(root.path, 'Idea.md')).readAsBytesSync(), isEmpty);
    });

    test('creates inside a subfolder', () async {
      await storage.createDirectory(_p('Projects'));
      final VaultPath note = await notes.createNote(_p('Projects'), 'Plumo');
      expect(note, _p('Projects/Plumo.md'));
      expect(await names('Projects'), <String>['Plumo.md']);
    });

    test('rejects invalid titles without touching the vault', () async {
      for (final String title in <String>['', '  ', 'a/b', 'CON', '.x', 'a?']) {
        await expectLater(
          notes.createNote(VaultPath.root, title),
          _rejected(),
          reason: title,
        );
      }
      expect(await names(), isEmpty);
    });

    test('never replaces an existing note', () async {
      await storage.writeText(_p('Idea.md'), 'keep me');

      await expectLater(
        notes.createNote(VaultPath.root, 'Idea'),
        _rejected('"Idea.md" already exists in this folder.'),
      );
      expect(await storage.readText(_p('Idea.md')), 'keep me');
    });

    // Enforced by the service, so it also holds on case-sensitive
    // filesystems such as Android's.
    test('rejects a name that differs only in letter case', () async {
      await storage.writeText(_p('Idea.md'), 'keep me');

      await expectLater(notes.createNote(VaultPath.root, 'IDEA'), _rejected());
      expect(await names(), <String>['Idea.md']);
    });

    test('rejects a name taken by a folder', () async {
      await storage.createDirectory(_p('Idea.md'));
      await expectLater(notes.createNote(VaultPath.root, 'Idea'), _rejected());
    });

    test('concurrent creations of one name produce one note', () async {
      final List<Object> outcomes = await Future.wait(<Future<Object>>[
        for (int i = 0; i < 8; i++)
          notes
              .createNote(VaultPath.root, i.isEven ? 'Idea' : 'idea')
              .then<Object>((VaultPath path) => path)
              .catchError((Object error) => error),
      ]);

      expect(outcomes.whereType<VaultPath>(), <VaultPath>[_p('Idea.md')]);
      expect(outcomes.whereType<NoteActionRejected>(), hasLength(7));
      expect(await names(), <String>['Idea.md']);
    });

    test('a missing folder is a storage failure', () async {
      await expectLater(
        notes.createNote(_p('Missing'), 'Idea'),
        throwsA(isA<EntryNotFound>()),
      );
    });
  });

  group('createUntitledNote', () {
    test('creates an empty Untitled.md without asking for a name', () async {
      final VaultPath note = await notes.createUntitledNote(VaultPath.root);

      expect(note, _p('Untitled.md'));
      expect(File(p.join(root.path, 'Untitled.md')).readAsBytesSync(), isEmpty);
    });

    test('numbers the name when Untitled is taken', () async {
      await storage.writeBytes(_p('untitled.md'), <int>[1]);
      await storage.writeBytes(_p('Untitled 2.md'), <int>[2]);
      await storage.createDirectory(_p('Untitled 3.md'));

      final VaultPath note = await notes.createUntitledNote(VaultPath.root);

      expect(note, _p('Untitled 4.md'));
      expect(File(p.join(root.path, 'untitled.md')).readAsBytesSync(), <int>[
        1,
      ], reason: 'an existing note is never replaced');
    });

    test('creates in the given folder', () async {
      await storage.createDirectory(_p('Projects'));
      await notes.createUntitledNote(_p('Projects'));
      await notes.createUntitledNote(_p('Projects'));

      expect(await names('Projects'), <String>['Untitled 2.md', 'Untitled.md']);
    });

    test('concurrent creations get different names', () async {
      final List<VaultPath> created = await Future.wait(<Future<VaultPath>>[
        notes.createUntitledNote(VaultPath.root),
        notes.createUntitledNote(VaultPath.root),
        notes.createUntitledNote(VaultPath.root),
      ]);

      expect(created.toSet(), hasLength(3));
      expect(await names(), hasLength(3));
    });
  });

  group('createUntitledFolder', () {
    test('creates "New folder", then numbered ones', () async {
      expect(
        await notes.createUntitledFolder(VaultPath.root),
        _p('New folder'),
      );
      expect(
        await notes.createUntitledFolder(VaultPath.root),
        _p('New folder 2'),
      );
      expect(await names(), <String>['New folder', 'New folder 2']);
    });
  });

  group('createFolder', () {
    test('creates an empty folder and returns its path', () async {
      final VaultPath folder = await notes.createFolder(
        VaultPath.root,
        ' Projects ',
      );

      expect(folder, _p('Projects'));
      expect(Directory(p.join(root.path, 'Projects')).existsSync(), isTrue);
    });

    test('rejects invalid and taken names', () async {
      await notes.createFolder(VaultPath.root, 'Projects');
      for (final String name in <String>['', '.git', 'NUL', 'projects']) {
        await expectLater(
          notes.createFolder(VaultPath.root, name),
          _rejected(),
          reason: name,
        );
      }
      expect(await names(), <String>['Projects']);
    });
  });

  group('rename', () {
    test('renames a note, keeping its extension and content', () async {
      await storage.writeText(_p('Idea.md'), 'text');

      final VaultPath renamed = await notes.rename(_p('Idea.md'), ' Plan ');

      expect(renamed, _p('Plan.md'));
      expect(await names(), <String>['Plan.md']);
      expect(await storage.readText(renamed), 'text');
    });

    test('renames a folder with everything in it', () async {
      await storage.createDirectory(_p('Old'));
      await storage.writeText(_p('Old/a.md'), 'a');

      final VaultPath renamed = await notes.rename(_p('Old'), 'New');

      expect(renamed, _p('New'));
      expect(await names(), <String>['New']);
      expect(await storage.readText(_p('New/a.md')), 'a');
    });

    test('changes only the letter case when asked to', () async {
      await storage.writeText(_p('idea.md'), 'text');

      final VaultPath renamed = await notes.rename(_p('idea.md'), 'Idea');

      expect(renamed, _p('Idea.md'));
      expect(await names(), <String>['Idea.md']);
    });

    test('keeping the same name changes nothing', () async {
      await storage.writeText(_p('Idea.md'), 'text');
      expect(await notes.rename(_p('Idea.md'), 'Idea'), _p('Idea.md'));
      expect(await names(), <String>['Idea.md']);
    });

    test('rejects invalid and taken names and leaves the entry', () async {
      await storage.writeText(_p('Idea.md'), 'idea');
      await storage.writeText(_p('Plan.md'), 'plan');

      for (final String name in <String>['', 'a/b', 'CON', '.x', 'PLAN']) {
        await expectLater(
          notes.rename(_p('Idea.md'), name),
          _rejected(),
          reason: name,
        );
      }
      expect(await names(), <String>['Idea.md', 'Plan.md']);
      expect(await storage.readText(_p('Plan.md')), 'plan');
    });

    test('a missing entry is a storage failure', () async {
      await expectLater(
        notes.rename(_p('Missing.md'), 'Other'),
        throwsA(isA<EntryNotFound>()),
      );
    });
  });

  group('move', () {
    setUp(() async {
      await storage.createDirectory(_p('Projects'));
      await storage.createDirectory(_p('Archive'));
      await storage.writeText(_p('Idea.md'), 'idea');
      await storage.writeText(_p('Projects/Plumo.md'), 'plumo');
    });

    test('moves a note into a folder', () async {
      final VaultPath moved = await notes.move(_p('Idea.md'), _p('Projects'));

      expect(moved, _p('Projects/Idea.md'));
      expect(await names('Projects'), <String>['Idea.md', 'Plumo.md']);
      expect(await storage.readText(moved), 'idea');
    });

    test('moves a folder with everything in it', () async {
      final VaultPath moved = await notes.move(_p('Projects'), _p('Archive'));

      expect(moved, _p('Archive/Projects'));
      expect(await storage.readText(_p('Archive/Projects/Plumo.md')), 'plumo');
      expect(await names(), <String>['Archive', 'Idea.md']);
    });

    test('moves back to the vault root', () async {
      final VaultPath moved = await notes.move(
        _p('Projects/Plumo.md'),
        VaultPath.root,
      );
      expect(moved, _p('Plumo.md'));
    });

    test('moving to the folder it is already in changes nothing', () async {
      expect(await notes.move(_p('Idea.md'), VaultPath.root), _p('Idea.md'));
    });

    test('never replaces an entry in the destination', () async {
      await storage.writeText(_p('Projects/idea.md'), 'other');

      await expectLater(notes.move(_p('Idea.md'), _p('Projects')), _rejected());
      expect(await storage.readText(_p('Idea.md')), 'idea');
      expect(await storage.readText(_p('Projects/idea.md')), 'other');
    });

    test('refuses to move a folder into itself or below itself', () async {
      await storage.createDirectory(_p('Projects/Sub'));
      for (final String target in <String>['Projects', 'Projects/Sub']) {
        await expectLater(
          notes.move(_p('Projects'), _p(target)),
          _rejected('A folder cannot be moved into itself.'),
        );
      }
      expect(await names('Projects'), <String>['Plumo.md', 'Sub']);
    });

    test('a missing destination is a storage failure', () async {
      await expectLater(
        notes.move(_p('Idea.md'), _p('Nowhere')),
        throwsA(isA<EntryNotFound>()),
      );
      expect(await storage.readText(_p('Idea.md')), 'idea');
    });
  });

  group('open notes', () {
    setUp(() async {
      await storage.createDirectory(_p('Projects'));
      await storage.createDirectory(_p('Projects/Deep'));
      await storage.createDirectory(_p('Archive'));
      await storage.writeText(_p('Idea.md'), 'idea');
      await storage.writeText(_p('Projects/Plumo.md'), 'plumo');
      await storage.writeText(_p('Projects/Deep/Core.md'), 'core');
    });

    test('every lease on a note shares one document', () async {
      final NoteDocument first = await open('Idea.md');
      expect(identical(await open('Idea.md'), first), isTrue);

      final List<NoteLease> together = await Future.wait(<Future<NoteLease>>[
        notes.acquire(_p('Projects/Plumo.md')),
        notes.acquire(_p('Projects/Plumo.md')),
      ]);
      leases.addAll(together);
      expect(identical(together[0].document, together[1].document), isTrue);
    });

    test('the last release saves the note and closes it', () async {
      final NoteLease lease = await notes.acquire(_p('Idea.md'));
      lease.document.edit('idea, extended');

      expect(await lease.release(), isTrue);

      expect(await storage.readText(_p('Idea.md')), 'idea, extended');
      final NoteDocument again = await open('Idea.md');
      expect(identical(again, lease.document), isFalse);
      expect(again.text, 'idea, extended');
    });

    test('a note stays open while another lease holds it', () async {
      final NoteLease tab = await notes.acquire(_p('Idea.md'));
      final NoteLease pane = await notes.acquire(_p('Idea.md'));
      tab.document.edit('typed in one tab');

      expect(await tab.release(), isTrue);
      expect(pane.document.text, 'typed in one tab');
      final NoteLease check = await notes.acquire(_p('Idea.md'));
      expect(identical(check.document, pane.document), isTrue);
      await check.release();

      expect(await pane.release(), isTrue);
      expect(await storage.readText(_p('Idea.md')), 'typed in one tab');
    });

    test('a failed save on the last release keeps the document', () async {
      final NoteLease lease = await notes.acquire(_p('Idea.md'));
      lease.document.edit('mine');
      // Changed by another program: the save must not overwrite it.
      await File(p.join(root.path, 'Idea.md')).writeAsString('theirs');

      expect(await lease.release(), isFalse);

      final NoteDocument again = await open('Idea.md');
      expect(identical(again, lease.document), isTrue, reason: 'not lost');
      expect(again.text, 'mine');
      expect(await storage.readText(_p('Idea.md')), 'theirs');
    });

    test('a release with discard drops edits that cannot be saved', () async {
      final NoteLease lease = await notes.acquire(_p('Idea.md'));
      lease.document.edit('mine');
      await File(p.join(root.path, 'Idea.md')).writeAsString('theirs');

      expect(await lease.release(discard: true), isTrue);

      final NoteDocument again = await open('Idea.md');
      expect(identical(again, lease.document), isFalse);
      expect(again.text, 'theirs');
    });

    test('releasing a lease twice counts once', () async {
      final NoteLease first = await notes.acquire(_p('Idea.md'));
      final NoteLease second = await notes.acquire(_p('Idea.md'));

      await first.release();
      await first.release();

      expect(identical(await open('Idea.md'), second.document), isTrue);
      await second.release();
    });

    test('renaming saves unsaved edits first, then follows the note', () async {
      final NoteDocument document = await open('Idea.md');
      document.edit('idea, edited');

      await notes.rename(_p('Idea.md'), 'Plan');

      expect(document.path, _p('Plan.md'));
      expect(await storage.readText(_p('Plan.md')), 'idea, edited');

      document.edit('idea, edited again');
      expect(await document.flush(), isTrue);
      expect(await storage.readText(_p('Plan.md')), 'idea, edited again');
      expect(
        await storage.stat(_p('Idea.md')),
        isNull,
        reason: 'not recreated',
      );
    });

    test('text typed while the rename runs is saved at the new path', () async {
      final NoteDocument document = await open('Idea.md');

      final Future<VaultPath> renaming = notes.rename(_p('Idea.md'), 'Plan');
      document.edit('typed during the rename');
      await renaming;
      expect(await document.flush(), isTrue);

      expect(await storage.readText(_p('Plan.md')), 'typed during the rename');
      expect(await storage.stat(_p('Idea.md')), isNull);
    });

    test('moving a folder retargets every open note below it', () async {
      final NoteDocument top = await open('Projects/Plumo.md');
      final NoteDocument deep = await open('Projects/Deep/Core.md');
      final NoteDocument outside = await open('Idea.md');
      top.edit('plumo, edited');
      deep.edit('core, edited');

      await notes.move(_p('Projects'), _p('Archive'));

      expect(top.path, _p('Archive/Projects/Plumo.md'));
      expect(deep.path, _p('Archive/Projects/Deep/Core.md'));
      expect(outside.path, _p('Idea.md'));
      expect(await storage.readText(top.path), 'plumo, edited');
      expect(await storage.readText(deep.path), 'core, edited');

      deep.edit('core, edited twice');
      expect(await deep.flush(), isTrue);
      expect(await storage.readText(deep.path), 'core, edited twice');
      expect(await storage.stat(_p('Projects')), isNull);
    });

    test('renaming a folder retargets open notes below it', () async {
      final NoteDocument deep = await open('Projects/Deep/Core.md');

      await notes.rename(_p('Projects'), 'Work');

      expect(deep.path, _p('Work/Deep/Core.md'));
      expect(await open('Work/Deep/Core.md'), same(deep));
    });

    test('a note that cannot be saved blocks rename and move', () async {
      final NoteDocument document = await open('Projects/Deep/Core.md');
      document.edit('mine');
      // Changed by another program: the flush must not overwrite it.
      await File(p.join(root.path, 'Projects', 'Deep', 'Core.md'))
          .writeAsString('theirs');

      for (final Future<VaultPath> Function() action
          in <Future<VaultPath> Function()>[
            () => notes.rename(_p('Projects/Deep/Core.md'), 'Kernel'),
            () => notes.move(_p('Projects/Deep/Core.md'), VaultPath.root),
            () => notes.rename(_p('Projects'), 'Work'),
            () => notes.move(_p('Projects'), _p('Archive')),
          ]) {
        await expectLater(action(), _rejected());
      }

      expect(document.path, _p('Projects/Deep/Core.md'));
      expect(document.text, 'mine');
      expect(await storage.readText(document.path), 'theirs');
      expect(await names(), <String>['Archive', 'Idea.md', 'Projects']);
      expect(await names('Archive'), isEmpty);
    });

    test('a rejected rename leaves open notes where they are', () async {
      final NoteDocument document = await open('Idea.md');
      await storage.writeText(_p('Plan.md'), 'plan');

      await expectLater(notes.rename(_p('Idea.md'), 'Plan'), _rejected());

      expect(document.path, _p('Idea.md'));
    });
  });

  group('delete', () {
    setUp(() async {
      await storage.createDirectory(_p('Projects'));
      await storage.createDirectory(_p('Projects/Deep'));
      await storage.writeText(_p('Idea.md'), 'idea');
      await storage.writeText(_p('Projects/Plumo.md'), 'plumo');
      await storage.writeText(_p('Projects/Deep/Core.md'), 'core');
      await storage.writeText(_p('Projects/.hidden'), 'hidden');
      await storage.writeText(_p('Projects/image.png'), 'png');
    });

    test('permanently deletes a note', () async {
      await notes.delete(_p('Idea.md'));
      expect(await names(), <String>['Projects']);
      expect(File(p.join(root.path, 'Idea.md')).existsSync(), isFalse);
    });

    test('deletes a folder with everything in it', () async {
      await notes.delete(_p('Projects'));
      expect(await names(), <String>['Idea.md']);
      expect(Directory(p.join(root.path, 'Projects')).existsSync(), isFalse);
    });

    test('a missing entry and the vault root are refused', () async {
      await expectLater(
        notes.delete(_p('Missing.md')),
        throwsA(isA<EntryNotFound>()),
      );
      await expectLater(
        notes.delete(VaultPath.root),
        throwsA(isA<StorageFailure>()),
      );
      expect(await names(), <String>['Idea.md', 'Projects']);
    });

    test('the impact of deleting a note is just the note', () async {
      final DeletionImpact impact = await notes.deletionImpact(_p('Idea.md'));
      expect(impact.isFolder, isFalse);
      expect(impact.containedItems, 0);
      expect(impact.unsavedOpenNotes, 0);
    });

    test('the impact of a folder counts everything below it', () async {
      final DeletionImpact impact = await notes.deletionImpact(_p('Projects'));
      expect(impact.isFolder, isTrue);
      // Plumo.md, Deep, Deep/Core.md, .hidden, image.png
      expect(impact.containedItems, 5);
    });

    test('the impact counts open notes with unsaved changes', () async {
      final NoteDocument edited = await open('Projects/Deep/Core.md');
      final NoteDocument untouched = await open('Projects/Plumo.md');
      final NoteDocument outside = await open('Idea.md');
      edited.edit('core, unsaved');
      outside.edit('idea, unsaved');

      expect((await notes.deletionImpact(_p('Projects'))).unsavedOpenNotes, 1);
      expect(
        (await notes.deletionImpact(_p('Projects/Deep/Core.md')))
            .unsavedOpenNotes,
        1,
      );
      expect(
        (await notes.deletionImpact(_p('Projects/Plumo.md'))).unsavedOpenNotes,
        0,
      );

      expect(untouched.text, 'plumo');
    });

    test('an open note with unsaved edits is not recreated', () async {
      final NoteDocument document = await open('Idea.md');
      document.edit('typed just before deleting');

      await notes.delete(_p('Idea.md'));

      expect(document.state, SaveState.gone);
      expect(await document.flush(), isFalse);
      await Future<void>.delayed(
        NoteDocument.defaultSaveDelay + const Duration(milliseconds: 200),
      );
      expect(await storage.stat(_p('Idea.md')), isNull);
    });

    test('deleting a folder ends every open note below it', () async {
      final NoteDocument top = await open('Projects/Plumo.md');
      final NoteDocument deep = await open('Projects/Deep/Core.md');
      final NoteDocument outside = await open('Idea.md');
      deep.edit('unsaved');

      await notes.delete(_p('Projects'));

      expect(top.state, SaveState.gone);
      expect(deep.state, SaveState.gone);
      expect(outside.state, SaveState.clean);
    });

    test('a note created again at a deleted path opens afresh', () async {
      final NoteDocument old = await open('Idea.md');
      await notes.delete(_p('Idea.md'));
      expect(old.state, SaveState.gone);

      await notes.createNote(VaultPath.root, 'Idea');
      final NoteDocument fresh = await open('Idea.md');

      expect(identical(fresh, old), isFalse);
      expect(fresh.text, '');
    });
  });

  group('createNoteAt, for a wiki link to a note that does not exist', () {
    test('creates the folders on the way and an empty note', () async {
      final VaultPath created = await notes.createNoteAt(
        _p('Archive/2026/Old note.md'),
      );

      expect(created, _p('Archive/2026/Old note.md'));
      expect(
        File(p.join(root.path, 'Archive', '2026', 'Old note.md')).lengthSync(),
        0,
      );
    });

    test('uses a folder that exists under another case or form', () async {
      Directory(p.join(root.path, 'Archive')).createSync();
      Directory(p.join(root.path, 'Café')).createSync();

      expect(
        await notes.createNoteAt(_p('archive/Old.md')),
        _p('Archive/Old.md'),
      );
      expect(await notes.createNoteAt(_p('CAFÉ/Menu.md')), _p('Café/Menu.md'));
      expect(
        Directory(root.path)
            .listSync()
            .map((FileSystemEntity e) => p.basename(e.path)),
        unorderedEquals(<String>['Archive', 'Café']),
        reason: 'no second folder',
      );
    });

    test('refuses a name that is taken, keeping the existing note', () async {
      File(p.join(root.path, 'Plan.md')).writeAsStringSync('mine');

      await expectLater(notes.createNoteAt(_p('plan.md')), _rejected());
      expect(File(p.join(root.path, 'Plan.md')).readAsStringSync(), 'mine');
    });

    test('refuses when a file is in the way of a folder', () async {
      File(p.join(root.path, 'Archive')).writeAsStringSync('');

      await expectLater(
        notes.createNoteAt(_p('Archive/Old.md')),
        _rejected('"Archive" is a file, not a folder.'),
      );
    });
  });

  group('after sync wrote files', () {
    test('an open note without unsaved edits reloads', () async {
      File(p.join(root.path, 'a.md')).writeAsStringSync('before');
      final NoteDocument doc = await open('a.md');
      File(p.join(root.path, 'a.md')).writeAsStringSync('from sync');

      await notes.checkOpenNotes(<VaultPath>[_p('a.md')]);

      expect(doc.text, 'from sync');
      expect(doc.hasUnsavedChanges, isFalse);
    });

    test('one with unsaved edits keeps them and waits for a choice', () async {
      File(p.join(root.path, 'a.md')).writeAsStringSync('before');
      final NoteDocument doc = await open('a.md');
      doc.edit('mine');
      File(p.join(root.path, 'a.md')).writeAsStringSync('from sync');

      await notes.checkOpenNotes(<VaultPath>[_p('a.md')]);

      expect(doc.text, 'mine');
      expect(doc.state, SaveState.changedOnDisk);
      expect(File(p.join(root.path, 'a.md')).readAsStringSync(), 'from sync');
    });

    test(
      'unsaved edits go through the merge, and autosave writes it',
      () async {
        File(p.join(root.path, 'a.md')).writeAsStringSync('1\n2\n3\n');
        final NoteDocument doc = await open('a.md');
        doc.edit('one\n2\n3\n');
        File(p.join(root.path, 'a.md')).writeAsStringSync('1\n2\nthree\n');

        await notes.checkOpenNotes(
          <VaultPath>[_p('a.md')],
          merge: (Uint8List base, Uint8List mine, Uint8List disk) =>
              Uint8List.fromList('one\n2\nthree\n'.codeUnits),
        );

        expect(doc.text, 'one\n2\nthree\n');
        expect(doc.hasUnsavedChanges, isTrue);
        expect(await doc.flush(), isTrue);
        expect(
          File(p.join(root.path, 'a.md')).readAsStringSync(),
          'one\n2\nthree\n',
        );
      },
    );

    test('without a merged result, the edits wait for the user', () async {
      File(p.join(root.path, 'a.md')).writeAsStringSync('1\n');
      final NoteDocument doc = await open('a.md');
      doc.edit('mine\n');
      File(p.join(root.path, 'a.md')).writeAsStringSync('sync\n');

      await notes.checkOpenNotes(<VaultPath>[
        _p('a.md'),
      ], merge: (Uint8List base, Uint8List mine, Uint8List disk) => null);

      expect(doc.text, 'mine\n');
      expect(doc.state, SaveState.changedOnDisk);
      expect(File(p.join(root.path, 'a.md')).readAsStringSync(), 'sync\n');
    });

    test('notes that sync did not write are left alone', () async {
      File(p.join(root.path, 'a.md')).writeAsStringSync('before');
      final NoteDocument doc = await open('a.md');
      File(p.join(root.path, 'a.md')).writeAsStringSync('changed elsewhere');

      await notes.checkOpenNotes(<VaultPath>[_p('b.md')]);

      expect(doc.text, 'before');
    });
  });
}
