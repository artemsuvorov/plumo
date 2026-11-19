import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/app_driver.dart';

/// M4 slice 4 on the real platform: a note's backlinks come from the index
/// (in the side panel on Windows, a sheet on Android) and follow renames
/// and edits once they are saved and indexed.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('backlinks');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('backlinks follow renames and edits', (tester) async {
    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );

    /// Opens the backlinks of the open note and waits for [text].
    Future<void> expectBacklink(String text) async {
      if (app.workspace) {
        if (find.byTooltip('Show backlinks').evaluate().isNotEmpty) {
          await app.tapWhenShown(find.byTooltip('Show backlinks'));
        }
      } else {
        await app.tapWhenShown(find.byTooltip('Backlinks'));
      }
      await app.pumpUntilFound(find.textContaining(text, findRichText: true));
      if (!app.workspace) {
        await tester.pageBack(); // closes the sheet
        await tester.pumpAndSettle();
      }
    }

    await app.start();
    await app.createVault('Garden');
    await app.createNote('Target');
    await app.leaveNote('Target.md');
    await app.createNote('Source');
    await tester.enterText(app.editorField(), 'Read [[Target]] first.');
    await app.leaveNote('Source.md');

    await app.openNote('Target.md');
    await expectBacklink('Read Target first.');
    await app.leaveNote('Target.md');

    // A rename breaks the title link: no backlink any more.
    await app.renameEntry('Target.md', 'Goal');
    await app.openNote('Goal.md');
    await expectBacklink('No other notes link here.');
    await app.leaveNote('Goal.md');

    // An edit that links the new name brings it back.
    await app.openNote('Source.md');
    await tester.enterText(app.editorField(), 'Read [[Goal]] first.');
    await app.leaveNote('Source.md');
    await app.openNote('Goal.md');
    await expectBacklink('Read Goal first.');
  });
}
