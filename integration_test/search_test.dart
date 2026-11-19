import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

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

  testWidgets('notes are found by title and text, in any script, and '
      'opened', (tester) async {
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
    await app.createNote('Список дел');
    await tester.enterText(app.editorField(), 'Купить ёлку.');
    await app.leaveNote('Список дел.md');
    expect(app.noteFile('Library/Trips/Kyoto plan.md').existsSync(), isTrue);

    await app.tapWhenShown(find.byTooltip(RegExp('^Search notes')));
    final Finder field = find.widgetWithText(TextField, 'Search notes');
    await app.pumpUntilFound(field);

    Future<void> expectFound(String query, String status) async {
      await tester.enterText(field, query);
      await app.pumpUntilFound(find.text(status));
    }

    await expectFound('kyo', '1 note'); // the start of a title word
    await expectFound('TEMPL', '1 note'); // the text, any case
    await expectFound('ёлк', '1 note'); // Cyrillic
    await expectFound('елк', 'No note matches'); // ё is not е
    await expectFound('kyoto zebra', 'No note matches'); // every word

    await expectFound('kyo', '1 note');
    await app.tapWhenShown(find.text('Kyoto plan').last);
    await app.pumpUntilFound(app.editorField());
    expect(app.editorText(), 'temples and tea');
  });
}
