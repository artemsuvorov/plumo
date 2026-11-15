import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/app/plumo_app.dart';
import 'package:plumo/features/notes/presentation/note_editor_page.dart';
import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/data/json_vault_registry.dart';
import 'package:plumo/features/vaults/data/local_vault_locations.dart';

/// M2 acceptance on the real platform (Windows desktop, Android
/// device/emulator): the whole app over real storage, driven through its UI.
///
/// A "restart" here is a new app widget with new services over the same
/// directories. A real process restart is part of the manual checklist.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    // Android: the app-private locations real vaults use (ADR-007).
    // Desktop: temp folders, so the user's Documents are not touched.
    documents =
        await (Platform.isAndroid
                ? await getApplicationDocumentsDirectory()
                : Directory.systemTemp)
            .createTemp('plumo_e2e_docs_');
    support =
        await (Platform.isAndroid
                ? await getApplicationSupportDirectory()
                : Directory.systemTemp)
            .createTemp('plumo_e2e_support_');
  });

  tearDown(() async {
    await documents.delete(recursive: true);
    await support.delete(recursive: true);
  });

  Future<void> startApp(WidgetTester tester) async {
    await tester.pumpWidget(
      PlumoApp(
        key: UniqueKey(),
        vaultService: VaultService(
          registry: JsonVaultRegistry(
            File(p.join(support.path, 'vault_registry.json')),
          ),
          locations: LocalVaultLocations(p.join(documents.path, 'Plumo')),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Pumps until [finder] matches; real file I/O and the autosave delay
  /// take real time here.
  Future<void> pumpUntilFound(WidgetTester tester, Finder finder) async {
    for (int i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(finder, findsWidgets);
  }

  Future<void> tapWhenShown(WidgetTester tester, Finder finder) async {
    await pumpUntilFound(tester, finder);
    await tester.tap(finder.first);
    await tester.pumpAndSettle();
  }

  Future<void> submitName(
    WidgetTester tester,
    String name,
    String confirm,
  ) async {
    await pumpUntilFound(tester, find.byType(AlertDialog));
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      name,
    );
    await tester.tap(find.widgetWithText(TextButton, confirm));
    await tester.pumpAndSettle();
  }

  Finder editorField() => find.descendant(
    of: find.byType(NoteEditorPage),
    matching: find.byType(TextField),
  );

  String editorText(WidgetTester tester) =>
      tester.widget<TextField>(editorField()).controller!.text;

  File noteFile(String relativePath) => File(
    p.joinAll(<String>[documents.path, 'Plumo', ...relativePath.split('/')]),
  );

  testWidgets('create a vault and a note, edit it, restart, and find it', (
    tester,
  ) async {
    const String firstText = '# Welcome\n\nFirst note, with Юникод.\n';

    await startApp(tester);
    await tapWhenShown(tester, find.text('New vault'));
    await submitName(tester, 'Personal', 'Create');

    await tapWhenShown(tester, find.text('Personal'));
    await tapWhenShown(tester, find.text('Create your first note'));
    await submitName(tester, 'Welcome', 'Create');

    // The new note opens in the editor; type and wait for the autosave.
    await pumpUntilFound(tester, editorField());
    await tester.enterText(editorField(), firstText);
    await pumpUntilFound(tester, find.text('Saved'));
    expect(noteFile('Personal/Welcome.md').readAsStringSync(), firstText);

    await startApp(tester);
    await tapWhenShown(tester, find.text('Personal'));
    await tapWhenShown(tester, find.text('Welcome.md'));
    await pumpUntilFound(tester, editorField());
    expect(editorText(tester), firstText);

    // Leaving right after typing must save without waiting for the delay.
    const String secondText = '$firstText\nSecond session.\n';
    await tester.enterText(editorField(), secondText);
    await tester.pageBack();
    await pumpUntilFound(tester, find.text('Welcome.md'));
    expect(noteFile('Personal/Welcome.md').readAsStringSync(), secondText);
  });

  testWidgets('organize notes: folder, rename, move, delete', (tester) async {
    await startApp(tester);
    await tapWhenShown(tester, find.text('New vault'));
    await submitName(tester, 'Work', 'Create');
    await tapWhenShown(tester, find.text('Work'));

    await tapWhenShown(tester, find.byTooltip('New folder'));
    await submitName(tester, 'Projects', 'Create');
    await tapWhenShown(tester, find.text('New note'));
    await submitName(tester, 'Draft', 'Create');
    await pumpUntilFound(tester, editorField());
    await tester.enterText(editorField(), 'draft text');
    await tester.pageBack();
    await pumpUntilFound(tester, find.text('Draft.md'));

    await tapWhenShown(tester, find.byTooltip('Actions for Draft.md'));
    await tapWhenShown(tester, find.text('Rename'));
    await submitName(tester, 'Plan', 'Rename');
    await pumpUntilFound(tester, find.text('Plan.md'));
    expect(noteFile('Work/Draft.md').existsSync(), isFalse);

    await tapWhenShown(tester, find.byTooltip('Actions for Plan.md'));
    await tapWhenShown(tester, find.text('Move'));
    await tapWhenShown(
      tester,
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Projects'),
      ),
    );
    await tapWhenShown(tester, find.text('Move here'));
    expect(noteFile('Work/Projects/Plan.md').readAsStringSync(), 'draft text');
    expect(find.text('Plan.md'), findsNothing);

    await tapWhenShown(tester, find.byTooltip('Actions for Projects'));
    await tapWhenShown(tester, find.text('Delete'));
    await pumpUntilFound(tester, find.textContaining('1 item'));
    await tapWhenShown(tester, find.widgetWithText(TextButton, 'Delete'));
    await pumpUntilFound(tester, find.text('No notes or folders here yet'));
    expect(
      Directory(p.join(documents.path, 'Plumo', 'Work', 'Projects'))
          .existsSync(),
      isFalse,
    );
  });
}
