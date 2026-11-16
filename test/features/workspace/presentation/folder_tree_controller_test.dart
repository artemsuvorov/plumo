import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';
import 'package:plumo/features/vaults/presentation/vault_list_view_model.dart';
import 'package:plumo/features/workspace/presentation/folder_tree_controller.dart';

import '../../../support/vault_fakes.dart';

VaultPath _p(String path) => VaultPath.parse(path);

void main() {
  late FakeVaultStorage storage;
  late FolderTreeController tree;

  setUp(() {
    storage = FakeVaultStorage();
    tree = FolderTreeController(NoteService(SerializedVaultStorage(storage)));
  });

  tearDown(() => tree.dispose());

  List<String> shown() => <String>[
    for (final TreeRow row in tree.rows) '${'  ' * row.depth}${row.path.name}',
  ];

  test('lists the root with folders first; folders expand on demand', () async {
    storage
      ..addFile('b.md')
      ..addFile('A/inner.md')
      ..addFile('A/Deep/deep.md')
      ..addFile('notes.txt');
    await tree.refresh();
    expect(shown(), <String>['A', 'b.md']);

    await tree.toggle(_p('A'));
    expect(shown(), <String>['A', '  Deep', '  inner.md', 'b.md']);

    await tree.toggle(_p('A'));
    expect(shown(), <String>['A', 'b.md']);
  });

  test('selecting a note reveals it', () async {
    storage.addFile('A/Deep/deep.md');
    await tree.refresh();

    await tree.select(_p('A/Deep/deep.md'));

    expect(shown(), <String>['A', '  Deep', '    deep.md']);
    expect(tree.selected, _p('A/Deep/deep.md'));
  });

  test(
    'new entries go into the selected folder or the note\'s folder',
    () async {
      storage
        ..addFolder('A')
        ..addFile('B/b.md');
      await tree.refresh();
      expect(tree.targetFolder, VaultPath.root);

      await tree.select(_p('A'));
      expect(tree.targetFolder, _p('A'));
      final VaultActionResult<VaultPath> note = await tree.createNote();
      expect((note as VaultActionDone<VaultPath>).value, _p('A/Untitled.md'));
      expect(tree.selected, _p('A/Untitled.md'));
      expect(shown(), contains('  Untitled.md'));

      await tree.select(_p('B/b.md'));
      expect(tree.targetFolder, _p('B'));
      final VaultActionResult<VaultPath> folder = await tree.createFolder();
      expect((folder as VaultActionDone<VaultPath>).value, _p('B/New folder'));
    },
  );

  test(
    'renaming a folder keeps it expanded and the selection inside it',
    () async {
      storage.addFile('Old/Inner/n.md');
      await tree.refresh();
      await tree.select(_p('Old/Inner/n.md'));

      final VaultActionResult<VaultPath> renamed = await tree.rename(
        _p('Old'),
        'New',
      );

      expect(renamed, isA<VaultActionDone<VaultPath>>());
      expect(tree.selected, _p('New/Inner/n.md'));
      expect(shown(), <String>['New', '  Inner', '    n.md']);
    },
  );

  test('deselecting sends new entries to the vault root', () async {
    storage.addFile('A/n.md');
    await tree.refresh();
    await tree.select(_p('A/n.md'));
    expect(tree.targetFolder, _p('A'));

    tree.clearSelection();

    expect(tree.selected, isNull);
    expect(tree.targetFolder, VaultPath.root);
  });

  test('collapseAll closes every folder', () async {
    storage.addFile('A/B/n.md');
    await tree.refresh();
    await tree.expand(_p('A/B'));

    tree.collapseAll();

    expect(shown(), <String>['A']);
  });

  test('a refused rename is reported and changes nothing', () async {
    storage
      ..addFile('a.md')
      ..addFile('b.md');
    await tree.refresh();

    final VaultActionResult<VaultPath> result = await tree.rename(
      _p('a.md'),
      'B',
    );

    expect(result, isA<VaultActionFailed<VaultPath>>());
    expect(shown(), <String>['a.md', 'b.md']);
  });

  test('moving reveals the entry in its new folder', () async {
    storage
      ..addFile('n.md')
      ..addFolder('Target');
    await tree.refresh();
    await tree.select(_p('n.md'));

    await tree.move(_p('n.md'), _p('Target'));

    expect(tree.selected, _p('Target/n.md'));
    expect(shown(), <String>['Target', '  n.md']);
  });

  test('deleting the selected folder clears the selection', () async {
    storage.addFile('A/n.md');
    await tree.refresh();
    await tree.select(_p('A/n.md'));

    await tree.delete(_p('A'));

    expect(tree.selected, isNull);
    expect(shown(), isEmpty);
  });

  test('a folder deleted outside the app is collapsed on refresh', () async {
    storage.addFile('A/n.md');
    await tree.refresh();
    await tree.expand(_p('A'));
    storage
      ..files.remove(_p('A/n.md'))
      ..folders.remove(_p('A'));

    await tree.refresh();

    expect(tree.isExpanded(_p('A')), isFalse);
    expect(shown(), isEmpty);
  });

  test('an unreadable vault is reported, not shown as empty', () async {
    storage.available = false;

    await tree.refresh();

    expect(tree.failure, isNotNull);
    expect(tree.loaded, isTrue);
  });

  test('a storage failure on create is reported', () async {
    await tree.refresh();
    storage.failMutations = const StorageIoFailure(null, 'disk full');

    final VaultActionResult<VaultPath> result = await tree.createNote();

    expect(
      (result as VaultActionFailed<VaultPath>).message,
      contains('disk full'),
    );
  });
}
