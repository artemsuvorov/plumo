import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/markdown/presentation/markdown_editing_controller.dart';
import 'package:plumo/features/notes/presentation/find_bar.dart';

import 'support/app_driver.dart';

/// M4 slice 6 on the real platform: Find in note in Source, Live Preview
/// and Reading, opened with Ctrl+F on Windows and from the note's menu on
/// Android, without writing the note.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('find');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('find walks the matches in every mode and writes nothing', (
    tester,
  ) async {
    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );
    await app.start();
    await app.createVault('Library');
    await app.createNote('Finds');
    // "find" is five times in the source, four times as read: the link's
    // address is not shown. The tree is two words in Cyrillic.
    await tester.enterText(
      app.editorField(),
      'Find me. FIND me and **find** me, [find](https://example.com/find).\n'
      '\n'
      '\u0401\u043B\u043A\u0430 \u0438 \u0451\u043B\u043A\u0430.\n',
    );
    await app.leaveNote('Finds.md');
    final File file = app.noteFile('Library/Finds.md');
    final List<int> saved = file.readAsBytesSync();
    final DateTime modified = file.lastModifiedSync();
    await app.openNote('Finds.md');

    final Finder bar = find.byType(FindBar);
    final Finder field = find.descendant(
      of: bar,
      matching: find.byType(TextField),
    );
    MarkdownEditingController editor() =>
        tester.widget<TextField>(app.editorField()).controller!
            as MarkdownEditingController;

    if (app.workspace) {
      await tester.tap(app.editorField());
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    } else {
      await app.tapWhenShown(find.byTooltip('View mode'));
      await app.tapWhenShown(find.text('Find in note'));
    }
    await app.pumpUntilFound(bar);

    Future<void> search(String query, String status) async {
      await tester.enterText(field, query);
      await app.pumpUntilFound(find.text(status));
    }

    Future<void> next(String status) async {
      await tester.tap(find.byTooltip('Next match (Enter)'));
      await app.pumpUntilFound(find.text(status));
    }

    // Live Preview: the caret is at the start, so the first match is next.
    await search('find', '1 of 5');
    await next('1 of 5');
    expect(
      editor().selection,
      const TextSelection(baseOffset: 0, extentOffset: 4),
    );
    await next('2 of 5');
    await next('3 of 5');
    await next('4 of 5');
    await next('5 of 5');
    await next('1 of 5'); // past the last
    await tester.tap(find.byTooltip('Previous match (Shift+Enter)'));
    await app.pumpUntilFound(find.text('5 of 5')); // before the first

    await search('\u0451\u043B\u043A\u0430', '1 of 2'); // any case
    await search('zebra', 'No matches');
    await search('', 'Find in note');

    // Reading counts what it shows.
    await app.tapWhenShown(find.byTooltip(RegExp('^Read')));
    await search('find', '1 of 4');
    await next('2 of 4');
    await next('3 of 4');
    await next('4 of 4');
    await next('1 of 4');

    // Live Preview counts the source again.
    await app.tapWhenShown(find.byTooltip(RegExp('^Edit')));
    // From the caret, which is still on the fifth match.
    await app.pumpUntilFound(find.text('5 of 5'));

    await tester.tap(find.byTooltip('Close find'));
    await app.pumpUntilGone(bar);
    expect(app.editorText(), startsWith('Find me.'));
    await app.leaveNote('Finds.md');

    expect(file.readAsBytesSync(), saved, reason: 'the note is not written');
    expect(file.lastModifiedSync(), modified);
  });
}
