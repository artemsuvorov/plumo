import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/app_driver.dart';

/// M4 slice 1 on the real platform: a wiki link followed in Reading opens
/// its note, in a tab on Windows and as a new screen on Android, and a
/// link to a missing note explains itself. Following never changes a file.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('wiki_links');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('a wiki link opens its note; a missing one explains itself', (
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
    await tester.enterText(app.editorField(), 'the plan');
    await app.leaveNote('Roadmap.md');
    await app.createNote('Home');
    await tester.enterText(
      app.editorField(),
      'Go to [[roadmap|the roadmap]].\n\nOr [[Nowhere]].\n',
    );
    await app.leaveNote('Home.md');
    final File home = app.noteFile('Garden/Home.md');
    final List<int> before = home.readAsBytesSync();

    await app.openNote('Home.md');
    await app.tapWhenShown(find.byTooltip('Read'));
    await app.pumpUntilFound(find.textContaining('the roadmap'));

    await tester.tapOnText(find.textRange.ofSubstring('Nowhere'));
    await app.pumpUntilFound(
      find.text('There is no note called "Nowhere" yet.'),
    );

    await tester.tapOnText(find.textRange.ofSubstring('the roadmap'));
    await app.pumpUntilFound(find.text('the plan'));

    expect(home.readAsBytesSync(), before, reason: 'following never writes');
    expect(app.noteFile('Garden/Nowhere.md').existsSync(), isFalse);
  });
}
