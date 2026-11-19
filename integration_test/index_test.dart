import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/design/design.dart';

import 'support/app_driver.dart';

/// M4 slice 3 on the real platform: SQLite with FTS5 in the app's own
/// build, the index in a background isolate, kept in app support storage,
/// and finding notes added while the app was closed. Timings are in
/// `index_timings_test.dart`.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('index');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('the app finds notes through its index, also ones added '
      'while it was closed', (tester) async {
    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );
    await app.start();
    await app.createVault('Garden');
    await app.createNote('Roadmap');
    await app.leaveNote('Roadmap.md');

    // The index lives in app support storage, never inside the vault.
    final Directory indexes = Directory(p.join(support.path, 'indexes'));
    expect(
      indexes
          .listSync(recursive: true)
          .any((FileSystemEntity e) => p.basename(e.path) == 'index.sqlite'),
      isTrue,
    );
    expect(
      Directory(p.join(documents.path, 'Plumo', 'Garden'))
          .listSync(recursive: true)
          .map((FileSystemEntity e) => p.basename(e.path)),
      isNot(contains('index.sqlite')),
    );

    // Another program adds a note while the app is closed.
    File(p.join(documents.path, 'Plumo', 'Garden', 'Outside note.md'))
        .writeAsStringSync('from elsewhere');
    await app.start();

    await app.tapWhenShown(find.byTooltip(RegExp('^Search note titles')));
    final Finder field = find.widgetWithText(TextField, 'Search note titles');
    await app.pumpUntilFound(field);
    await tester.enterText(field, 'outs');
    await app.pumpUntilFound(find.text('1 note'));
    expect(find.byType(MatchedText), findsOne);
  });
}
