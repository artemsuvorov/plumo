import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_driver.dart';

/// M4 slices 1 and 2 on the real platform: from Reading, a link to a
/// missing note creates it when asked, and a link with a heading opens
/// its note at the heading (in a tab on Windows, as a new screen on
/// Android). The linking note never changes.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('wiki_links');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('links create missing notes on request and open at headings', (
    tester,
  ) async {
    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );
    await app.start();
    await app.createVault('Garden');
    await app.createNote('Roadmap');
    final String filler = List<String>.generate(
      60,
      (int i) => 'Line $i.',
    ).join('\n\n');
    await tester.enterText(
      app.editorField(),
      '# Roadmap\n\n$filler\n\n## Later\n\nthe plan',
    );
    await app.leaveNote('Roadmap.md');
    await app.createNote('Home');
    await tester.enterText(
      app.editorField(),
      'Go to [[roadmap#later|the roadmap]].\n\nOr [[Nowhere]].\n',
    );
    await app.leaveNote('Home.md');
    final File home = app.noteFile('Garden/Home.md');
    final List<int> before = home.readAsBytesSync();

    await app.openNote('Home.md');
    await app.tapWhenShown(find.byTooltip('Read'));
    await app.pumpUntilFound(find.textContaining('the roadmap'));

    // A missing note is created only when the user asks.
    await tester.tapOnText(find.textRange.ofSubstring('Nowhere'));
    await app.tapWhenShown(find.text('Create note "Nowhere" in the vault'));
    await app.pumpUntilFound(app.editorField());
    expect(app.noteFile('Garden/Nowhere.md').lengthSync(), 0);
    if (app.workspace) {
      await app.tapWhenShown(find.byTooltip('Close Nowhere'));
    } else {
      await tester.pageBack();
    }
    await app.pumpUntilFound(find.textContaining('the roadmap'));

    // A heading link opens the note there.
    await tester.tapOnText(find.textRange.ofSubstring('the roadmap'));
    await app.pumpUntilFound(app.editorField());
    await tester.pumpAndSettle();
    final TextEditingController editor = tester
        .widget<TextField>(app.editorField())
        .controller!;
    expect(editor.text, contains('the plan'));
    expect(editor.selection.baseOffset, editor.text.indexOf('## Later'));

    expect(home.readAsBytesSync(), before, reason: 'following never writes');
  });
}
