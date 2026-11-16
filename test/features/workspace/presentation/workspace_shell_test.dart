import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/app/plumo_app.dart';
import 'package:plumo/design/design.dart';
import 'package:plumo/features/notes/presentation/note_pane.dart';
import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';
import 'package:plumo/features/workspace/presentation/folder_tree_view.dart';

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
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      PlumoApp(vaultService: fakes().service, layout: AppLayout.workspace),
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

  testWidgets('clicking notes in the tree switches the note shown', (
    tester,
  ) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage
      ..addFile('a.md', 'alpha')
      ..addFile('b.md', 'beta');
    await pumpWorkspace(tester);

    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    expect(find.text('alpha'), findsOne);
    await tester.enterText(editor(), 'alpha edited');

    await tester.tap(find.text('b'));
    await tester.pumpAndSettle();
    expect(find.text('beta'), findsOne);
    expect(storage.textOf('a.md'), 'alpha edited', reason: 'saved on switch');
  }, variant: desktop);

  testWidgets('a note that cannot be saved is not left without asking', (
    tester,
  ) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage
      ..addFile('a.md', 'alpha')
      ..addFile('b.md', 'beta');
    await pumpWorkspace(tester);
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    storage.failMutations = const StorageIoFailure(null, 'disk full');
    await tester.enterText(editor(), 'unsaved');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    await tester.tap(find.text('b'));
    await tester.pumpAndSettle();
    expect(find.text('Your changes are not saved'), findsOne);
    await tester.tap(find.text('Stay'));
    await tester.pumpAndSettle();

    expect(find.text('unsaved'), findsOne);
    expect(find.text('beta'), findsNothing);
  }, variant: desktop);

  testWidgets('opening Settings does not drop unsaved edits', (tester) async {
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
    expect(find.text('Your changes are not saved'), findsOne);
    await tester.tap(find.text('Stay'));
    await tester.pumpAndSettle();

    expect(find.text('unsaved'), findsOne);
    expect(find.text('Theme'), findsNothing);
  }, variant: desktop);

  testWidgets('Close note saves and closes it; Ctrl+W does the same', (
    tester,
  ) async {
    final FakeVaultStorage storage = await givenVault(tester, 'Work');
    storage.addFile('a.md', 'alpha');
    await pumpWorkspace(tester);
    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    await tester.enterText(editor(), 'typed just now');

    await tester.tap(find.byTooltip('Close note'));
    await tester.pumpAndSettle();
    expect(find.byType(NotePane), findsNothing);
    expect(storage.textOf('a.md'), 'typed just now');

    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(NotePane), findsNothing);
    expect(find.text('No note is open'), findsOne);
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
      PlumoIcons.delete,
    ]) {
      expect(find.byIcon(icon), findsWidgets);
    }
    expect(find.byType(PopupMenuDivider), findsNWidgets(2));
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

    final Rect title = tester.getRect(
      find
          .ancestor(
            of: find.byTooltip('Rename note'),
            matching: find.byType(Tooltip),
          )
          .first,
    );
    expect(title.height, greaterThanOrEqualTo(density.controlHeight));
    expect(title.width, greaterThan(300), reason: 'the whole title area');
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
    await tester.tap(find.byTooltip('Close note'));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(newNote(), findsNothing);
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
}
