import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/app/plumo_app.dart';
import 'package:plumo/design/design.dart';
import 'package:plumo/features/links/application/link_update_journals.dart';
import 'package:plumo/features/links/application/link_update_plan.dart';
import 'package:plumo/features/links/application/link_updater.dart';
import 'package:plumo/features/markdown/domain/wiki_link_locator.dart';
import 'package:plumo/features/markdown/presentation/markdown_view.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/notes/presentation/find_bar.dart';
import 'package:plumo/features/notes/presentation/note_pane.dart';
import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';
import 'package:plumo/features/workspace/presentation/folder_tree_view.dart';
import 'package:plumo/features/workspace/domain/workspace_layout_store.dart';
import 'package:plumo/features/workspace/domain/workspace_snapshot.dart';
import 'package:plumo/features/search/presentation/note_search.dart';
import 'package:plumo/features/search/presentation/search_panel.dart';
import 'package:plumo/features/workspace/presentation/note_tab_strip.dart';
import 'package:plumo/features/vaults/domain/vault_locations.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../../support/memory_link_update_journals.dart';
import '../../../support/test_index.dart';
import '../../../support/vault_fakes.dart';

void main() {
  // Built lazily inside each test body: futures created in setUp belong to
  // a zone the widget tester's fake async does not drive.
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

  // Desktop density and the workspace, as on Windows.
  final TargetPlatformVariant desktop = TargetPlatformVariant.only(
    TargetPlatform.windows,
  );

  /// Creates a vault (opened before, so the workspace reopens it) and
  /// returns its storage to put files in.
  Future<FakeVaultStorage> givenVault(
    WidgetTester tester,
    String name, {
    bool opened = true,
  }) async {
    final Vault vault = await fakes().service.createVault(name);
    if (opened) {
      await fakes().service.openVault(vault.id);
    }
    return fakes().locations.folder(vault.location);
  }

  Future<void> pumpWorkspace(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
    WorkspaceLayoutStore? layoutStore,
    TestIndexes? index,
    LinkUpdateJournals? linkJournals,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      PlumoApp(
        // A new app each time, as after a restart.
        key: UniqueKey(),
        vaultService: fakes().service,
        layout: AppLayout.workspace,
        layoutStore: layoutStore,
        openCatalog: index?.open,
        linkJournals: linkJournals,
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder nameField() => find.descendant(
    of: find.byType(InlineNameField),
    matching: find.byType(EditableText),
  );

  Future<void> typeName(WidgetTester tester, String name) async {
    await tester.enterText(nameField(), name);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  // The tooltips name the destination, such as "New note in Projects".
  Finder newNote() => find.byTooltip(RegExp('^New note in '));
  Finder newFolder() => find.byTooltip(RegExp('^New folder in '));

  Finder inTree(String text) => find.descendant(
    of: find.byType(FolderTreeView),
    matching: find.text(text),
  );

  Finder inSwitcher(String text) => find.descendant(
    of: find.byTooltip('Switch vault'),
    matching: find.text(text),
  );

  Finder editor() => find.descendant(
    of: find.byType(NotePane),
    matching: find.byType(EditableText),
  );

  Future<void> chooseAction(
    WidgetTester tester,
    String fileName,
    String action,
  ) async {
    await tester.tap(find.byTooltip('Actions for $fileName'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(action));
    await tester.pumpAndSettle();
  }

  setUp(() => current = null);

  testWidgets('without a vault, one is created in place and opened', (
    tester,
  ) async {
    await pumpWorkspace(tester);
    expect(find.text('Open a vault to start, or create one.'), findsOne);

    // One way to create a vault: the switcher does not repeat it.
    await tester.tap(find.byTooltip('Switch vault'));
    await tester.pumpAndSettle();
    expect(find.text('New vault'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Create a vault'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await typeName(tester, 'Personal');

    expect(find.byTooltip('Switch vault'), findsOne);
    expect(inSwitcher('Personal'), findsOne);
    expect(find.text('This vault is empty.'), findsOne);
    expect(find.text('No note is open'), findsOne);
  }, variant: desktop);

  testWidgets('starts in the vault used last, with its tree', (tester) async {
    (await givenVault(tester, 'Old', opened: false)).addFile('old.md');
    (await givenVault(tester, 'Work')).addFile('Projects/Plan.md');
    await pumpWorkspace(tester);

    expect(inSwitcher('Work'), findsOne);
    expect(inTree('Projects'), findsOne);
    expect(find.text('Plan'), findsNothing, reason: 'folders start closed');

    await tester.tap(find.text('Projects'));
    await tester.pumpAndSettle();
    expect(find.text('Plan'), findsOne);
  }, variant: desktop);

  testWidgets('New note opens Untitled beside the tree, with no dialog', (
    tester,
  ) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    await pumpWorkspace(tester);

    await tester.tap(newNote());
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(NotePane), findsOne);
    expect(storage.textOf('Untitled.md'), '');
    expect(find.text('Untitled'), findsNWidgets(2), reason: 'tree and title');
    expect(find.text('0 words'), findsOne, reason: 'status bar');

    await tester.enterText(editor(), 'Three little words');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('3 words'), findsOne);
    expect(find.text('Saved'), findsOne);
    expect(storage.textOf('Untitled.md'), 'Three little words');
  }, variant: desktop);

  testWidgets('the title renames the note and the tree follows', (
    tester,
  ) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    await pumpWorkspace(tester);
    await tester.tap(newNote());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Rename note'));
    await tester.pumpAndSettle();
    await typeName(tester, 'Ideas');

    expect(storage.textOf('Ideas.md'), '');
    expect(find.text('Ideas'), findsNWidgets(2));
    expect(find.text('Untitled'), findsNothing);
  }, variant: desktop);

  testWidgets('notes open in tabs, and each keeps its text and mode', (
    tester,
  ) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage
      ..addFile('a.md', 'alpha')
      ..addFile('b.md', 'beta');
    await pumpWorkspace(tester);

    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    await tester.enterText(editor(), 'alpha edited');
    await tester.tap(find.byTooltip('Read'));
    await tester.pumpAndSettle();

    await tester.tap(inTree('b'));
    await tester.pumpAndSettle();
    expect(find.text('beta'), findsOne);
    // Still a tab: marked as unsaved until autosave has run.
    expect(find.byTooltip('Unsaved changes'), findsOne);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(storage.textOf('a.md'), 'alpha edited', reason: 'autosaved');
    expect(find.byTooltip('Close a'), findsOne);

    // Back to the first tab: same text, still reading.
    await tester.tap(find.byTooltip('a'));
    await tester.pumpAndSettle();
    expect(find.text('alpha edited'), findsOne);
    expect(find.byTooltip('Edit'), findsOne);
  }, variant: desktop);

  testWidgets('closing a tab that cannot be saved asks first', (tester) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage.addFile('a.md', 'alpha');
    await pumpWorkspace(tester);
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    storage.failMutations = const StorageIoFailure(null, 'disk full');
    await tester.enterText(editor(), 'unsaved');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Not saved'), findsNothing, reason: 'active tab');

    await tester.tap(find.byTooltip('Close a'));
    await tester.pumpAndSettle();
    expect(find.text('Your changes are not saved'), findsOne);
    await tester.tap(find.text('Stay'));
    await tester.pumpAndSettle();

    expect(find.text('unsaved'), findsOne);
    expect(find.byTooltip('Close a'), findsOne);
  }, variant: desktop);

  testWidgets('Settings cover the tabs, which stay open behind them', (
    tester,
  ) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage.addFile('a.md', 'alpha');
    await pumpWorkspace(tester);
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    storage.failMutations = const StorageIoFailure(null, 'disk full');
    await tester.enterText(editor(), 'unsaved');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Your changes are not saved'), findsNothing);
    expect(find.text('Theme'), findsOne);
    expect(find.byType(NoteTabStrip), findsNothing);

    await tester.tap(find.byTooltip('Close settings'));
    await tester.pumpAndSettle();
    expect(find.text('unsaved'), findsOne);
  }, variant: desktop);

  testWidgets('closing a tab saves it; Ctrl+W closes the active tab', (
    tester,
  ) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage.addFile('a.md', 'alpha');
    await pumpWorkspace(tester);
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    await tester.enterText(editor(), 'typed just now');

    await tester.tap(find.byTooltip('Close a'));
    await tester.pumpAndSettle();
    expect(find.byType(NotePane), findsNothing);
    expect(storage.textOf('a.md'), 'typed just now');
    expect(find.byType(NoteTabStrip), findsNothing, reason: 'no empty strip');

    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(NotePane), findsNothing);
    expect(find.text('No note is open'), findsOne);
  }, variant: desktop);

  testWidgets('tabs: Ctrl+Tab cycles, Ctrl+Shift+T reopens, middle click '
      'closes', (tester) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage
      ..addFile('a.md', 'alpha')
      ..addFile('b.md', 'beta');
    await pumpWorkspace(tester);
    await tester.tap(inTree('a'));
    await tester.pumpAndSettle();
    await tester.tap(inTree('b'));
    await tester.pumpAndSettle();

    Future<void> keys(
      List<LogicalKeyboardKey> held,
      LogicalKeyboardKey key,
    ) async {
      for (final LogicalKeyboardKey k in held) {
        await tester.sendKeyDownEvent(k);
      }
      await tester.sendKeyEvent(key);
      for (final LogicalKeyboardKey k in held.reversed) {
        await tester.sendKeyUpEvent(k);
      }
      await tester.pumpAndSettle();
    }

    await keys(<LogicalKeyboardKey>[
      LogicalKeyboardKey.controlLeft,
    ], LogicalKeyboardKey.tab);
    expect(find.text('alpha'), findsOne);

    // Middle click on the inactive tab b closes it.
    final TestGesture middle = await tester.startGesture(
      tester.getCenter(find.byTooltip('b')),
      kind: PointerDeviceKind.mouse,
      buttons: kMiddleMouseButton,
    );
    await middle.up();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Close b'), findsNothing);

    await keys(<LogicalKeyboardKey>[
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.shiftLeft,
    ], LogicalKeyboardKey.keyT);
    expect(find.text('beta'), findsOne, reason: 'reopened and active');
  }, variant: desktop);

  testWidgets('a tab is dragged to another place', (tester) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage
      ..addFile('a.md', 'alpha')
      ..addFile('b.md', 'beta')
      ..addFile('c.md', 'gamma');
    await pumpWorkspace(tester);
    for (final String note in <String>['a', 'b', 'c']) {
      await tester.tap(inTree(note));
      await tester.pumpAndSettle();
    }
    double xOf(String title) => tester
        .getCenter(
          find.descendant(
            of: find.byType(NoteTabStrip),
            matching: find.text(title),
          ),
        )
        .dx;
    expect(xOf('a') < xOf('b') && xOf('b') < xOf('c'), isTrue);

    final TestGesture drag = await tester.startGesture(
      tester.getCenter(
        find.descendant(
          of: find.byType(NoteTabStrip),
          matching: find.text('c'),
        ),
      ),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(-20, 0));
    await tester.pump();
    await drag.moveTo(
      tester.getCenter(
        find.descendant(
          of: find.byType(NoteTabStrip),
          matching: find.text('a'),
        ),
      ),
    );
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();

    expect(xOf('c') < xOf('a'), isTrue);
  }, variant: desktop);

  testWidgets('the active tab renames its note in place', (tester) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage.addFile('a.md', 'alpha');
    await pumpWorkspace(tester);
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Rename note'));
    await tester.pumpAndSettle();
    await typeName(tester, 'Ideas');

    expect(storage.textOf('Ideas.md'), 'alpha');
    expect(find.byTooltip('Close Ideas'), findsOne);
    expect(inTree('Ideas'), findsOne);
  }, variant: desktop);

  testWidgets('a deleted note loses its tab', (tester) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage
      ..addFile('Projects/a.md', 'alpha')
      ..addFile('b.md', 'beta');
    await pumpWorkspace(tester);
    await tester.tap(find.text('Projects'));
    await tester.pumpAndSettle();
    await tester.tap(inTree('a'));
    await tester.pumpAndSettle();
    await tester.tap(inTree('b'));
    await tester.pumpAndSettle();

    await chooseAction(tester, 'Projects', 'Delete');
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Close a'), findsNothing);
    expect(find.byTooltip('Close b'), findsOne);
  }, variant: desktop);

  testWidgets('New folder is named in the tree; notes go into it', (
    tester,
  ) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    await pumpWorkspace(tester);

    await tester.tap(newFolder());
    await tester.pumpAndSettle();
    await typeName(tester, 'Projects');
    expect(inTree('Projects'), findsOne);

    await tester.tap(newNote());
    await tester.pumpAndSettle();
    expect(storage.textOf('Projects/Untitled.md'), '');
  }, variant: desktop);

  testWidgets('the highlighted row is where new notes go', (tester) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage
      ..addFile('Projects/plan.md', 'plan')
      ..addFolder('Archive');
    await pumpWorkspace(tester);

    // A selected note: the new note goes beside it.
    await tester.tap(find.text('Projects'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('plan'));
    await tester.pumpAndSettle();
    await tester.tap(newNote());
    await tester.pumpAndSettle();
    expect(storage.textOf('Projects/Untitled.md'), '');

    // A selected folder: inside it, even with a note open elsewhere.
    await tester.tap(find.text('Archive'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('New note in Archive'), findsOne);
    await tester.tap(newNote());
    await tester.pumpAndSettle();
    expect(storage.textOf('Archive/Untitled.md'), '');

    // Nothing selected (click below the rows): the vault root.
    await tester.tapAt(
      tester.getBottomLeft(find.byType(FolderTreeView)) + const Offset(40, -40),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('New note in Work'), findsOne, reason: 'vault root');
    await tester.tap(newNote());
    await tester.pumpAndSettle();
    expect(storage.textOf('Untitled.md'), '');
  }, variant: desktop);

  testWidgets('row menus have icons, groups, and compact rows', (tester) async {
    (await givenVault(tester, 'Work')).addFolder('Projects');
    await pumpWorkspace(tester);

    await tester.tap(find.byTooltip('Actions for Projects'));
    await tester.pumpAndSettle();

    for (final IconData icon in <IconData>[
      PlumoIcons.newNote,
      PlumoIcons.newFolder,
      PlumoIcons.rename,
      PlumoIcons.move,
      PlumoIcons.copy,
      PlumoIcons.reveal,
      PlumoIcons.delete,
    ]) {
      expect(find.byIcon(icon), findsWidgets);
    }
    expect(find.byType(PopupMenuDivider), findsNWidgets(3));
    final double rowHeight = tester
        .getSize(
          find
              .ancestor(of: find.text('Rename'), matching: find.byType(InkWell))
              .first,
        )
        .height;
    expect(rowHeight, PlumoDensity.compact.rowHeight);
  }, variant: desktop);

  testWidgets('the more button of a row stays while its menu is open', (
    tester,
  ) async {
    (await givenVault(tester, 'Work')).addFolder('Projects');
    await pumpWorkspace(tester);
    double opacity() => tester
        .widget<Opacity>(
          find.ancestor(
            of: find.byTooltip('Actions for Projects'),
            matching: find.byType(Opacity),
          ),
        )
        .opacity;
    expect(opacity(), 0, reason: 'hidden until hovered or selected');

    await tester.tap(find.byTooltip('Actions for Projects'));
    await tester.pumpAndSettle();
    expect(opacity(), 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(opacity(), 0);
  }, variant: desktop);

  testWidgets('entries are renamed in place from their menu', (tester) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage.addFile('Old.md', 'text');
    await pumpWorkspace(tester);

    await chooseAction(tester, 'Old.md', 'Rename');
    expect(find.byType(AlertDialog), findsNothing);
    await typeName(tester, 'New');

    expect(storage.textOf('New.md'), 'text');
    expect(find.text('New'), findsOne);
  }, variant: desktop);

  testWidgets('deleting the open note closes it', (tester) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage.addFile('Gone.md', 'bye');
    await pumpWorkspace(tester);
    await tester.tap(find.text('Gone'));
    await tester.pumpAndSettle();

    await chooseAction(tester, 'Gone.md', 'Delete');
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await tester.pumpAndSettle();

    expect(storage.textOf('Gone.md'), isNull);
    expect(find.byType(NotePane), findsNothing);
    expect(find.text('No note is open'), findsOne);
  }, variant: desktop);

  testWidgets('the switcher opens another vault', (tester) async {
    (await givenVault(tester, 'Home', opened: false)).addFile('home.md');
    await givenVault(tester, 'Work');
    await pumpWorkspace(tester);

    await tester.tap(find.byTooltip('Switch vault'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();

    expect(find.text('home'), findsOne);
  }, variant: desktop);

  testWidgets('Ctrl+B hides and shows the sidebar', (tester) async {
    await givenVault(tester, 'Work');
    await pumpWorkspace(tester);
    expect(newNote(), findsOne);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(newNote(), findsNothing);

    await tester.tap(find.byTooltip('Show sidebar'));
    await tester.pumpAndSettle();
    expect(newNote(), findsOne);
  }, variant: desktop);

  testWidgets('on a narrow window the sidebar is an overlay', (tester) async {
    (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
    await pumpWorkspace(tester, size: const Size(600, 800));
    expect(newNote(), findsNothing);

    await tester.tap(find.byTooltip('Show sidebar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();

    expect(find.text('alpha'), findsOne);
    expect(newNote(), findsNothing, reason: 'overlay closed');
  }, variant: desktop);

  testWidgets('the Settings strip and the status bar line up', (tester) async {
    (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
    await pumpWorkspace(tester);
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();

    final List<Rect> strips = tester
        .widgetList<BarStrip>(find.byType(BarStrip))
        .map((BarStrip s) => tester.getRect(find.byWidget(s)))
        .toList();
    expect(strips, hasLength(2));
    expect(strips[0].top, strips[1].top);
    expect(strips[0].height, strips[1].height);
  }, variant: desktop);

  testWidgets('Settings and the note title are large targets', (tester) async {
    (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
    await pumpWorkspace(tester);
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    final PlumoDensity density = PlumoDensity.compact;

    final Rect settings = tester.getRect(
      find.ancestor(of: find.text('Settings'), matching: find.byType(InkWell)),
    );
    expect(settings.height, greaterThanOrEqualTo(density.statusBarHeight));
    // Hover ink needs a Material inside the strip; under the strip's own
    // tone it would never show.
    expect(
      find.descendant(
        of: find.byType(BarStrip),
        matching: find.ancestor(
          of: find.text('Settings'),
          matching: find.byType(Material),
        ),
      ),
      findsWidgets,
    );
    expect(settings.width, greaterThan(200), reason: 'the whole strip');

    // The active tab is the title; the whole tab is the rename target.
    final Rect title = tester.getRect(find.byTooltip('Rename note'));
    expect(title.height, greaterThanOrEqualTo(density.tabHeight));
    expect(title.width, greaterThanOrEqualTo(96));
  }, variant: desktop);

  testWidgets('shortcuts still work after the focused editor goes away', (
    tester,
  ) async {
    (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
    await pumpWorkspace(tester);
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    await tester.tap(editor());
    await tester.pumpAndSettle();

    // Settings replace the focused editor; Escape must still reach the
    // workspace.
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Theme'), findsNothing);

    // Closing the note: Ctrl+B still toggles the sidebar.
    await tester.tap(editor());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close a'));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(newNote(), findsNothing);
  }, variant: desktop);

  testWidgets('an interrupted link update is offered when the vault opens', (
    tester,
  ) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage.addFile('a.md', '[[Plan]]\n');
    final Vault vault = (await fakes().service.listVaults()).single.vault;
    final MemoryLinkUpdateJournals journals = MemoryLinkUpdateJournals();
    final LinkUpdater updater = LinkUpdater(
      storage: SerializedVaultStorage(storage),
      journals: journals,
      vault: vault.id.value,
      checkpoint: (String step) async {
        if (step == 'note:a.md') {
          throw const FileSystemException('crash');
        }
      },
    );
    final LinkUpdatePlan plan = await updater.plan(
      description: 'Rename Plan to Roadmap',
      notes: <VaultPath>[VaultPath.parse('a.md')],
      newTargetOf: (VaultPath n, LocatedWikiLink l) => 'Roadmap',
    );
    await expectLater(updater.apply(plan), throwsA(isA<FileSystemException>()));

    await pumpWorkspace(tester, linkJournals: journals);

    expect(find.textContaining('A link update was interrupted'), findsOne);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Finish'));
    await tester.pumpAndSettle();
    expect(storage.textOf('a.md'), '[[Roadmap]]\n');
  }, variant: desktop);

  testWidgets('Ctrl+F finds in the active note from the tree', (tester) async {
    (await givenVault(tester, 'Work')).addFile('a.md', 'alpha alpha');
    await pumpWorkspace(tester);
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    // The keyboard is in the tree, not in the note.
    await tester.tap(inTree('a'));
    await tester.pumpAndSettle();
    expect(find.byType(FindBar), findsNothing);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(FindBar), findsOne);

    await tester.enterText(
      find.descendant(
        of: find.byType(FindBar),
        matching: find.byType(TextField),
      ),
      'alpha',
    );
    await tester.pumpAndSettle();
    expect(find.text('1 of 2'), findsOne);
  }, variant: desktop);

  testWidgets('Settings opens in the main area and closes', (tester) async {
    await givenVault(tester, 'Work');
    await pumpWorkspace(tester);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Theme'), findsOne);

    await tester.tap(find.byTooltip('Close settings'));
    await tester.pumpAndSettle();
    expect(find.text('Theme'), findsNothing);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Theme'), findsNothing, reason: 'Escape closes too');
  }, variant: desktop);

  group('splits', () {
    Future<void> openTab(WidgetTester tester, String title) async {
      await tester.tap(inTree(title));
      await tester.pumpAndSettle();
    }

    Future<void> tabMenu(
      WidgetTester tester,
      String title,
      String action,
    ) async {
      final TestGesture right = await tester.startGesture(
        tester.getCenter(
          find
              .descendant(
                of: find.byType(NoteTabStrip),
                matching: find.text(title),
              )
              .first,
        ),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await right.up();
      await right.removePointer();
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
    }

    Future<void> ctrl(
      WidgetTester tester,
      LogicalKeyboardKey key, {
      bool shift = false,
    }) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (shift) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      }
      await tester.sendKeyEvent(key);
      if (shift) {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    List<Rect> strips(WidgetTester tester) => tester
        .widgetList<NoteTabStrip>(find.byType(NoteTabStrip))
        .map((NoteTabStrip w) => tester.getRect(find.byWidget(w)))
        .toList();

    testWidgets('Split right shows the note in a second group', (tester) async {
      (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
      await pumpWorkspace(tester);
      await openTab(tester, 'a');

      await tabMenu(tester, 'a', 'Split right');

      expect(find.byType(NoteTabStrip), findsNWidgets(2));
      expect(find.byType(SplitView), findsOne);
      expect(strips(tester)[0].right, lessThan(strips(tester)[1].left));
    }, variant: desktop);

    testWidgets('two panes on one note share its text', (tester) async {
      (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
      await pumpWorkspace(tester);
      await openTab(tester, 'a');
      await ctrl(tester, LogicalKeyboardKey.backslash);
      expect(find.byType(NoteTabStrip), findsNWidgets(2));

      await tester.enterText(editor().first, 'typed on the left');
      await tester.pump();

      expect(find.text('typed on the left'), findsNWidgets(2));
    }, variant: desktop);

    testWidgets('Source beside Reading opens both modes', (tester) async {
      (await givenVault(tester, 'Work')).addFile('a.md', '# Alpha');
      await pumpWorkspace(tester);
      await openTab(tester, 'a');

      await tabMenu(tester, 'a', 'Source beside Reading');

      // The left group edits (Read is offered), the right one reads.
      expect(find.byTooltip('Read'), findsOne);
      expect(find.byTooltip('Edit'), findsOne);
      expect(find.byType(MarkdownView), findsOne);
    }, variant: desktop);

    testWidgets('splitting down stacks groups; new notes open in the '
        'active group', (tester) async {
      final FakeVaultStorage storage = await givenVault(tester, 'Work');
      storage
        ..addFile('a.md', 'alpha')
        ..addFile('b.md', 'beta');
      await pumpWorkspace(tester);
      await openTab(tester, 'a');
      await ctrl(tester, LogicalKeyboardKey.backslash, shift: true);

      expect(strips(tester)[0].bottom, lessThan(strips(tester)[1].top));

      await openTab(tester, 'b');
      expect(
        find.descendant(
          of: find.byType(NoteTabStrip).last,
          matching: find.text('b'),
        ),
        findsOne,
      );
    }, variant: desktop);

    testWidgets('shortcuts work right after renaming a tab in place', (
      tester,
    ) async {
      (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
      await pumpWorkspace(tester);
      await openTab(tester, 'a');
      await tester.tap(find.byTooltip('Rename note'));
      await tester.pumpAndSettle();
      await typeName(tester, 'Renamed');

      // The rename field is gone; focus must stay in the workspace.
      await ctrl(tester, LogicalKeyboardKey.backslash);

      expect(find.byType(NoteTabStrip), findsNWidgets(2));
    }, variant: desktop);

    testWidgets('closing the last tab of a group gives its space back', (
      tester,
    ) async {
      (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
      await pumpWorkspace(tester);
      await openTab(tester, 'a');
      await ctrl(tester, LogicalKeyboardKey.backslash);

      await ctrl(tester, LogicalKeyboardKey.keyW);

      expect(find.byType(NoteTabStrip), findsOne);
      expect(find.byType(SplitView), findsNothing);
    }, variant: desktop);

    testWidgets('the layout comes back after a restart', (tester) async {
      final FakeVaultStorage storage = await givenVault(tester, 'Work');
      storage
        ..addFile('a.md', 'alpha')
        ..addFile('b.md', 'beta')
        ..addFile('c.md', 'gamma');
      final InMemoryWorkspaceLayoutStore store = InMemoryWorkspaceLayoutStore();
      await pumpWorkspace(tester, layoutStore: store);
      await openTab(tester, 'a');
      await openTab(tester, 'b');
      await tester.tap(find.byTooltip('Read'));
      await tester.pumpAndSettle();
      await ctrl(tester, LogicalKeyboardKey.backslash, shift: true);
      await openTab(tester, 'c');
      // Resize: drag the divider between the groups up by 100.
      final Rect top = strips(tester).first;
      final Rect bottom = strips(tester).last;
      await tester.dragFrom(
        Offset(top.center.dx, bottom.top - 3),
        const Offset(0, -100),
        touchSlopY: 0,
      );
      await tester.pumpAndSettle();
      final double lowerTop = strips(tester).last.top;
      await tester.pump(const Duration(seconds: 1));

      await pumpWorkspace(tester, layoutStore: store);

      expect(find.byType(NoteTabStrip), findsNWidgets(2));
      final Finder upper = find.byType(NoteTabStrip).first;
      expect(find.descendant(of: upper, matching: find.text('a')), findsOne);
      expect(find.descendant(of: upper, matching: find.text('b')), findsOne);
      expect(
        find.descendant(
          of: find.byType(NoteTabStrip).last,
          matching: find.text('c'),
        ),
        findsOne,
      );
      expect(strips(tester).last.top, closeTo(lowerTop, 2));
      // b was being read, and is the upper group's active tab.
      expect(find.text('beta'), findsOne);
      expect(find.byType(MarkdownView), findsOne);
    }, variant: desktop);

    testWidgets('notes that are gone are left out when restoring', (
      tester,
    ) async {
      final FakeVaultStorage storage = await givenVault(tester, 'Work');
      storage.addFile('kept.md', 'kept text');
      final InMemoryWorkspaceLayoutStore store = InMemoryWorkspaceLayoutStore();
      store.saved[fakes().registry.saved.single.id.value] = WorkspaceSnapshot(
        root: SplitSpec(
          SplitAxis.horizontal,
          0.5,
          GroupSpec(<TabSpec>[TabSpec(VaultPath.parse('gone.md'))]),
          GroupSpec(<TabSpec>[TabSpec(VaultPath.parse('kept.md'))]),
        ),
      );

      await pumpWorkspace(tester, layoutStore: store);

      expect(find.byType(NoteTabStrip), findsOne);
      expect(find.byType(SplitView), findsNothing);
      expect(find.text('kept text'), findsOne);
      expect(tester.takeException(), isNull);
    }, variant: desktop);

    testWidgets('a layout that could not be used is explained', (tester) async {
      await givenVault(tester, 'Work');

      await pumpWorkspace(tester, layoutStore: _ProblemStore());

      expect(find.textContaining('kept as'), findsOne);
      expect(find.text('No note is open'), findsOne);
    }, variant: desktop);
  });

  group('commands', () {
    Future<void> keys(
      WidgetTester tester,
      LogicalKeyboardKey key, {
      bool shift = false,
    }) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (shift) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      }
      await tester.sendKeyEvent(key);
      if (shift) {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    Finder paletteField() => find.widgetWithText(TextField, 'Type a command');

    testWidgets('Ctrl+Shift+P runs a command typed into the palette', (
      tester,
    ) async {
      (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
      await pumpWorkspace(tester);
      await tester.tap(inTree('a'));
      await tester.pumpAndSettle();

      await keys(tester, LogicalKeyboardKey.keyP, shift: true);
      expect(paletteField(), findsOne);

      await tester.enterText(paletteField(), 'split r');
      await tester.pumpAndSettle();
      expect(find.text('Split right'), findsOne);
      expect(find.text('Split down'), findsNothing);
      // Shortcuts are shown next to the commands.
      expect(find.text(r'Ctrl+\'), findsOne);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(paletteField(), findsNothing);
      expect(find.byType(NoteTabStrip), findsNWidgets(2));
    }, variant: desktop);

    testWidgets('arrow keys choose among the matches', (tester) async {
      await givenVault(tester, 'Work');
      await pumpWorkspace(tester);

      await keys(tester, LogicalKeyboardKey.keyP, shift: true);
      await tester.enterText(paletteField(), 'new');
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      // Enter in the field arrives as its "done" action.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      // The second match, New folder, names a new folder in place.
      expect(nameField(), findsOne);
      expect(find.byType(NotePane), findsNothing);
    }, variant: desktop);

    testWidgets('the palette offers only what can be done now', (tester) async {
      await givenVault(tester, 'Work');
      await pumpWorkspace(tester);

      await keys(tester, LogicalKeyboardKey.keyP, shift: true);

      expect(find.text('New note'), findsOne);
      expect(find.text('Close tab'), findsNothing, reason: 'no tab is open');
      expect(find.text('Split right'), findsNothing);
      final double top = tester.getTopLeft(paletteField()).dy;
      await tester.enterText(paletteField(), 'zzz');
      await tester.pumpAndSettle();
      expect(find.text('No matching command'), findsOne);
      expect(
        tester.getTopLeft(paletteField()).dy,
        top,
        reason: 'the field stays put while the list shrinks',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(paletteField(), findsNothing);
    }, variant: desktop);

    testWidgets('Ctrl+, opens Settings and Escape leaves them', (tester) async {
      await givenVault(tester, 'Work');
      await pumpWorkspace(tester);

      await keys(tester, LogicalKeyboardKey.comma);
      expect(find.text('Theme'), findsOne);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Theme'), findsNothing);
    }, variant: desktop);

    testWidgets('the tab menu shows the shortcuts of its actions', (
      tester,
    ) async {
      (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
      await pumpWorkspace(tester);
      await tester.tap(inTree('a'));
      await tester.pumpAndSettle();

      final TestGesture right = await tester.startGesture(
        tester.getCenter(
          find.descendant(
            of: find.byType(NoteTabStrip),
            matching: find.text('a'),
          ),
        ),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await right.up();
      await right.removePointer();
      await tester.pumpAndSettle();

      expect(find.text('Ctrl+W'), findsOne);
      expect(find.text('F2'), findsOne);
    }, variant: desktop);
  });

  group('where an entry is', () {
    /// Records what the app puts on the clipboard.
    List<String> watchClipboard(WidgetTester tester) {
      final List<String> copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add(
              (call.arguments as Map<Object?, Object?>)['text']! as String,
            );
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      return copied;
    }

    Future<void> chooseFromRow(
      WidgetTester tester,
      String name,
      String action,
    ) async {
      await tester.tap(find.byTooltip('Actions for $name'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
    }

    testWidgets('Copy path copies the full path; Copy relative path the '
        'path in the vault', (tester) async {
      (await givenVault(tester, 'Work'))
        ..addFolder('Projects')
        ..addFile('Projects/plan.md', 'plan');
      await pumpWorkspace(tester);
      await tester.tap(inTree('Projects'));
      await tester.pumpAndSettle();
      final List<String> copied = watchClipboard(tester);

      await chooseFromRow(tester, 'plan.md', 'Copy path');
      await chooseFromRow(tester, 'plan.md', 'Copy relative path');

      expect(copied, <String>[
        'Plumo/Work/Projects/plan.md',
        'Projects/plan.md',
      ]);
      // Each copy is confirmed in the message bar.
      expect(find.textContaining('Copied '), findsOne);
    }, variant: desktop);

    testWidgets('Show in Explorer shows the entry in the file manager', (
      tester,
    ) async {
      (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
      await pumpWorkspace(tester);

      await chooseFromRow(tester, 'a.md', 'Show in Explorer');

      expect(fakes().locations.revealed, <String>['Plumo/Work/a.md']);
    }, variant: desktop);

    testWidgets('a note can be shown in Explorer from its tab', (tester) async {
      (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
      await pumpWorkspace(tester);
      await tester.tap(inTree('a'));
      await tester.pumpAndSettle();

      final TestGesture right = await tester.startGesture(
        tester.getCenter(
          find.descendant(
            of: find.byType(NoteTabStrip),
            matching: find.text('a'),
          ),
        ),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await right.up();
      await right.removePointer();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show in Explorer'));
      await tester.pumpAndSettle();

      expect(fakes().locations.revealed, <String>['Plumo/Work/a.md']);
    }, variant: desktop);

    testWidgets('a file manager that fails is explained', (tester) async {
      (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
      fakes().locations.revealFailure = const RevealFailed(
        'It is no longer there.',
      );
      await pumpWorkspace(tester);

      await chooseFromRow(tester, 'a.md', 'Show in Explorer');

      expect(
        find.text(
          'Could not show "a.md" in the file manager. It is no longer there.',
        ),
        findsOne,
      );
    }, variant: desktop);

    testWidgets('without a file manager it is not offered', (tester) async {
      (await givenVault(tester, 'Work')).addFile('a.md', 'alpha');
      fakes().locations.fileManager = false;
      await pumpWorkspace(tester);

      await tester.tap(find.byTooltip('Actions for a.md'));
      await tester.pumpAndSettle();

      expect(find.text('Copy path'), findsOne);
      expect(find.text('Show in Explorer'), findsNothing);
    }, variant: desktop);
  });

  testWidgets('right-click in the editor shows text actions and '
      'formatting in the menu look', (tester) async {
    (await givenVault(tester, 'Work')).addFile('a.md', 'make bold');
    await pumpWorkspace(tester);
    await tester.tap(inTree('a'));
    await tester.pumpAndSettle();
    final EditableText field = tester.widget<EditableText>(editor());
    // Focus the editor first; focusing places the caret.
    field.focusNode.requestFocus();
    await tester.pump();
    field.controller.selection = const TextSelection(
      baseOffset: 5,
      extentOffset: 9,
    );
    await tester.pump();
    // Something to paste, so Paste is offered.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async => switch (call.method) {
        'Clipboard.hasStrings' => <String, Object>{'value': true},
        'Clipboard.getData' => <String, Object>{'text': 'x'},
        _ => null,
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    // Right-click on the selected word; elsewhere would move the caret.
    final RenderEditable text = tester
        .state<EditableTextState>(editor())
        .renderEditable;
    final List<TextSelectionPoint> ends = text.getEndpointsForSelection(
      field.controller.selection,
    );
    final Offset onWord = text.localToGlobal(
      Offset(
        (ends.first.point.dx + ends.last.point.dx) / 2,
        ends.first.point.dy - text.preferredLineHeight / 2,
      ),
    );

    final TestGesture right = await tester.startGesture(
      onWord,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await right.up();
    await right.removePointer();
    await tester.pumpAndSettle();

    expect(find.byType(AnchoredContextMenu), findsOne);
    for (final String label in <String>['Copy', 'Paste', 'Bold', 'Link']) {
      expect(find.text(label), findsOne);
    }
    expect(find.text('Ctrl+V'), findsOne);

    await tester.tap(find.text('Bold'));
    await tester.pumpAndSettle();

    expect(find.byType(AnchoredContextMenu), findsNothing);
    expect(field.controller.text, 'make **bold**');
  }, variant: desktop);

  testWidgets('Ctrl+O finds a note by title in any folder and opens it', (
    tester,
  ) async {
    (await givenVault(tester, 'Work'))
      ..addFile('Inbox.md', 'inbox')
      ..addFolder('Projects')
      ..addFile('Projects/Roadmap.md', 'the plan');
    await pumpWorkspace(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final Finder field = find.widgetWithText(TextField, 'Find a note by title');
    expect(field, findsOne);
    expect(find.text('Projects'), findsWidgets, reason: 'folder as detail');

    await tester.enterText(field, 'road');
    await tester.pumpAndSettle();
    // The folder sits at the end of the row, not in the middle.
    final Finder folder = find.descendant(
      of: find.byType(ListView).last,
      matching: find.text('Projects'),
    );
    expect(
      tester.getTopRight(folder).dx,
      closeTo(tester.getTopRight(field).dx, Space.xl),
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(field, findsNothing);
    expect(find.text('the plan'), findsOne);
  }, variant: desktop);

  testWidgets('a wiki link followed while reading opens its note in a tab', (
    tester,
  ) async {
    (await givenVault(tester, 'Work'))
      ..addFile('Inbox.md', 'See [[roadmap|the roadmap]].')
      ..addFolder('Projects')
      ..addFile('Projects/Roadmap.md', 'the plan');
    await pumpWorkspace(tester);
    await tester.tap(find.text('Inbox'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Read'));
    await tester.pumpAndSettle();

    await tester.tapOnText(find.textRange.ofSubstring('the roadmap'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Close Roadmap'), findsOne, reason: 'a new tab');
    expect(find.text('the plan'), findsOne);
    expect(find.byTooltip('Inbox'), findsOne, reason: 'the old tab stays');
  }, variant: desktop);

  testWidgets('Ctrl+click on a wiki link in the editor follows it to its '
      'heading', (tester) async {
    final String filler = List<String>.generate(
      80,
      (int i) => 'Line $i.',
    ).join('\n\n');
    (await givenVault(tester, 'Work'))
      ..addFile('Inbox.md', 'See [[Roadmap#Later]] soon.')
      ..addFile('Roadmap.md', '# Roadmap\n\n$filler\n\n## Later\n\nthe plan');
    await pumpWorkspace(tester);
    await tester.tap(find.text('Inbox'));
    await tester.pumpAndSettle();
    final EditableTextState field = tester.state<EditableTextState>(editor());
    final Offset onLink = field.renderEditable.localToGlobal(
      field.renderEditable
          .getLocalRectForCaret(TextPosition(offset: 'See [[Ro'.length))
          .center,
    );

    // A plain click only places the caret.
    await tester.tapAt(onLink, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Close Roadmap'), findsNothing);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tapAt(onLink, kind: PointerDeviceKind.mouse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(find.byTooltip('Close Roadmap'), findsOne);
    final TextField roadmap = tester.widget<TextField>(
      find.descendant(
        of: find.byType(NotePane),
        matching: find.byType(TextField),
      ),
    );
    expect(
      roadmap.controller!.selection.baseOffset,
      roadmap.controller!.text.indexOf('## Later'),
    );
    expect(roadmap.scrollController!.offset, greaterThan(0));
  }, variant: desktop);

  testWidgets('Ctrl+click on a tag in the editor finds its notes', (
    tester,
  ) async {
    (await givenVault(tester, 'Work'))
      ..addFile('Inbox.md', 'Plan #todo and <b title="#no">x</b>')
      ..addFile('Other.md', 'Also #todo');
    final TestIndexes index = TestIndexes();
    await pumpWorkspace(tester, index: index);
    await tester.tap(find.text('Inbox'));
    await tester.pumpAndSettle();
    final EditableTextState field = tester.state<EditableTextState>(editor());
    Offset at(String before) => field.renderEditable.localToGlobal(
      field.renderEditable
          .getLocalRectForCaret(TextPosition(offset: before.length))
          .center,
    );

    // Inside an HTML attribute: no tag, nothing happens.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tapAt(
      at('Plan #todo and <b title="#n'),
      kind: PointerDeviceKind.mouse,
    );
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(SearchPanel), findsNothing);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tapAt(at('Plan #to'), kind: PointerDeviceKind.mouse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(SearchPanel), findsOne);
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, '#todo'))
          .controller!
          .text,
      '#todo',
    );
    expect(
      find.descendant(
        of: find.byType(SearchPanel),
        matching: find.byType(SearchResultRow),
      ),
      findsNWidgets(2),
    );
    await index.closeAll();
  }, variant: desktop);

  group('search panel', () {
    Future<void> searchKeys(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    Finder searchField() => find.widgetWithText(TextField, 'Search notes');

    Finder results() => find.descendant(
      of: find.byType(SearchPanel),
      matching: find.byType(SearchResultRow),
    );

    Future<FakeVaultStorage> threeNotes(WidgetTester tester) async {
      final FakeVaultStorage storage = await givenVault(tester, 'Work');
      storage
        ..addFile('Inbox.md', 'inbox')
        ..addFolder('Projects')
        ..addFile('Projects/Plan.md', 'the plan')
        ..addFile('Projects/Planning notes.md', 'notes');
      return storage;
    }

    Finder tagRows() => find.descendant(
      of: find.byType(SearchPanel),
      matching: find.byType(TagResultRow),
    );

    testWidgets('# lists tags with counts; Enter shows a tag\'s notes', (
      tester,
    ) async {
      final FakeVaultStorage storage = await givenVault(tester, 'Work');
      storage
        ..addFile('A.md', '---\ntags: [Work]\n---\nText #plumo/m1\n')
        ..addFile('B.md', 'More #work and #plumo')
        ..addFile('C.md', 'Nothing here #2024');
      final TestIndexes index = TestIndexes();
      await pumpWorkspace(tester, index: index);
      await searchKeys(tester);

      await tester.enterText(searchField(), '#');
      await tester.pumpAndSettle();
      expect(
        tester
            .widgetList<TagResultRow>(tagRows())
            .map((TagResultRow r) => '${r.tag.label} ${r.tag.noteCount}'),
        <String>['plumo 2', 'plumo/m1 1', 'Work 2'],
      );
      expect(find.text('3 tags'), findsOne);

      await tester.enterText(searchField(), '#WO');
      await tester.pumpAndSettle();
      expect(tagRows(), findsOne);

      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(tagRows(), findsNothing);
      expect(
        tester
            .widgetList<SearchResultRow>(results())
            .map((SearchResultRow r) => r.hit.note.toString()),
        <String>['A.md', 'B.md'],
      );
      expect(find.text('2 notes tagged #Work'), findsOne);

      await tester.enterText(searchField(), '#nothing');
      await tester.pumpAndSettle();
      expect(find.text('No tag matches'), findsOne);
      await index.closeAll();
    }, variant: desktop);

    testWidgets('Find by tag opens the panel listing tags', (tester) async {
      final FakeVaultStorage storage = await givenVault(tester, 'Work');
      storage.addFile('A.md', '#one');
      final TestIndexes index = TestIndexes();
      await pumpWorkspace(tester, index: index);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Type a command'),
        'Find by tag',
      );
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(tagRows(), findsOne);
      expect(tester.widget<TextField>(searchField()).controller!.text, '#');
      await index.closeAll();
    }, variant: desktop);

    testWidgets('Ctrl+Shift+F shows the panel with the keyboard in it; '
        'titles and text in every folder match', (tester) async {
      await threeNotes(tester);
      final TestIndexes index = TestIndexes();
      await pumpWorkspace(tester, index: index);

      await searchKeys(tester);

      expect(searchField(), findsOne);
      expect(find.byType(FolderTreeView), findsNothing);
      expect(find.text('Type to search notes, or # to find by tag'), findsOne);
      await tester.enterText(searchField(), 'plan');
      await tester.pumpAndSettle();

      expect(results(), findsNWidgets(2));
      expect(find.text('2 notes'), findsOne);
      // The folder is shown beside the title.
      expect(
        find.descendant(
          of: find.byType(SearchPanel),
          matching: find.text('Projects'),
        ),
        findsNWidgets(2),
      );

      // Text matches too, after the title matches.
      await tester.enterText(searchField(), 'inbox');
      await tester.pumpAndSettle();
      expect(results(), findsOne);
      await tester.enterText(searchField(), 'the');
      await tester.pumpAndSettle();
      expect(
        tester.widget<SearchResultRow>(results()).hit.note.toString(),
        'Projects/Plan.md',
      );
      await index.closeAll();
    }, variant: desktop);

    testWidgets('Down and Enter open the highlighted note; the panel '
        'stays', (tester) async {
      await threeNotes(tester);
      final TestIndexes index = TestIndexes();
      await pumpWorkspace(tester, index: index);
      await searchKeys(tester);
      await tester.enterText(searchField(), 'plan');
      await tester.pumpAndSettle();
      final String second = tester
          .widgetList<SearchResultRow>(results())
          .elementAt(1)
          .hit
          .note
          .toString();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      final String opened = second == 'Projects/Plan.md' ? 'the plan' : 'notes';
      expect(
        find.descendant(of: find.byType(NotePane), matching: find.text(opened)),
        findsOne,
        reason: '$second opened',
      );
      expect(searchField(), findsOne);
      await index.closeAll();
    }, variant: desktop);

    testWidgets('Escape clears the field, then closes the panel', (
      tester,
    ) async {
      await threeNotes(tester);
      final TestIndexes index = TestIndexes();
      await pumpWorkspace(tester, index: index);
      await searchKeys(tester);
      await tester.enterText(searchField(), 'inbox');
      await tester.pumpAndSettle();
      expect(results(), findsOne);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(results(), findsNothing);
      expect(searchField(), findsOne);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(searchField(), findsNothing);
      expect(find.byType(FolderTreeView), findsOne);
      await index.closeAll();
    }, variant: desktop);

    testWidgets('a note created while searching is found', (tester) async {
      await threeNotes(tester);
      final TestIndexes index = TestIndexes();
      await pumpWorkspace(tester, index: index);
      await tester.tap(find.byTooltip(RegExp('^Search notes')));
      await tester.pumpAndSettle();
      await tester.enterText(searchField(), 'untitled');
      await tester.pumpAndSettle();
      expect(results(), findsNothing);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(results(), findsOne);
      await index.closeAll();
    }, variant: desktop);

    testWidgets('without an index, search lists nothing and says why', (
      tester,
    ) async {
      await threeNotes(tester);
      await pumpWorkspace(tester);
      await searchKeys(tester);
      await tester.enterText(searchField(), 'plan');
      await tester.pumpAndSettle();

      expect(results(), findsNothing);
      expect(find.textContaining('could not be started'), findsOne);
    }, variant: desktop);
  });

  testWidgets('a row menu is reachable with the keyboard alone', (
    tester,
  ) async {
    (await givenVault(tester, 'Work'))
      ..addFolder('Projects')
      ..addFile('a.md', 'alpha');
    await pumpWorkspace(tester);
    final Finder more = find.byTooltip('Actions for a.md');

    // Tab until the row's "more" button has focus; it shows itself then.
    bool focused() {
      final BuildContext? at = FocusManager.instance.primaryFocus?.context;
      final Element button = more.evaluate().single;
      if (at == null) {
        return false;
      }
      bool inside = identical(at, button);
      at.visitAncestorElements((Element e) {
        inside |= identical(e, button);
        return !inside;
      });
      return inside;
    }

    for (int i = 0; i < 40 && !focused(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    expect(focused(), isTrue, reason: 'Tab reaches the row menu button');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Copy relative path'), findsOne, reason: 'menu open');

    // The first action is focused; Enter chooses it.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(nameField(), findsOne, reason: 'Rename started in place');
  }, variant: desktop);
  group('links after a rename', () {
    Future<FakeVaultStorage> renamePlan(
      WidgetTester tester,
      MemoryLinkUpdateJournals journals,
    ) async {
      final FakeVaultStorage storage = await givenVault(tester, 'Work');
      storage
        ..addFile('Plan.md', '# Plan\n')
        ..addFile('a.md', 'See [[Plan|the plan]].\n');
      await pumpWorkspace(tester, linkJournals: journals);
      await tester.tap(find.text('Plan'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Rename note'));
      await tester.pumpAndSettle();
      await typeName(tester, 'Roadmap');
      return storage;
    }

    testWidgets('are offered, previewed, updated, and can then be undone', (
      tester,
    ) async {
      final MemoryLinkUpdateJournals journals = MemoryLinkUpdateJournals();
      final FakeVaultStorage storage = await renamePlan(tester, journals);

      expect(
        find.text(
          'Renamed "Plan" to "Roadmap". 1 link in 1 note no longer leads '
          'to it.',
        ),
        findsOne,
      );
      expect(storage.textOf('a.md'), 'See [[Plan|the plan]].\n');

      await tester.tap(find.text('Update links'));
      await tester.pumpAndSettle();
      expect(find.text('Update 1 link in 1 note?'), findsOne);
      expect(
        find.bySemanticsLabel(
          'Line 1: [[Plan|the plan]] becomes [[Roadmap|the plan]]',
        ),
        findsOne,
      );
      await tester.tap(find.text('Update links').last);
      await tester.pumpAndSettle();

      expect(find.text('Links updated'), findsOne);
      expect(storage.textOf('a.md'), 'See [[Roadmap|the plan]].\n');
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.textContaining('no longer leads'), findsNothing);
      expect(find.text('A link update can still be undone.'), findsOne);
    }, variant: desktop);

    testWidgets('Leave keeps the notes as they are', (tester) async {
      final MemoryLinkUpdateJournals journals = MemoryLinkUpdateJournals();
      final FakeVaultStorage storage = await renamePlan(tester, journals);
      final int writes = storage.writeCount;

      await tester.tap(find.text('Leave'));
      await tester.pumpAndSettle();

      expect(find.textContaining('no longer leads'), findsNothing);
      expect(storage.writeCount, writes);
      expect(storage.textOf('a.md'), 'See [[Plan|the plan]].\n');
      expect(journals.stored, isEmpty);
    }, variant: desktop);

    testWidgets('cancelling the preview keeps the offer', (tester) async {
      final MemoryLinkUpdateJournals journals = MemoryLinkUpdateJournals();
      final FakeVaultStorage storage = await renamePlan(tester, journals);

      await tester.tap(find.text('Update links'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.textContaining('no longer leads'), findsOne);
      expect(storage.textOf('a.md'), 'See [[Plan|the plan]].\n');
    }, variant: desktop);
  });
}

final class _ProblemStore implements WorkspaceLayoutStore {
  @override
  Future<LayoutLoad> load(VaultId vault) async => const LayoutLoad(
    null,
    problem: 'The saved layout was damaged and has been kept as x.',
  );

  @override
  Future<void> save(VaultId vault, WorkspaceSnapshot snapshot) async {}
}
