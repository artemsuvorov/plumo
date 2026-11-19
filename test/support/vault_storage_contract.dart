import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

/// A storage under test plus the out-of-band actions the contract needs.
abstract class VaultStorageFixture {
  VaultStorage get storage;

  /// Removes the vault root behind the storage's back.
  Future<void> deleteRoot();

  /// Creates a link at [link] inside the vault pointing to a folder outside
  /// it that contains `secret.md`. Returns false where links cannot be made.
  Future<bool> createLinkToOutside(VaultPath link);

  /// Whether the outside folder's `secret.md` still exists unchanged.
  Future<bool> outsideIntact();

  Future<void> dispose();
}

/// [LocalVaultStorage] in a fresh folder under [baseDirectory].
class LocalVaultStorageFixture implements VaultStorageFixture {
  LocalVaultStorageFixture._(this._base, this.storage);

  static Future<LocalVaultStorageFixture> create(
    Directory baseDirectory, {
    bool blocking = false,
  }) async {
    final Directory base = await baseDirectory.createTemp('plumo_contract_');
    final Directory vault = Directory(p.join(base.path, 'vault'));
    await vault.create();
    final Directory outside = Directory(p.join(base.path, 'outside'));
    await outside.create();
    await File(p.join(outside.path, 'secret.md')).writeAsString('secret');
    return LocalVaultStorageFixture._(
      base,
      LocalVaultStorage(vault.path, blocking: blocking),
    );
  }

  final Directory _base;

  @override
  final VaultStorage storage;

  @override
  Future<void> deleteRoot() =>
      Directory(p.join(_base.path, 'vault')).delete(recursive: true);

  @override
  Future<bool> createLinkToOutside(VaultPath link) async {
    try {
      await Link(p.joinAll(<String>[_base.path, 'vault', ...link.segments]))
          .create(p.join(_base.path, 'outside'));
      return true;
    } on FileSystemException {
      return false;
    }
  }

  @override
  Future<bool> outsideIntact() async {
    final File secret = File(p.join(_base.path, 'outside', 'secret.md'));
    return await secret.exists() && await secret.readAsString() == 'secret';
  }

  @override
  Future<void> dispose() => _base.delete(recursive: true);
}

VaultPath _p(String path) => VaultPath.parse(path);

Future<List<String>> _names(
  VaultStorage storage, [
  String directory = '',
]) async {
  final List<VaultEntry> entries = await storage.list(_p(directory));
  return entries.map((VaultEntry e) => e.path.name).toList()..sort();
}

Matcher _throws<T extends StorageFailure>() => throwsA(isA<T>());

