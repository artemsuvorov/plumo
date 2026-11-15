import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/notes/presentation/note_editor_page.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';
import 'package:plumo/features/vaults/presentation/vault_browser_page.dart';

import '../../../support/vault_fakes.dart';

void main() {
  late FakeVaultStorage storage;

  setUp(() => storage = FakeVaultStorage());

  Future<void> pumpBrowser(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: VaultBrowserPage(
          title: 'Personal',
          notes: NoteService(SerializedVaultStorage(storage)),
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
}
