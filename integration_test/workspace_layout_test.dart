import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/design/design.dart';
import 'package:plumo/features/workspace/presentation/note_tab_strip.dart';

import 'support/app_driver.dart';

/// M3.5 acceptance on Windows: open three notes in tabs, split the area
/// horizontally and vertically, resize the panels, restart the app, and
/// find the same layout. Splits are a desktop feature; Android has none.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('layout');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  testWidgets('tabs, splits, and sizes are the same after a restart', (
    tester,
  ) async {
    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );
    await app.start();
    await app.createVault('Desk');
    for (final String title in <String>['One', 'Two', 'Three']) {
      await app.createNote(title);
    }

    Future<void> ctrl(LogicalKeyboardKey key, {bool shift = false}) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (shift) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      }
      await tester.sendKeyEvent(key);
      if (shift) {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    // Three tabs in one group; then a group to the right, and one below
    // that.
    await ctrl(LogicalKeyboardKey.backslash);
    await ctrl(LogicalKeyboardKey.backslash, shift: true);
    await app.pumpUntilFound(find.byType(NoteTabStrip));
    expect(find.byType(NoteTabStrip), findsNWidgets(3));
    expect(find.byType(SplitView), findsNWidgets(2));

    // Resize the left and right halves.
    final Rect left = tester.getRect(find.byType(NoteTabStrip).first);
    await tester.dragFrom(
      Offset(left.right + 2, left.bottom + 200),
      const Offset(-120, 0),
      touchSlopX: 0,
    );
    await tester.pumpAndSettle();

    List<Rect> strips() => tester
        .widgetList<NoteTabStrip>(find.byType(NoteTabStrip))
        .map((NoteTabStrip w) => tester.getRect(find.byWidget(w)))
        .toList();
    List<List<String>> titles() => <List<String>>[
      for (final NoteTabStrip strip in tester.widgetList<NoteTabStrip>(
        find.byType(NoteTabStrip),
      ))
        <String>[for (final tab in strip.tabs.tabs) tab.path.toString()],
    ];
    final List<Rect> before = strips();
    final List<List<String>> beforeTitles = titles();
    expect(beforeTitles.first, <String>['One.md', 'Two.md', 'Three.md']);
    expect(before.first.width, lessThan(before[1].width), reason: 'resized');

    // Saved shortly after the change, to app support storage only.
    await tester.pump(const Duration(seconds: 1));
    final Directory saved = Directory(p.join(support.path, 'workspace'));
    expect(saved.listSync().whereType<File>(), hasLength(1));
    expect(
      Directory(p.join(documents.path, 'Plumo', 'Desk'))
          .listSync()
          .map((FileSystemEntity e) => p.basename(e.path))
          .toList()
        ..sort(),
      <String>['One.md', 'Three.md', 'Two.md'],
      reason: 'nothing of the layout inside the vault',
    );

    await app.start();
    await app.pumpUntilFound(find.byType(NoteTabStrip));
    await tester.pumpAndSettle();

    expect(titles(), beforeTitles);
    final List<Rect> after = strips();
    for (int i = 0; i < before.length; i++) {
      expect(after[i].left, closeTo(before[i].left, 2));
      expect(after[i].top, closeTo(before[i].top, 2));
      expect(after[i].width, closeTo(before[i].width, 2));
    }

    // Close the app and let its last layout save finish before the
    // folders are deleted.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }, skip: !Platform.isWindows);
}
