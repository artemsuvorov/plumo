import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/design/design.dart';
import 'package:plumo/features/links/application/link_update_plan.dart';
import 'package:plumo/features/links/application/link_updater.dart';
import 'package:plumo/features/markdown/domain/wiki_link_locator.dart';
import 'package:plumo/features/notes/application/note_document.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/notes/presentation/note_editor_page.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';
import 'package:plumo/features/vaults/presentation/vault_browser_page.dart';

import '../../../support/memory_link_update_journals.dart';
import '../../../support/vault_fakes.dart';
import '../../../support/plumo_test_theme.dart';
import '../../../support/test_index.dart';

void main() {
  late FakeVaultStorage storage;
  late NoteService notes;

  setUp(() => storage = FakeVaultStorage());

  Future<void> pumpBrowser(
    WidgetTester tester, {
    TestIndexes? index,
    MemoryLinkUpdateJournals? linkJournals,
  }) async {
    final SerializedVaultStorage vault = SerializedVaultStorage(storage);
    notes = NoteService(
      vault,
      catalog: index == null ? null : await index.openFor(vault),
      linkJournals: linkJournals,
      vault: 'v1',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: VaultBrowserPage(
          title: 'Personal',
          notes: notes,
          directory: VaultPath.root,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder nameField() => find.descendant(
    of: find.byType(InlineNameField),
    matching: find.byType(EditableText),
  );

  /// Types [name] into the inline name field and presses Enter.
  Future<void> typeName(WidgetTester tester, String name) async {
    await tester.enterText(nameField(), name);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  /// Picks [action] from the menu of the entry named [name].
  Future<void> chooseAction(
    WidgetTester tester,
    String name,
    String action,
  ) async {
    await tester.tap(find.byTooltip('Actions for $name'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(action));
    await tester.pumpAndSettle();
  }

  List<String> shownEntries(WidgetTester tester) => tester
      .widgetList<ListTile>(find.byType(ListTile))
      .map((ListTile tile) => (tile.title! as Text).data!)
      .toList();

  testWidgets('an empty vault offers to create the first note', (tester) async {
    await pumpBrowser(tester);
    expect(find.text('No notes or folders here yet'), findsOneWidget);

    await tester.tap(find.byTooltip('New note'));
    await tester.pumpAndSettle();

    // No name is asked for: the note opens in the editor straight away.
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(NoteEditorPage), findsOneWidget);
    expect(storage.textOf('Untitled.md'), '');

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(shownEntries(tester), <String>['Untitled.md']);
  });

  testWidgets('the floating New note button does not fly between pages', (
    tester,
  ) async {
    await pumpBrowser(tester);

    // A hero would animate it on every page change, when a tap is lost.
    expect(
      tester
          .widget<FloatingActionButton>(find.byType(FloatingActionButton))
          .heroTag,
      isNull,
    );
  });

  testWidgets('New note creates Untitled notes in the shown folder', (
    tester,
  ) async {
    storage.addFile('Alpha.md', 'alpha');
    await pumpBrowser(tester);

    for (int i = 0; i < 2; i++) {
      await tester.tap(find.byTooltip('New note'));
      await tester.pumpAndSettle();
      expect(find.byType(NoteEditorPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
    }

    expect(shownEntries(tester), <String>[
      'Alpha.md',
      'Untitled 2.md',
      'Untitled.md',
    ]);
  });

  testWidgets('a new note is renamed from its title in the editor', (
    tester,
  ) async {
    await pumpBrowser(tester);
    await tester.tap(find.byTooltip('New note'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Rename note'));
    await tester.pumpAndSettle();
    await typeName(tester, 'Ideas');

    expect(find.text('Ideas'), findsOneWidget);
    expect(storage.textOf('Ideas.md'), '');
    expect(storage.textOf('Untitled.md'), isNull);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(shownEntries(tester), <String>['Ideas.md']);
  });

  testWidgets('New folder is named in place and can be entered', (
    tester,
  ) async {
    storage.addFile('Alpha.md');
    await pumpBrowser(tester);

    await tester.tap(find.byTooltip('New folder'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(
      tester.widget<EditableText>(nameField()).controller.text,
      'New folder',
    );
    await typeName(tester, 'Projects');
    expect(shownEntries(tester), <String>['Projects', 'Alpha.md']);

    await tester.tap(find.text('Projects'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('New note'));
    await tester.pumpAndSettle();

    expect(storage.textOf('Projects/Untitled.md'), '');
  });

  testWidgets('Escape keeps the default folder name', (tester) async {
    await pumpBrowser(tester);

    await tester.tap(find.byTooltip('New folder'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.byType(InlineNameField), findsNothing);
    expect(shownEntries(tester), <String>['New folder']);
  });

  testWidgets('a taken name is explained in place and can be corrected', (
    tester,
  ) async {
    storage
      ..addFile('Idea.md', 'keep me')
      ..addFolder('Old');
    await pumpBrowser(tester);

    await chooseAction(tester, 'Old', 'Rename');
    await typeName(tester, 'idea.md');

    expect(find.byType(AlertDialog), findsNothing);
    expect(
      find.text('"Idea.md" already exists in this folder.'),
      findsOneWidget,
    );
    expect(find.byType(InlineNameField), findsOneWidget);
    expect(storage.textOf('Idea.md'), 'keep me');

    await typeName(tester, 'Archive');
    expect(shownEntries(tester), <String>['Archive', 'Idea.md']);
  });

  testWidgets('an invalid name is explained', (tester) async {
    await pumpBrowser(tester);

    await tester.tap(find.byTooltip('New folder'));
    await tester.pumpAndSettle();
    await typeName(tester, 'CON');

    expect(find.textContaining('reserved name'), findsOneWidget);
    expect(storage.folders, <VaultPath>{VaultPath.parse('New folder')});
  });

  testWidgets('a storage failure is shown, not swallowed', (tester) async {
    await pumpBrowser(tester);
    storage.failMutations = const StorageIoFailure(null, 'disk full');

    await tester.tap(find.byTooltip('New note'));
    await tester.pumpAndSettle();

    expect(find.textContaining('disk full'), findsOneWidget);
    expect(find.byType(NoteEditorPage), findsNothing);
    expect(storage.files, isEmpty);
  });

  group('delete', () {
    testWidgets('asks first and deletes a note only when confirmed', (
      tester,
    ) async {
      storage
        ..addFile('Idea.md', 'idea')
        ..addFile('Plan.md', 'plan');
      await pumpBrowser(tester);

      await chooseAction(tester, 'Idea.md', 'Delete');
      expect(find.text('Delete "Idea"?'), findsOneWidget);
      expect(
        find.text(
          'This note will be permanently deleted. This cannot be undone.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(storage.textOf('Idea.md'), 'idea');

      await chooseAction(tester, 'Idea.md', 'Delete');
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(storage.textOf('Idea.md'), isNull);
      expect(shownEntries(tester), <String>['Plan.md']);
    });

    testWidgets('says how much a folder contains, hidden files included', (
      tester,
    ) async {
      storage
        ..addFile('Projects/Plumo.md')
        ..addFile('Projects/image.png')
        ..addFile('Projects/Deep/Core.md');
      await pumpBrowser(tester);

      await chooseAction(tester, 'Projects', 'Delete');

      expect(
        find.text(
          'This folder and everything in it (4 items, including files Plumo '
          'does not show) will be permanently deleted. This cannot be undone.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(storage.files, isEmpty);
      expect(storage.folders, isEmpty);
      expect(find.text('No notes or folders here yet'), findsOneWidget);
    });

    testWidgets('warns about open notes with unsaved changes', (tester) async {
      storage.addFile('Projects/Plumo.md', 'plumo');
      await pumpBrowser(tester);
      final NoteLease lease = await notes.acquire(
        VaultPath.parse('Projects/Plumo.md'),
      );
      addTearDown(() => lease.release(discard: true));
      final NoteDocument open = lease.document;
      // Saves fail for now, so the edit is still unsaved when the dialog
      // opens (menu animations outlast the autosave delay).
      storage.failMutations = const StorageIoFailure(null, 'busy');
      open.edit('plumo, unsaved');

      await chooseAction(tester, 'Projects', 'Delete');
      storage.failMutations = null;

      expect(
        find.textContaining(
          'It includes an open note with unsaved changes, which will be lost.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(open.state, SaveState.gone);
      await tester.pump(const Duration(seconds: 1));
      expect(storage.files, isEmpty, reason: 'autosave must not recreate it');
    });

    testWidgets('a failed deletion is shown and the entry stays', (
      tester,
    ) async {
      storage.addFile('Idea.md', 'idea');
      await pumpBrowser(tester);
      storage.failMutations = const StorageIoFailure(null, 'file in use');

      await chooseAction(tester, 'Idea.md', 'Delete');
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(find.textContaining('file in use'), findsOneWidget);
      expect(shownEntries(tester), <String>['Idea.md']);
    });
  });

  testWidgets('search finds notes by title and text in the whole vault and '
      'opens them; back keeps the query', (tester) async {
    storage
      ..addFile('Inbox.md', 'inbox about a plane')
      ..addFolder('Projects')
      ..addFile('Projects/Plan.md', 'the plan');
    final TestIndexes index = TestIndexes();
    await pumpBrowser(tester, index: index);

    await tester.tap(find.byTooltip('Search notes'));
    await tester.pumpAndSettle();
    final Finder field = find.widgetWithText(TextField, 'Search notes');
    expect(field, findsOne);
    await tester.enterText(field, 'pla');
    await tester.pumpAndSettle();

    expect(find.text('2 notes'), findsOne);
    // The title match comes first, with its folder; then the text match.
    final List<String> titles = <String>[
      for (final ListTile tile in tester.widgetList<ListTile>(
        find.byType(ListTile),
      ))
        (tile.title! as Text).data!,
    ];
    expect(titles, <String>['Plan', 'Inbox']);
    expect(find.text('Projects'), findsOne, reason: 'its folder');
    await tester.tap(find.text('Plan'));
    await tester.pumpAndSettle();
    expect(find.byType(NoteEditorPage), findsOne);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('2 notes'), findsOne);
    expect(tester.widget<TextField>(field).controller!.text, 'pla');
    await index.closeAll();
  });

  testWidgets('without an index, search says it is unavailable and lists '
      'nothing', (tester) async {
    storage.addFile('Plan.md', 'the plan');
    await pumpBrowser(tester);

    await tester.tap(find.byTooltip('Search notes'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'plan');
    await tester.pumpAndSettle();

    expect(find.textContaining('could not be started'), findsOne);
    expect(find.byType(ListTile), findsNothing);
  });

  group('rename', () {
    testWidgets('renames a note in place, starting from its title', (
      tester,
    ) async {
      storage.addFile('Idea.md', 'idea');
      await pumpBrowser(tester);

      await chooseAction(tester, 'Idea.md', 'Rename');
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.widget<EditableText>(nameField()).controller.text, 'Idea');
      await typeName(tester, 'Plan');

      expect(shownEntries(tester), <String>['Plan.md']);
      expect(storage.textOf('Plan.md'), 'idea');
    });

    testWidgets('a long press offers the same actions in a sheet', (
      tester,
    ) async {
      storage.addFile('Idea.md', 'idea');
      await pumpBrowser(tester);

      await tester.longPress(find.text('Idea.md'));
      await tester.pumpAndSettle();

      final Finder sheet = find.byType(BottomSheet);
      expect(sheet, findsOne);
      for (final String text in <String>[
        'Idea.md',
        'Rename',
        'Move',
        'Delete',
      ]) {
        expect(find.descendant(of: sheet, matching: find.text(text)), findsOne);
      }
      await tester.tap(find.text('Rename'));
      await tester.pumpAndSettle();

      expect(sheet, findsNothing);
      expect(tester.widget<EditableText>(nameField()).controller.text, 'Idea');
    });

    testWidgets('renames a folder with its contents', (tester) async {
      storage.addFile('Old/a.md', 'a');
      await pumpBrowser(tester);

      await chooseAction(tester, 'Old', 'Rename');
      await typeName(tester, 'New');

      expect(shownEntries(tester), <String>['New']);
      expect(storage.textOf('New/a.md'), 'a');
    });

    testWidgets('Escape keeps the name', (tester) async {
      storage.addFile('Idea.md');
      await pumpBrowser(tester);

      await chooseAction(tester, 'Idea.md', 'Rename');
      await tester.enterText(nameField(), 'Other');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(shownEntries(tester), <String>['Idea.md']);
      expect(storage.textOf('Other.md'), isNull);
    });
  });

  group('move', () {
    Finder inPicker(String text) => find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text(text),
    );

    testWidgets('moves a note into a folder chosen in the picker', (
      tester,
    ) async {
      storage
        ..addFile('Idea.md', 'idea')
        ..addFolder('Projects/Deep');
      await pumpBrowser(tester);

      await chooseAction(tester, 'Idea.md', 'Move');
      expect(find.text('Move "Idea" to'), findsOneWidget);
      expect(inPicker('In: vault root'), findsOneWidget);

      await tester.tap(inPicker('Projects'));
      await tester.pumpAndSettle();
      await tester.tap(inPicker('Deep'));
      await tester.pumpAndSettle();
      expect(inPicker('In: Projects/Deep'), findsOneWidget);
      expect(inPicker('No folders here'), findsOneWidget);

      await tester.tap(find.text('Move here'));
      await tester.pumpAndSettle();

      expect(storage.textOf('Projects/Deep/Idea.md'), 'idea');
      expect(shownEntries(tester), <String>['Projects']);
    });

    testWidgets('moves a note up out of a subfolder', (tester) async {
      storage.addFile('Projects/Plumo.md', 'plumo');
      await pumpBrowser(tester);
      await tester.tap(find.text('Projects'));
      await tester.pumpAndSettle();

      await chooseAction(tester, 'Plumo.md', 'Move');
      expect(inPicker('In: Projects'), findsOneWidget);
      await tester.tap(inPicker('Up one level'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Move here'));
      await tester.pumpAndSettle();

      expect(storage.textOf('Plumo.md'), 'plumo');
      expect(find.text('No notes or folders here yet'), findsOneWidget);
    });

    testWidgets('does not offer a folder as its own destination', (
      tester,
    ) async {
      storage
        ..addFolder('Projects')
        ..addFolder('Archive');
      await pumpBrowser(tester);

      await chooseAction(tester, 'Projects', 'Move');
      expect(inPicker('Archive'), findsOneWidget);
      expect(inPicker('Projects'), findsNothing);

      await tester.tap(inPicker('Archive'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Move here'));
      await tester.pumpAndSettle();

      expect(storage.folders, contains(VaultPath.parse('Archive/Projects')));
      expect(shownEntries(tester), <String>['Archive']);
    });

    testWidgets('a taken name in the destination is explained', (tester) async {
      storage
        ..addFile('Idea.md', 'mine')
        ..addFile('Projects/Idea.md', 'other');
      await pumpBrowser(tester);

      await chooseAction(tester, 'Idea.md', 'Move');
      await tester.tap(inPicker('Projects'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Move here'));
      await tester.pumpAndSettle();

      expect(
        find.text('"Idea.md" already exists in this folder.'),
        findsOneWidget,
      );
      expect(storage.textOf('Idea.md'), 'mine');
      expect(storage.textOf('Projects/Idea.md'), 'other');
    });

    testWidgets('cancelling moves nothing', (tester) async {
      storage
        ..addFile('Idea.md')
        ..addFolder('Projects');
      await pumpBrowser(tester);

      await chooseAction(tester, 'Idea.md', 'Move');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(shownEntries(tester), <String>['Projects', 'Idea.md']);
    });
  });

  testWidgets('an interrupted link update is offered at the vault root', (
    tester,
  ) async {
    storage.addFile('a.md', '[[Plan]]\n');
    final MemoryLinkUpdateJournals journals = MemoryLinkUpdateJournals();
    final LinkUpdater crashing = LinkUpdater(
      storage: SerializedVaultStorage(storage),
      journals: journals,
      vault: 'v1',
      checkpoint: (String step) async {
        if (step == 'note:a.md') {
          throw StateError('crash');
        }
      },
    );
    final LinkUpdatePlan plan = await crashing.plan(
      description: 'Rename Plan to Roadmap',
      notes: <VaultPath>[VaultPath.parse('a.md')],
      newTargetOf: (VaultPath n, LocatedWikiLink l) => 'Roadmap',
    );
    await expectLater(crashing.apply(plan), throwsStateError);

    await pumpBrowser(tester, linkJournals: journals);

    expect(find.textContaining('A link update was interrupted'), findsOne);
    expect(find.text('a.md'), findsOne, reason: 'the list is still shown');
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(storage.textOf('a.md'), '[[Plan]]\n');
    expect(find.text('Link update undone'), findsOne);
  });

  group('links after a rename on a phone', () {
    testWidgets('from the list: offered and updated', (tester) async {
      storage
        ..addFile('Plan.md', '# Plan\n')
        ..addFile('a.md', '[[Plan]]\n');
      await pumpBrowser(tester, linkJournals: MemoryLinkUpdateJournals());

      await chooseAction(tester, 'Plan.md', 'Rename');
      await typeName(tester, 'Roadmap');

      expect(find.textContaining('1 link in 1 note no longer leads'), findsOne);
      await tester.tap(find.text('Update links'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Update links').last);
      await tester.pumpAndSettle();
      expect(find.text('Links updated'), findsOne);
      expect(storage.textOf('a.md'), '[[Roadmap]]\n');
    });

    testWidgets('from the note\'s title: offered on the note screen', (
      tester,
    ) async {
      storage
        ..addFile('Plan.md', '# Plan\n')
        ..addFile('a.md', '[[Plan]]\n');
      await pumpBrowser(tester, linkJournals: MemoryLinkUpdateJournals());
      await tester.tap(find.text('Plan.md'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Rename note'));
      await tester.pumpAndSettle();
      await typeName(tester, 'Roadmap');

      expect(find.textContaining('1 link in 1 note no longer leads'), findsOne);
      await tester.tap(find.text('Leave'));
      await tester.pumpAndSettle();
      expect(find.textContaining('no longer leads'), findsNothing);
      expect(storage.textOf('a.md'), '[[Plan]]\n');

      // Back in the list, the offer is gone there too.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.textContaining('no longer leads'), findsNothing);
    });
  });
}
