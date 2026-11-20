import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/app_driver.dart';

/// M4 slice 8 on the real platform, with the real index: renaming a note
/// offers to update the links it broke; Update links previews, writes
/// only the targets, and reports; Leave changes nothing; the update can
/// then be undone from the notice.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('link_updates');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('a rename offers its links; Update links, Undo, and Leave', (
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
    await tester.enterText(app.editorField(), '# Plan\n');
    await app.leaveNote('Plan.md');
    await app.createNote('Ideas');
    await tester.enterText(
      app.editorField(),
      'See [[Plan]] and [[Plan#Plan|the plan]].\n`[[Plan]]` stays.\n',
    );
    await app.leaveNote('Ideas.md');
    // The index has seen the links before the rename.
    await app.indexes.closeAll();
    await app.start();

    File ideas() => app.noteFile('Library/Ideas.md');

    await app.renameEntry('Plan.md', 'Roadmap');
    await app.pumpUntilFound(
      find.text(
        'Renamed "Plan" to "Roadmap". 2 links in 1 note no longer lead to '
        'it.',
      ),
    );
    expect(
      ideas().readAsStringSync(),
      'See [[Plan]] and [[Plan#Plan|the plan]].\n`[[Plan]]` stays.\n',
      reason: 'nothing written before the user asks',
    );

    await app.tapWhenShown(find.text('Update links'));
    await app.pumpUntilFound(find.text('Update 2 links in 1 note?'));
    await app.tapWhenShown(find.text('Update links').last);
    await app.pumpUntilFound(find.text('Links updated'));
    expect(
      ideas().readAsBytesSync(),
      utf8.encode(
        'See [[Roadmap]] and [[Roadmap#Plan|the plan]].\n`[[Plan]]` stays.\n',
      ),
    );
    await app.tapWhenShown(find.text('Close'));

    // Undo from the notice puts the old links back.
    await app.pumpUntilFound(find.text('A link update can still be undone.'));
    await app.tapWhenShown(find.text('Review'));
    await app.tapWhenShown(find.text('Undo'));
    await app.pumpUntilFound(find.text('Link update undone'));
    expect(
      ideas().readAsStringSync(),
      'See [[Plan]] and [[Plan#Plan|the plan]].\n`[[Plan]]` stays.\n',
    );
    await app.tapWhenShown(find.text('Close'));
    await app.tapWhenShown(find.text('Review'));
    await app.tapWhenShown(find.text('Dismiss'));
    await app.pumpUntilGone(find.text('Review'));

    // A rename back: Leave changes nothing.
    await app.renameEntry('Roadmap.md', 'Plan');
    await app.renameEntry('Plan.md', 'Goals');
    await app.pumpUntilFound(find.textContaining('Renamed "Plan" to "Goals"'));
    await app.tapWhenShown(find.text('Leave'));
    await app.pumpUntilGone(find.textContaining('Renamed "Plan" to "Goals"'));
    expect(
      ideas().readAsStringSync(),
      'See [[Plan]] and [[Plan#Plan|the plan]].\n`[[Plan]]` stays.\n',
    );
  });
}
