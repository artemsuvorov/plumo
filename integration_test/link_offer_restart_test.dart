import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/app_driver.dart';

/// M4 slice 8 on the real platform: an offer to update links survives a
/// restart and is recalculated from the files when the user acts on it,
/// including a link written while the app was closed.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('offer_restart');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('a pending offer comes back after a restart', (tester) async {
    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );
    await app.start();
    await app.createVault('Library');
    app.noteFile('Library/Plan.md').writeAsStringSync('# Plan\n');
    app.noteFile('Library/Ideas.md').writeAsStringSync('See [[Plan]].\n');
    await app.start();

    await app.renameEntry('Plan.md', 'Roadmap');
    await app.pumpUntilFound(find.textContaining('1 link in 1 note'));

    // Closed without deciding; another program adds a link meanwhile.
    app.noteFile('Library/More.md').writeAsStringSync('[[Plan|again]]\n');
    await app.start();

    await app.pumpUntilFound(find.textContaining('2 links in 2 notes'));
    await app.tapWhenShown(find.text('Update links'));
    await app.pumpUntilFound(find.text('Update 2 links in 2 notes?'));
    await app.tapWhenShown(find.text('Update links').last);
    await app.pumpUntilFound(find.text('Links updated'));
    await app.tapWhenShown(find.text('Close'));

    expect(
      app.noteFile('Library/Ideas.md').readAsStringSync(),
      'See [[Roadmap]].\n',
    );
    expect(
      app.noteFile('Library/More.md').readAsStringSync(),
      '[[Roadmap|again]]\n',
    );

    // Done is remembered too.
    await app.start();
    await app.pumpUntilFound(find.text('A link update can still be undone.'));
    expect(find.textContaining('no longer lead'), findsNothing);
  });
}