/// Behaviour every [VaultStorage] implementation must have. Call inside a
/// test file's `main`, once per adapter/platform.
void vaultStorageContract(
  Future<VaultStorageFixture> Function() createFixture,
) {
  late VaultStorageFixture fixture;
  late VaultStorage storage;

  setUp(() async {
    fixture = await createFixture();
    storage = fixture.storage;
  });

  tearDown(() => fixture.dispose());

  group('access', () {
    test('a new vault is accessible and empty', () async {
      await storage.checkAccess();
      expect(await storage.list(VaultPath.root), isEmpty);
    });

    test('a deleted root is unavailable, never empty', () async {
      await storage.writeText(_p('a.md'), 'a');
      await fixture.deleteRoot();

      await expectLater(storage.checkAccess(), _throws<VaultUnavailable>());
      await expectLater(
        storage.list(VaultPath.root),
        _throws<VaultUnavailable>(),
      );
      await expectLater(
        storage.readText(_p('a.md')),
        _throws<VaultUnavailable>(),
      );
      await expectLater(storage.stat(_p('a.md')), _throws<VaultUnavailable>());
      await expectLater(
        storage.writeText(_p('b.md'), 'b'),
        _throws<VaultUnavailable>(),
      );
    });
  });

  group('reading and writing', () {
    test('text round-trips exactly, including mixed line endings', () async {
      const String text = '# Title\r\nline one\nline two\r\n\r\nno newline';
      await storage.writeText(_p('note.md'), text);
      expect(await storage.readText(_p('note.md')), text);
      expect(
        await storage.readBytes(_p('note.md')),
        Uint8List.fromList(utf8.encode(text)),
      );
    });

    test('empty and large files round-trip', () async {
      await storage.writeBytes(_p('empty.md'), const <int>[]);
      expect(await storage.readBytes(_p('empty.md')), isEmpty);

      final Uint8List large = Uint8List.fromList(
        List<int>.generate(5 * 1024 * 1024, (int i) => i % 251),
      );
      await storage.writeBytes(_p('large.bin'), large);
      expect(await storage.readBytes(_p('large.bin')), large);
      expect((await storage.stat(_p('large.bin')))!.size, large.length);
    });

    test('Unicode file and folder names work', () async {
      await storage.createDirectory(_p('Заметки'));
      await storage.writeText(_p('Заметки/日本語 ✓.md'), 'текст');
      expect(await _names(storage, 'Заметки'), <String>['日本語 ✓.md']);
      expect(await storage.readText(_p('Заметки/日本語 ✓.md')), 'текст');
    });

    test(
      'overwriting replaces content and leaves no temporary files',
      () async {
        await storage.writeText(_p('note.md'), 'first version, longer');
        await storage.writeText(_p('note.md'), 'second');
        expect(await storage.readText(_p('note.md')), 'second');
        expect(await _names(storage), <String>['note.md']);
      },
    );

    test('overwrite: false refuses an existing file and keeps it', () async {
      await storage.writeText(_p('note.md'), 'original');
      await expectLater(
        storage.writeText(_p('note.md'), 'new', overwrite: false),
        _throws<EntryAlreadyExists>(),
      );
      expect(await storage.readText(_p('note.md')), 'original');
    });

    test('writing needs an existing parent folder', () async {
      await expectLater(
        storage.writeText(_p('missing/note.md'), 'x'),
        _throws<EntryNotFound>(),
      );
    });

    test('writing over a folder fails', () async {
      await storage.createDirectory(_p('folder'));
      await expectLater(
        storage.writeText(_p('folder'), 'x'),
        _throws<WrongEntryKind>(),
      );
    });

    test('invalid UTF-8 is reported, not replaced', () async {
      await storage.writeBytes(_p('bad.md'), const <int>[0x61, 0xff, 0xfe]);
      await expectLater(
        storage.readText(_p('bad.md')),
        _throws<InvalidTextEncoding>(),
      );
      expect(await storage.readBytes(_p('bad.md')), <int>[0x61, 0xff, 0xfe]);
    });

    test('reading a missing file or a folder fails clearly', () async {
      await expectLater(
        storage.readText(_p('missing.md')),
        _throws<EntryNotFound>(),
      );
      await storage.createDirectory(_p('folder'));
      await expectLater(
        storage.readBytes(_p('folder')),
        _throws<WrongEntryKind>(),
      );
    });
  });

  group('folders and listing', () {
    test('lists files and folders with their kind and size', () async {
      await storage.createDirectory(_p('Notes'));
      await storage.createDirectory(_p('Notes/Nested'));
      await storage.writeText(_p('Notes/a.md'), 'abc');
      await storage.writeText(_p('root.md'), '');

      final List<VaultEntry> root = await storage.list(VaultPath.root);
      expect(
        <String, VaultEntryKind>{
          for (final VaultEntry e in root) e.path.toString(): e.kind,
        },
        <String, VaultEntryKind>{
          'Notes': VaultEntryKind.directory,
          'root.md': VaultEntryKind.file,
        },
      );

      final List<VaultEntry> notes = await storage.list(_p('Notes'));
      final VaultEntry a = notes.singleWhere((VaultEntry e) => !e.isDirectory);
      expect(a.path, _p('Notes/a.md'));
      expect(a.size, 3);
      expect(
        notes.singleWhere((VaultEntry e) => e.isDirectory).path,
        _p('Notes/Nested'),
      );
    });

    test('stat returns null for missing entries', () async {
      expect(await storage.stat(_p('missing.md')), isNull);
      await storage.writeText(_p('a.md'), 'hello');
      final VaultEntry? entry = await storage.stat(_p('a.md'));
      expect(entry!.kind, VaultEntryKind.file);
      expect(entry.size, 5);
    });

    test(
      'createDirectory refuses existing entries and missing parents',
      () async {
        await storage.createDirectory(_p('a'));
        await expectLater(
          storage.createDirectory(_p('a')),
          _throws<EntryAlreadyExists>(),
        );
        await expectLater(
          storage.createDirectory(_p('x/y')),
          _throws<EntryNotFound>(),
        );
      },
    );

    test('listing a missing folder or a file fails clearly', () async {
      await expectLater(storage.list(_p('missing')), _throws<EntryNotFound>());
      await storage.writeText(_p('a.md'), 'a');
      await expectLater(storage.list(_p('a.md')), _throws<WrongEntryKind>());
    });
  });

  group('moving and renaming', () {
    test('renames a file and moves it into a folder', () async {
      await storage.writeText(_p('a.md'), 'content');
      await storage.move(_p('a.md'), _p('b.md'));
      expect(await _names(storage), <String>['b.md']);

      await storage.createDirectory(_p('Notes'));
      await storage.move(_p('b.md'), _p('Notes/b.md'));
      expect(await _names(storage), <String>['Notes']);
      expect(await storage.readText(_p('Notes/b.md')), 'content');
    });

    test('moves a folder with its contents', () async {
      await storage.createDirectory(_p('A'));
      await storage.writeText(_p('A/n.md'), 'n');
      await storage.move(_p('A'), _p('B'));
      expect(await _names(storage), <String>['B']);
      expect(await storage.readText(_p('B/n.md')), 'n');
    });

    test('never replaces an existing target', () async {
      await storage.writeText(_p('a.md'), 'a');
      await storage.writeText(_p('b.md'), 'b');
      await expectLater(
        storage.move(_p('a.md'), _p('b.md')),
        _throws<EntryAlreadyExists>(),
      );
      expect(await storage.readText(_p('a.md')), 'a');
      expect(await storage.readText(_p('b.md')), 'b');
    });

    test('renames when only the letter case changes', () async {
      await storage.writeText(_p('note.md'), 'n');
      await storage.move(_p('note.md'), _p('Note.md'));
      expect(await _names(storage), <String>['Note.md']);
      expect(await storage.readText(_p('Note.md')), 'n');

      await storage.createDirectory(_p('folder'));
      await storage.move(_p('folder'), _p('Folder'));
      expect(await _names(storage), <String>['Folder', 'Note.md']);
    });

    test('refuses to move a folder into itself', () async {
      await storage.createDirectory(_p('A'));
      await storage.createDirectory(_p('A/B'));
      await expectLater(
        storage.move(_p('A'), _p('A/B/A')),
        _throws<InvalidOperation>(),
      );
    });

    test('a missing source or target folder fails clearly', () async {
      await expectLater(
        storage.move(_p('missing.md'), _p('b.md')),
        _throws<EntryNotFound>(),
      );
      await storage.writeText(_p('a.md'), 'a');
      await expectLater(
        storage.move(_p('a.md'), _p('missing/a.md')),
        _throws<EntryNotFound>(),
      );
      expect(await storage.readText(_p('a.md')), 'a');
    });
  });

  group('deleting', () {
    test('deletes files and empty folders', () async {
      await storage.writeText(_p('a.md'), 'a');
      await storage.createDirectory(_p('empty'));
      await storage.delete(_p('a.md'));
      await storage.delete(_p('empty'));
      expect(await storage.list(VaultPath.root), isEmpty);
    });

    test('a non-empty folder needs recursive', () async {
      await storage.createDirectory(_p('A'));
      await storage.writeText(_p('A/n.md'), 'n');
      await expectLater(storage.delete(_p('A')), _throws<DirectoryNotEmpty>());
      expect(await storage.readText(_p('A/n.md')), 'n');

      await storage.delete(_p('A'), recursive: true);
      expect(await storage.list(VaultPath.root), isEmpty);
    });

    test('refuses missing entries and the root', () async {
      await expectLater(
        storage.delete(_p('missing.md')),
        _throws<EntryNotFound>(),
      );
      await expectLater(
        storage.delete(VaultPath.root),
        _throws<InvalidOperation>(),
      );
    });
  });

  test('Markdown note lifecycle: create, enumerate, rename, delete', () async {
    await storage.createDirectory(_p('Projects'));
    await storage.writeText(_p('Inbox.md'), '# Inbox\n');
    await storage.writeText(_p('Projects/Plumo.md'), '# Plumo\n');
    await storage.writeText(_p('Projects/Ideas.md'), '# Ideas\n');
    expect(await _names(storage, 'Projects'), <String>['Ideas.md', 'Plumo.md']);

    await storage.move(_p('Projects/Ideas.md'), _p('Projects/Backlog.md'));
    await storage.delete(_p('Inbox.md'));

    expect(await _names(storage), <String>['Projects']);
    expect(await _names(storage, 'Projects'), <String>[
      'Backlog.md',
      'Plumo.md',
    ]);
    expect(await storage.readText(_p('Projects/Backlog.md')), '# Ideas\n');
  });

  group('links', () {
    test('are not listed or followed out of the vault', () async {
      if (!await fixture.createLinkToOutside(_p('escape'))) {
        markTestSkipped('This platform cannot create links here.');
        return;
      }
      await storage.writeText(_p('a.md'), 'a');

      expect(await _names(storage), <String>['a.md']);
      await expectLater(
        storage.readText(_p('escape/secret.md')),
        _throws<UnsupportedEntry>(),
      );
      await expectLater(
        storage.writeText(_p('escape/secret.md'), 'overwritten'),
        _throws<UnsupportedEntry>(),
      );
      await expectLater(
        storage.list(_p('escape')),
        _throws<UnsupportedEntry>(),
      );
      await expectLater(
        storage.delete(_p('escape'), recursive: true),
        _throws<UnsupportedEntry>(),
      );
      expect(await fixture.outsideIntact(), isTrue);
    });
  });
}
