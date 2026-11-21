import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/notes/presentation/link_suggestion_views.dart';

import 'support/app_driver.dart';

/// M4 slice 9 on the real platform: typing `[[` suggests notes, choosing
/// one writes the link and it is saved; a duplicate title another program
/// wrote, which the index has not seen, still gives a link that leads to
/// the chosen note alone.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('suggest');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('[[ suggests notes and writes a link that leads to one', (
    tester,
  ) async {
    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );
    await app.start();
    await app.createVault('Library');
    await app.createNote('Plan');
    await app.leaveNote('Plan.md');
    await app.createNote('Ideas');

    Future<void> choose(String title) async {
      if (app.workspace) {
        await app.pumpUntilFound(find.byType(LinkSuggestionList));
        expect(find.text(title), findsWidgets);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await app.pumpUntilFound(find.byType(LinkSuggestionStrip));
        await tester.tap(
          find
              .descendant(
                of: find.byType(LinkSuggestionStrip),
                matching: find.byType(TextButton),
              )
              .first,
        );
      }
      await tester.pumpAndSettle();
    }

    await tester.enterText(app.editorField(), 'See [[pla');
    await tester.pumpAndSettle();
    await choose('Plan');
    await app.pumpUntilTrue(
      () => app.editorText() == 'See [[Plan]]',
      'the link is written',
    );

    // Another program adds a second Plan; the index has not seen it.
    File(app.noteFile('Library/Archive/Plan.md').path)
      ..createSync(recursive: true)
      ..writeAsStringSync('# Old plan\n');
    await tester.enterText(app.editorField(), 'See [[Plan]] and [[pla');
    await tester.pumpAndSettle();
    await choose('Plan');
    await app.pumpUntilTrue(
      () => app.editorText() == 'See [[Plan]] and [[/Plan]]',
      'the link names the root note from the root',
    );

    await app.leaveNote('Ideas.md');
    expect(
      app.noteFile('Library/Ideas.md').readAsStringSync(),
      'See [[Plan]] and [[/Plan]]',
    );
  });
}
