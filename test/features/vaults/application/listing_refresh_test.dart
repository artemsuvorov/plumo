import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/vaults/application/listing_refresh.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_change.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';
import 'package:plumo/features/vaults/presentation/vault_browser_view_model.dart';
import 'package:plumo/features/workspace/presentation/folder_tree_controller.dart';

import '../../../support/vault_fakes.dart';

VaultPath _p(String path) => VaultPath.parse(path);

/// Listings follow their vault's storage (F7 of the owner's manual
/// testing, 2026-11-29): whatever writes through the vault's queue, a note
/// created from a wiki link or files sync wrote, shows without a manual
/// refresh, on Windows' tree and Android's folder screen alike.
void main() {
  group('changesListing', () {
    bool listedIn(Set<String> names, VaultPath e) =>
        names.contains(e.toString());

    test('a new entry, directly or deeper inside a new folder, appears', () {
      bool listed(VaultPath e) => listedIn(<String>{'A', 'b.md'}, e);
      expect(
        changesListing(FileWritten(_p('c.md')), VaultPath.root, listed),
        isTrue,
      );
      expect(
        changesListing(FileWritten(_p('New/x.md')), VaultPath.root, listed),
        isTrue,
      );
      expect(
        changesListing(FileWritten(_p('b.md')), VaultPath.root, listed),
        isFalse,
        reason: 'a save of a listed note changes no listing',
      );
      expect(
        changesListing(FileWritten(_p('A/x.md')), VaultPath.root, listed),
        isFalse,
        reason: 'inside a listed folder, not in this listing',
      );
    });

    test('a listed entry deleted or moved away goes', () {
      bool listed(VaultPath e) => listedIn(<String>{'A', 'b.md'}, e);
      expect(
        changesListing(EntryDeleted(_p('b.md')), VaultPath.root, listed),
        isTrue,
      );
      expect(
        changesListing(
          EntryMoved(_p('b.md'), _p('A/b.md')),
          VaultPath.root,
          listed,
        ),
        isTrue,
      );
      expect(
        changesListing(EntryDeleted(_p('A/x.md')), VaultPath.root, listed),
        isFalse,
      );
    });
  });

  test('refreshes never overlap, and a burst ends in one more', () async {
    final StreamController<VaultChange> changes =
        StreamController<VaultChange>.broadcast(sync: true);
    final Completer<void> first = Completer<void>();
    int runs = 0;
    final ListingRefresh r = ListingRefresh(
      changes.stream,
      affects: (_) => true,
      refresh: () async {
        runs++;
        if (runs == 1) {
          await first.future;
        }
      },
    );
    for (int i = 0; i < 20; i++) {
      changes.add(FileWritten(_p('n$i.md')));
    }
    expect(runs, 1);
    first.complete();
    await pumpEventQueue();
    expect(runs, 2);
    await r.close();
    await changes.close();
  });

  group('the tree and the folder screen follow the storage', () {
    late FakeVaultStorage storage;
    late NoteService notes;

    setUp(() {
      storage = FakeVaultStorage()..addFile('Plan.md');
      notes = NoteService(SerializedVaultStorage(storage));
    });

    test('a note created from a wiki link shows in the tree', () async {
      final FolderTreeController tree = FolderTreeController(notes);
      addTearDown(tree.dispose);
      await tree.refresh();
      await notes.createNoteAt(_p('Ideas/Linked.md'));
      await pumpEventQueue();
      expect(tree.rows.map((TreeRow r) => r.path.toString()), <String>[
        'Ideas',
        'Plan.md',
      ]);
      await tree.toggle(_p('Ideas'));
      await notes.createNoteAt(_p('Ideas/Second.md'));
      await pumpEventQueue();
      expect(tree.rows.map((TreeRow r) => r.path.toString()), <String>[
        'Ideas',
        'Ideas/Linked.md',
        'Ideas/Second.md',
        'Plan.md',
      ]);
    });

    test('writes and deletions through the vault queue show on the '
        'folder screen', () async {
      final VaultBrowserViewModel screen = VaultBrowserViewModel(
        notes,
        VaultPath.root,
      );
      addTearDown(screen.dispose);
      await screen.load();
      // As sync writes: through the vault's queue, not the screen.
      await notes.storage.writeText(_p('Arrived.md'), 'x', overwrite: false);
      await pumpEventQueue();
      List<String> names() => <String>[
        for (final VaultEntry e in (screen.state as VaultBrowserLoaded).entries)
          e.path.name,
      ];
      expect(names(), <String>['Arrived.md', 'Plan.md']);
      await notes.storage.delete(_p('Plan.md'), recursive: false);
      await pumpEventQueue();
      expect(names(), <String>['Arrived.md']);
    });
  });
}
