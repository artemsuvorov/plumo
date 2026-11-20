import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'support/app_driver.dart';

/// M2 acceptance on the real platform (Windows desktop, Android
/// device/emulator): the whole app over real storage, driven through its UI.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('e2e');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('create a vault and a note, edit it, restart, and find it', (
    tester,
  ) async {
    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );
    const String firstText = '# Welcome\n\nFirst note, with Юникод.\n';

    await app.start();
    await app.createVault('Personal');
    // New note opens Untitled.md at once; it is named from its title.
    await app.createNote('Welcome');
    expect(app.noteFile('Personal/Untitled.md').existsSync(), isFalse);

    await tester.enterText(app.editorField(), firstText);
    await app.pumpUntilFound(find.text('Saved'));
    expect(app.noteFile('Personal/Welcome.md').readAsStringSync(), firstText);

    // The app comes back to the vault used last.
    await app.start();
    await app.openNote('Welcome.md');
    expect(app.editorText(), firstText);

    // Leaving right after typing must save without waiting for the delay.
    const String secondText = '$firstText\nSecond session.\n';
    await tester.enterText(app.editorField(), secondText);
    await app.leaveNote('Welcome.md');
    expect(app.noteFile('Personal/Welcome.md').readAsStringSync(), secondText);
  });

  testWidgets('organize notes: folder, rename, move, delete', (tester) async {
    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );
    await app.start();
    await app.createVault('Work');

    await app.createNote('Draft');
    await tester.enterText(app.editorField(), 'draft text');
    await app.leaveNote('Draft.md');
    await app.createFolder('Projects');

    await app.renameEntry('Draft.md', 'Plan');
    await app.pumpUntilFound(app.entry('Plan.md'));
    expect(app.noteFile('Work/Draft.md').existsSync(), isFalse);

    await app.chooseAction('Plan.md', 'Move');
    await app.tapWhenShown(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Projects'),
      ),
    );
    await app.tapWhenShown(find.text('Move here'));
    // Moving runs in the background of the dialog's tap; wait for it.
    final File moved = app.noteFile('Work/Projects/Plan.md');
    await app.pumpUntilTrue(moved.existsSync, 'Plan.md is in Projects');
    if (app.workspace) {
      // The tree reveals the note in its new folder.
      await app.pumpUntilFound(app.entry('Plan.md'));
    } else {
      await app.pumpUntilGone(app.entry('Plan.md'));
    }
    expect(
      app.noteFile('Work/Projects/Plan.md').readAsStringSync(),
      'draft text',
    );

    await app.chooseAction('Projects', 'Delete');
    await app.pumpUntilFound(find.textContaining('1 item'));
    await app.tapWhenShown(find.widgetWithText(TextButton, 'Delete'));
    await app.pumpUntilFound(app.emptyFolder());
    expect(
      Directory(p.join(documents.path, 'Plumo', 'Work', 'Projects'))
          .existsSync(),
      isFalse,
    );
  });
}
