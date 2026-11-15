import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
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
}
