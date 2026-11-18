import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/design/design.dart';

import 'support/app_driver.dart';

/// M3.5 slice 7 on the real platform: notes in different folders are
/// found by title and opened, from the sidebar panel on Windows and the
/// search screen on Android.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('search');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('a note in a folder is found by title and opened', (
    tester,
  ) async {
    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );
    await app.start();
    await app.createVault('Library');
    await app.createFolder('Trips');
    // Opens the folder on Android; selects it as the destination on
    // Windows.
    await app.tapWhenShown(app.entry('Trips'));
    await app.createNote('Kyoto plan');
    await tester.enterText(app.editorField(), 'temples and tea');
    await app.leaveNote('Kyoto plan.md');
    expect(app.noteFile('Library/Trips/Kyoto plan.md').existsSync(), isTrue);

    await app.tapWhenShown(find.byTooltip(RegExp('^Search note titles')));
    final Finder field = find.widgetWithText(TextField, 'Search note titles');
    await app.pumpUntilFound(field);
    await tester.enterText(field, 'kyo');
    await app.pumpUntilFound(find.text('1 note'));

    await app.tapWhenShown(find.byType(MatchedText));
    await app.pumpUntilFound(app.editorField());
    expect(app.editorText(), 'temples and tea');
  });
}
