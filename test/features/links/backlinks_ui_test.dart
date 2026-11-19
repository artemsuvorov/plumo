import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/app/plumo_app.dart';
import 'package:plumo/features/index/application/in_process_vault_index.dart';
import 'package:plumo/features/index/application/vault_index.dart';
import 'package:plumo/features/index/application/vault_indexer.dart';
import 'package:plumo/features/index/data/sqlite_index_store.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/notes/presentation/note_editor_page.dart';
import 'package:plumo/features/notes/presentation/note_pane.dart';
import 'package:plumo/features/search/application/note_catalog.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/workspace/domain/workspace_layout_store.dart';
import 'package:plumo/features/workspace/domain/workspace_snapshot.dart';

import '../../support/plumo_test_theme.dart';
import '../../support/vault_fakes.dart';

void main() {
  final TargetPlatformVariant desktop = TargetPlatformVariant.only(
    TargetPlatform.windows,
  );

  late Directory dir;
  // Created inside each test, so that its futures belong to the test's
  // fake-async zone; made in setUp, they never complete there.
  ({
    VaultService service,
    InMemoryVaultRegistry registry,
    FakeVaultLocations locations,
  })?
  current;
  ({
    VaultService service,
    InMemoryVaultRegistry registry,
    FakeVaultLocations locations,
  })
  fakes() => current ??= fakeVaultService();
  final List<VaultIndex> indexes = <VaultIndex>[];

  setUp(() {
    dir = Directory.systemTemp.createTempSync('plumo_backlinks_ui_');
    current = null;
    indexes.clear();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  /// The app's index for each vault, run in-process over the fake files.
  Future<NoteCatalog> openIndex(
    Vault vault,
    String rootPath,
    SerializedVaultStorage storage,
  ) async {
    final File file = File(p.join(dir.path, '${vault.id.value}.sqlite'));
    final InProcessVaultIndex index = InProcessVaultIndex(
      VaultIndexer(
        storage: storage,
        openStore: () => SqliteIndexStore.open(file),
        deleteStore: () => SqliteIndexStore.deleteFiles(file),
        isCorruption: isCorruption,
        retryDelay: Duration.zero,
      ),
      fallback: WalkingNoteCatalog(storage),
    );
    storage.changes.listen(index.notify);
    await index.indexer.open();
    indexes.add(index);
    return index;
  }

  Future<FakeVaultStorage> givenVault(String name) async {
    final Vault vault = await fakes().service.createVault(name);
    await fakes().service.openVault(vault.id);
    return fakes().locations.folder(vault.location);
  }

  Future<void> pumpWorkspace(
    WidgetTester tester, {
    WorkspaceLayoutStore? layoutStore,
  }) async {
    tester.view.physicalSize = const Size(1400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      PlumoApp(
        key: UniqueKey(),
        vaultService: fakes().service,
        layout: AppLayout.workspace,
        layoutStore: layoutStore,
        openCatalog: openIndex,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> toggleBacklinks(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  /// Text in the backlinks panel, found through its rich text.
  Finder inPanel(String text) => find.textContaining(text, findRichText: true);

  testWidgets('the panel lists the notes linking to the active note, and '
      'follows edits', (tester) async {
    (await givenVault('Work'))
      ..addFile('Target.md', '# Target')
      ..addFile('Source.md', 'Read [[Target]] first.')
      ..addFolder('Later')
      ..addFile('Later/Other.md', 'nothing yet');
    await pumpWorkspace(tester);
    await tester.tap(find.text('Target'));
    await tester.pumpAndSettle();
    expect(find.text('Backlinks'), findsNothing, reason: 'hidden at first');

    await tester.tap(find.byTooltip('Show backlinks'));
    await tester.pumpAndSettle();
    expect(find.text('Backlinks'), findsOne);
    expect(find.text('1 link from 1 note'), findsOne);
    expect(inPanel('Read Target first.'), findsOne);

    // An edit elsewhere adds a link once it is saved and indexed.
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Other'));
    await tester.pumpAndSettle();
    expect(find.text('No other notes link here.'), findsOne);
    await tester.enterText(
      find.descendant(
        of: find.byType(NotePane),
        matching: find.byType(EditableText),
      ),
      'See [[target]] too.',
    );
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Target'));
    await tester.pumpAndSettle();

    expect(find.text('2 links from 2 notes'), findsOne);
    expect(find.text('Later'), findsWidgets, reason: 'the source folder');
    expect(inPanel('See target too.'), findsOne);

    // A backlink opens its note.
    await tester.tap(inPanel('Read Target first.'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Close Source'), findsOne);
    for (final VaultIndex index in indexes) {
      await index.close();
    }
  }, variant: desktop);

  testWidgets('an ambiguous link is listed under each note and marked', (
    tester,
  ) async {
    (await givenVault('Work'))
      ..addFolder('A')
      ..addFile('A/Plan.md', 'a')
      ..addFolder('B')
      ..addFile('B/Plan.md', 'b')
      ..addFile('Home.md', 'Next: [[Plan]].');
    await pumpWorkspace(tester);
    await tester.tap(find.text('A'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Plan'));
    await tester.pumpAndSettle();
    await toggleBacklinks(tester);

    expect(inPanel('Next: Plan.'), findsOne);
    expect(find.text('Ambiguous: may also mean B/Plan'), findsOne);
    for (final VaultIndex index in indexes) {
      await index.close();
    }
  }, variant: desktop);

  testWidgets('the panel is resized and hidden, and kept with the layout', (
    tester,
  ) async {
    (await givenVault('Work')).addFile('Target.md', '# Target');
    final InMemoryWorkspaceLayoutStore store = InMemoryWorkspaceLayoutStore();
    await pumpWorkspace(tester, layoutStore: store);
    await tester.tap(find.text('Target'));
    await tester.pumpAndSettle();
    await toggleBacklinks(tester);

    final Finder handle = find.bySemanticsLabel('Resize backlinks');
    final double before = tester.getSize(find.text('Backlinks')).width;
    expect(before, greaterThan(0));
    final Offset start = tester.getCenter(handle);
    await tester.dragFrom(
      start,
      const Offset(-60, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    WorkspaceSnapshot saved = store.saved.values.single;
    expect(saved.panelVisible, isTrue);
    expect(saved.panelWidth, 360);

    // A restart finds the panel as it was.
    await pumpWorkspace(tester, layoutStore: store);
    expect(find.text('Backlinks'), findsOne);
    await tester.tap(find.byTooltip('Hide backlinks'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    saved = store.saved.values.single;
    expect(saved.panelVisible, isFalse);
    expect(find.byTooltip('Show backlinks'), findsOne);
    for (final VaultIndex index in indexes) {
      await index.close();
    }
  }, variant: desktop);

  testWidgets('Android: a sheet lists backlinks and opens one', (tester) async {
    final FakeVaultStorage disk = FakeVaultStorage()
      ..addFile('Plan.md', '# Plan')
      ..addFolder('Old')
      ..addFile('Old/Plan.md', 'old')
      ..addFile('Home.md', 'Start with [[Plan]] today.')
      ..addFile('Diary.md', 'Followed [[/Plan|the plan]].');
    final SerializedVaultStorage storage = SerializedVaultStorage(disk);
    final NoteService notes = NoteService(
      storage,
      catalog: await openIndex(
        const Vault(
          id: VaultId('aa'),
          name: 'Phone',
          location: AppVaultLocation('Phone'),
        ),
        '',
        storage,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: NoteEditorPage(
          notes: notes,
          path: VaultPath.parse('Plan.md'),
          initialMode: EditorMode.reading,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Backlinks'));
    await tester.pumpAndSettle();

    expect(find.text('Backlinks to Plan'), findsOne);
    expect(find.text('2 links from 2 notes'), findsOne);
    expect(inPanel('Followed the plan.'), findsOne);
    expect(inPanel('Start with Plan today.'), findsOne);
    expect(find.text('Ambiguous: may also mean Old/Plan'), findsOne);

    await tester.tap(inPanel('Followed the plan.'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<NoteEditorPage>(find.byType(NoteEditorPage)).path,
      VaultPath.parse('Diary.md'),
    );
    for (final VaultIndex index in indexes) {
      await index.close();
    }
  });
}
