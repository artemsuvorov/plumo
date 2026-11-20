import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/links/application/link_offer_store.dart';
import 'package:plumo/features/links/application/relocated_links.dart';
import 'package:plumo/features/links/data/file_link_offer_store.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

PendingRelocation _pending(String id, {String? notChecked}) =>
    PendingRelocation(
      id: id,
      created: DateTime.utc(2026, 11, 21, 10),
      relocation: Relocation(
        from: VaultPath.parse('Work/Plan.md'),
        to: VaultPath.parse('Work/Roadmap.md'),
        notesBefore: <VaultPath>[
          VaultPath.parse('Work/Plan.md'),
          VaultPath.parse('a.md'),
        ],
      ),
      notChecked: notChecked,
    );

void main() {
  late Directory root;
  late FileLinkOfferStore store;

  setUp(() {
    root = Directory.systemTemp.createTempSync('plumo_offers_store');
    store = FileLinkOfferStore(
      Directory(p.join(root.path, 'link_offers')),
      now: () => DateTime.utc(2026, 11, 21, 12),
    );
  });

  tearDown(() => root.deleteSync(recursive: true));

  File file(String name) => File(p.join(root.path, 'link_offers', name));

  test('reads back what it saved', () async {
    await store.save('v1', <PendingRelocation>[
      _pending('1'),
      _pending('2', notChecked: 'Access denied'),
    ]);

    final LoadedRelocations loaded = await store.load('v1');
    expect(loaded.problem, isNull);
    expect(loaded.pending.map((PendingRelocation r) => r.id), <String>[
      '1',
      '2',
    ]);
    final Relocation r = loaded.pending.first.relocation;
    expect(r.from, VaultPath.parse('Work/Plan.md'));
    expect(r.to, VaultPath.parse('Work/Roadmap.md'));
    expect(r.notesBefore, <VaultPath>[
      VaultPath.parse('Work/Plan.md'),
      VaultPath.parse('a.md'),
    ]);
    expect(loaded.pending.last.notChecked, 'Access denied');
    expect((await store.load('v2')).pending, isEmpty);
  });

  test('saving none deletes the file', () async {
    await store.save('v1', <PendingRelocation>[_pending('1')]);
    await store.save('v1', const <PendingRelocation>[]);
    expect(file('v1.json').existsSync(), isFalse);
  });

  test(
    'an unreadable file is moved aside unchanged, never overwritten',
    () async {
      file('v1.json')
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[0x7B, 0xFF, 0x00]);
      // A name already taken is not reused.
      file('v1.unreadable.20261121T120000000Z.json').writeAsStringSync('older');

      final LoadedRelocations loaded = await store.load('v1');

      expect(loaded.pending, isEmpty);
      expect(loaded.problem, contains('could not be read'));
      expect(
        loaded.problem,
        contains('v1.unreadable.20261121T120000000Z-1.json'),
      );
      expect(
        file('v1.unreadable.20261121T120000000Z-1.json').readAsBytesSync(),
        <int>[0x7B, 0xFF, 0x00],
      );
      expect(
        file('v1.unreadable.20261121T120000000Z.json').readAsStringSync(),
        'older',
      );
      expect(file('v1.json').existsSync(), isFalse);

      // Saving later starts a new file and keeps the copy.
      await store.save('v1', <PendingRelocation>[_pending('3')]);
      expect((await store.load('v1')).pending.single.id, '3');
      expect(
        file('v1.unreadable.20261121T120000000Z-1.json').existsSync(),
        isTrue,
      );
    },
  );

  test('a save never replaces an unreadable file', () async {
    file('v1.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"format":9}');
    await store.save('v1', <PendingRelocation>[_pending('1')]);

    expect((await store.load('v1')).pending.single.id, '1');
    final List<String> kept = <String>[
      for (final FileSystemEntity e in Directory(
        p.join(root.path, 'link_offers'),
      ).listSync())
        if (p.basename(e.path).contains('unreadable'))
          (e as File).readAsStringSync(),
    ];
    expect(kept, <String>['{"format":9}']);
  });

  test('a save that fails says so', () async {
    // A folder where the file should be.
    Directory(p.join(root.path, 'link_offers', 'v1.json'))
        .createSync(recursive: true);
    await expectLater(
      store.save('v1', <PendingRelocation>[_pending('1')]),
      throwsA(isA<OfferSaveFailed>()),
    );
  });

  test('a removed vault\'s offers are deleted; others stay', () async {
    await store.save('v1', <PendingRelocation>[_pending('1')]);
    await store.save('v2', <PendingRelocation>[_pending('1')]);
    file('v1.unreadable.x.json').writeAsStringSync('x');

    store.forget(const VaultId('v1'));
    expect(file('v1.json').existsSync(), isFalse);
    expect(file('v1.unreadable.x.json').existsSync(), isFalse);
    expect(file('v2.json').existsSync(), isTrue);

    await store.save('v3', <PendingRelocation>[_pending('1')]);
    store.sweep(<VaultId>{const VaultId('v2')});
    expect(file('v2.json').existsSync(), isTrue);
    expect(file('v3.json').existsSync(), isFalse);
  });
}
