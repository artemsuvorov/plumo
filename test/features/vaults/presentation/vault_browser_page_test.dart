import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/notes/application/note_document.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/notes/presentation/note_editor_page.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';
import 'package:plumo/features/vaults/presentation/vault_browser_page.dart';

import '../../../support/vault_fakes.dart';

void main() {
  late FakeVaultStorage storage;
  late NoteService notes;

  setUp(() => storage = FakeVaultStorage());

  Future<void> pumpBrowser(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: VaultBrowserPage(
          title: 'Personal',
          notes: notes = NoteService(SerializedVaultStorage(storage)),
          directory: VaultPath.root,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> submitName(WidgetTester tester, String name) async {
    await tester.enterText(find.byType(TextField), name);
    await tester.tap(find.text('Create'));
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

    await tester.tap(find.text('Create your first note'));
    await tester.pumpAndSettle();
    await submitName(tester, 'Welcome');

    // The new note opens in the editor straight away.
    expect(find.byType(NoteEditorPage), findsOneWidget);
    expect(storage.textOf('Welcome.md'), '');

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(shownEntries(tester), <String>['Welcome.md']);
  });

  testWidgets('New note creates a note in the shown folder', (tester) async {
    storage.addFile('Alpha.md', 'alpha');
    await pumpBrowser(tester);

    await tester.tap(find.text('New note'));
    await tester.pumpAndSettle();
    await submitName(tester, 'Beta');
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(shownEntries(tester), <String>['Alpha.md', 'Beta.md']);
  });

  testWidgets('New folder creates a folder that can be entered', (
    tester,
  ) async {
    storage.addFile('Alpha.md');
    await pumpBrowser(tester);

    await tester.tap(find.byTooltip('New folder'));
    await tester.pumpAndSettle();
    await submitName(tester, 'Projects');
    expect(shownEntries(tester), <String>['Projects', 'Alpha.md']);

    await tester.tap(find.text('Projects'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New note'));
    await tester.pumpAndSettle();
    await submitName(tester, 'Plumo');

    expect(storage.textOf('Projects/Plumo.md'), '');
  });

  testWidgets('tapping a note opens it in the editor', (tester) async {
    storage.addFile('Alpha.md', 'alpha text');
    await pumpBrowser(tester);

    await tester.tap(find.text('Alpha.md'));
    await tester.pumpAndSettle();

    expect(find.byType(NoteEditorPage), findsOneWidget);
    expect(find.text('alpha text'), findsOneWidget);
  });

  testWidgets('a taken name is explained and nothing is replaced', (
    tester,
  ) async {
    storage.addFile('Idea.md', 'keep me');
    await pumpBrowser(tester);

    await tester.tap(find.text('New note'));
    await tester.pumpAndSettle();
    await submitName(tester, 'idea');

    expect(
      find.text('"Idea.md" already exists in this folder.'),
      findsOneWidget,
    );
    expect(storage.textOf('Idea.md'), 'keep me');
    expect(shownEntries(tester), <String>['Idea.md']);
  });

  testWidgets('an invalid name is explained', (tester) async {
    await pumpBrowser(tester);

    await tester.tap(find.byTooltip('New folder'));
    await tester.pumpAndSettle();
    await submitName(tester, 'CON');

    expect(find.textContaining('reserved name'), findsOneWidget);
    expect(storage.folders, isEmpty);
  });

  testWidgets('cancelling the dialog creates nothing', (tester) async {
    await pumpBrowser(tester);

    await tester.tap(find.text('New note'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(storage.files, isEmpty);
  });

  testWidgets('a storage failure is shown, not swallowed', (tester) async {
    await pumpBrowser(tester);
    storage.failMutations = const StorageIoFailure(null, 'disk full');

    await tester.tap(find.text('New note'));
    await tester.pumpAndSettle();
    await submitName(tester, 'Idea');

    expect(find.textContaining('disk full'), findsOneWidget);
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
      final NoteDocument open = await notes.open(
        VaultPath.parse('Projects/Plumo.md'),
      );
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
}
