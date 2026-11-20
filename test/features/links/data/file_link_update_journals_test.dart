import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/links/application/link_update_journals.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/links/domain/link_update.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

LinkUpdateJournal _journal(String id, {String vault = 'v1'}) {
  final Uint8List original = Uint8List.fromList(utf8.encode('[[A]]'));
  const List<TargetEdit> edits = <TargetEdit>[
    TargetEdit(start: 2, end: 3, oldTarget: 'A', newTarget: 'B'),
  ];
  return LinkUpdateJournal(
    id: id,
    vault: vault,
    created: DateTime.utc(2026, 11, 20),
    description: 'Rename A to B',
    status: JournalStatus.applying,
    entries: <JournalEntry>[
      JournalEntry(
        path: VaultPath.parse('n.md'),
        original: original,
        edits: edits,
        updatedHash: hashOf(updatedBytesOf(original, edits)),
      ),
    ],
  );
}

void main() {
  late Directory root;
  late FileLinkUpdateJournals journals;

  setUp(() {
    root = Directory.systemTemp.createTempSync('plumo_journals');
    journals = FileLinkUpdateJournals(
      Directory(p.join(root.path, 'link_updates')),
    );
  });

  tearDown(() => root.deleteSync(recursive: true));

  test('keeps each vault\'s journals apart, oldest first', () async {
    await journals.save(_journal('2'));
    await journals.save(_journal('1'));
    await journals.save(_journal('1', vault: 'v2'));

    expect((await journals.list('v1')).map((StoredJournal s) => s.id), <String>[
      '1',
      '2',
    ]);
    expect((await journals.list('v2')).single.id, '1');
    expect(await journals.list('v3'), isEmpty);
    expect(journals.hasAny('v1'), isTrue);
  });

  test('saving again replaces the journal', () async {
    await journals.save(_journal('1'));
    await journals.save(_journal('1').copyWith(status: JournalStatus.applied));

    final StoredJournal stored = (await journals.list('v1')).single;
    expect((stored as ReadableJournal).journal.status, JournalStatus.applied);
  });

  test('a journal filed under another id or vault is unreadable', () async {
    await journals.save(_journal('1'));
    final File file = File(p.join(root.path, 'link_updates', 'v1', '1.json'));
    file.copySync(p.join(root.path, 'link_updates', 'v1', '9.json'));

    final List<StoredJournal> stored = await journals.list('v1');
    expect(stored[0], isA<ReadableJournal>());
    expect(stored[1], isA<UnreadableJournal>());
    expect(stored[1].id, '9');
  });

  test('deleting removes the file and then the empty folder', () async {
    await journals.save(_journal('1'));
    await journals.delete('v1', '1');
    await journals.delete('v1', '1');

    expect(
      Directory(p.join(root.path, 'link_updates', 'v1')).existsSync(),
      isFalse,
    );
    expect(journals.hasAny('v1'), isFalse);
  });

  test('a journal that cannot be written says so', () async {
    // A file where the vault's folder should be.
    File(p.join(root.path, 'link_updates', 'v1'))
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
    await expectLater(
      journals.save(_journal('1')),
      throwsA(isA<JournalWriteFailed>()),
    );
  });

  group('directory sync', () {
    late List<String> synced;
    late Set<String> failSync;

    FileLinkUpdateJournals syncing() => FileLinkUpdateJournals(
      Directory(p.join(root.path, 'link_updates')),
      syncDirectory: (Directory d) async {
        final String name = p.relative(d.path, from: root.path);
        if (failSync.contains(name)) {
          throw FileSystemException(
            'fsync failed',
            d.path,
            const OSError('I/O error', 5),
          );
        }
        synced.add(name);
      },
    );

    setUp(() {
      synced = <String>[];
      failSync = <String>{};
    });

    test('a new journal syncs every folder it created, then its own', () async {
      await syncing().save(_journal('1'));
      expect(synced, <String>[
        '.', // link_updates was created in the support folder
        'link_updates', // the vault's folder was created in it
        p.join('link_updates', 'v1'), // the journal was published in it
      ]);
      synced.clear();
      await syncing().save(
        _journal('1').copyWith(status: JournalStatus.applied),
      );
      expect(synced, <String>[p.join('link_updates', 'v1')]);
    });

    test('a failed sync of a new journal leaves no active journal', () async {
      failSync.add(p.join('link_updates', 'v1'));
      await expectLater(
        syncing().save(_journal('1')),
        throwsA(
          isA<JournalWriteFailed>().having(
            (JournalWriteFailed f) => f.message,
            'message',
            contains('could not be made durable'),
          ),
        ),
      );
      expect(await journals.list('v1'), isEmpty);
      expect(journals.hasAny('v1'), isFalse);
    });

    test('a failed sync of a new folder publishes nothing', () async {
      failSync.add('link_updates');
      await expectLater(
        syncing().save(_journal('1')),
        throwsA(isA<JournalWriteFailed>()),
      );
      expect(journals.hasAny('v1'), isFalse);
    });

    test('a failed sync of a rewritten journal is reported; the journal '
        'stays active', () async {
      await syncing().save(_journal('1'));
      failSync.add(p.join('link_updates', 'v1'));
      await expectLater(
        syncing().save(_journal('1').copyWith(status: JournalStatus.undoing)),
        throwsA(isA<JournalWriteFailed>()),
      );
      expect(journals.hasAny('v1'), isTrue);
    });
  });

  group('quarantine', () {
    // Not a journal at all, and not UTF-8: the bytes must survive as they
    // are.
    final List<int> damaged = <int>[0x7B, 0x22, 0xFF, 0x00, 0x0D, 0x0A, 0xC3];

    File active(String id) =>
        File(p.join(root.path, 'link_updates', 'v1', '$id.json'));

    Directory quarantine() =>
        Directory(p.join(root.path, 'link_updates', 'v1', 'quarantine'));

    List<String> quarantined() => quarantine().existsSync()
        ? (<String>[
            for (final FileSystemEntity e in quarantine().listSync())
              p.basename(e.path),
          ]..sort())
        : <String>[];

    FileLinkUpdateJournals store({
      Future<void> Function(Directory directory)? sync,
      Future<void> Function(File file)? deleteFile,
    }) => FileLinkUpdateJournals(
      Directory(p.join(root.path, 'link_updates')),
      syncDirectory: sync,
      now: () => DateTime.utc(2026, 11, 21, 9, 30),
      deleteFile: deleteFile,
    );

    setUp(() {
      active('u9')
        ..createSync(recursive: true)
        ..writeAsBytesSync(damaged);
    });

    test('moves the record aside with its exact bytes', () async {
      final StoredJournal before = (await journals.list('v1')).single;
      expect(before, isA<UnreadableJournal>());

      final String keptAt = await store().quarantine('v1', 'u9');

      expect(quarantined(), <String>['u9.20261121T093000000Z.json']);
      expect(File(keptAt).readAsBytesSync(), damaged);
      expect(active('u9').existsSync(), isFalse);
      expect(await journals.list('v1'), isEmpty, reason: 'no longer active');
      expect(journals.hasAny('v1'), isFalse);
    });

    test('never takes a name that is already used', () async {
      quarantine().createSync(recursive: true);
      final File taken = File(
        p.join(quarantine().path, 'u9.20261121T093000000Z.json'),
      )..writeAsStringSync('an earlier record');
      File(p.join(quarantine().path, 'u9.20261121T093000000Z-1.json'))
          .writeAsStringSync('another earlier record');

      final String keptAt = await store().quarantine('v1', 'u9');

      expect(p.basename(keptAt), 'u9.20261121T093000000Z-2.json');
      expect(File(keptAt).readAsBytesSync(), damaged);
      expect(taken.readAsStringSync(), 'an earlier record');
      expect(quarantined(), hasLength(3));
    });

    test('is kept by later dismissals and listings', () async {
      await store().quarantine('v1', 'u9');
      await journals.save(_journal('1'));
      await journals.list('v1');
      await journals.delete('v1', '1');
      expect(quarantined(), hasLength(1));
    });

    test('a copy that cannot be made leaves the record active', () async {
      // A file where the quarantine folder should be.
      File(quarantine().path).writeAsStringSync('in the way');

      await expectLater(
        store().quarantine('v1', 'u9'),
        throwsA(isA<JournalWriteFailed>()),
      );
      expect(active('u9').readAsBytesSync(), damaged);
      expect(journals.hasAny('v1'), isTrue);
    });

    test('a copy that cannot be made durable is removed and the record '
        'stays active', () async {
      await expectLater(
        store(
          sync: (Directory d) async {
            if (p.basename(d.path) == 'quarantine') {
              throw const FileSystemException('fsync failed');
            }
          },
        ).quarantine('v1', 'u9'),
        throwsA(isA<JournalWriteFailed>()),
      );
      expect(active('u9').readAsBytesSync(), damaged);
      expect(quarantined(), isEmpty, reason: 'no incomplete copy counts');
      expect(journals.hasAny('v1'), isTrue);
    });

    test('a record that cannot be removed stays active, and its copy is '
        'kept', () async {
      await expectLater(
        store(
          deleteFile: (File f) => throw FileSystemException('in use', f.path),
        ).quarantine('v1', 'u9'),
        throwsA(
          isA<JournalWriteFailed>().having(
            (JournalWriteFailed f) => f.message,
            'message',
            contains('stays in place'),
          ),
        ),
      );
      expect(active('u9').readAsBytesSync(), damaged);
      expect(journals.hasAny('v1'), isTrue);
      expect(quarantined(), hasLength(1));
      // Trying again works, and keeps both copies.
      await store().quarantine('v1', 'u9');
      expect(journals.hasAny('v1'), isFalse);
      expect(quarantined(), hasLength(2));
    });
  });
}
