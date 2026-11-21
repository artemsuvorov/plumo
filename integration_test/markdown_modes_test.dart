import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/markdown/presentation/markdown_view.dart';
import 'package:plumo/features/notes/presentation/note_editor_page.dart';

import 'support/app_driver.dart';

/// M3 acceptance on the real platform (Windows desktop, Android
/// device/emulator): Source, Live Preview, and Reading over real files.
///
/// Text is entered through the test binding, not a real keyboard or input
/// method; those are part of the manual checklist.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;
  late List<Uri> opened;
  late AppDriver app;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('m3');
    opened = <Uri>[];
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  Future<void> startApp(WidgetTester tester) async {
    app = AppDriver(tester, documents: documents, support: support);
    // Record instead of leaving the app for a browser.
    await app.start(
      openExternalLink: (Uri uri) async {
        opened.add(uri);
        return true;
      },
    );
  }

  Future<void> pumpUntilFound(WidgetTester tester, Finder finder) =>
      app.pumpUntilFound(finder);

  Future<void> tapWhenShown(WidgetTester tester, Finder finder) =>
      app.tapWhenShown(finder);

  Finder editorField() => app.editorField();

  String editorText(WidgetTester tester) => app.editorText();

  Future<void> chooseMode(WidgetTester tester, EditorMode mode) async {
    await tapWhenShown(tester, find.byTooltip('View mode'));
    // The item's label sits under an IgnorePointer; the item itself takes
    // the tap.
    await tester.tap(
      find.ancestor(
        of: find.text(mode.label).last,
        matching: find.byWidgetPredicate(
          (Widget w) => w is CheckedPopupMenuItem,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> leaveEditor(WidgetTester tester, String noteInBrowser) =>
      app.leaveNote(noteInBrowser);

  File noteFile(String relativePath) => app.noteFile(relativePath);

  /// Creates a vault with one note and leaves the editor open on it.
  Future<void> createVaultAndNote(
    WidgetTester tester,
    String vault,
    String note,
  ) async {
    await startApp(tester);
    await app.createVault(vault);
    await app.createNote(note);
  }

  testWidgets('write Markdown, read it rendered, follow a link, restart', (
    tester,
  ) async {
    const String text =
        '# Trip plan\n\n'
        'Things to **book** and _check_:\n\n'
        '- [x] flights\n'
        '- [ ] hotel in Киото\n\n'
        'See [the guide](https://example.com/guide) and '
        '[this](javascript:alert(1)).\n';

    await createVaultAndNote(tester, 'Travel', 'Trip');
    await tester.enterText(editorField(), text);
    await pumpUntilFound(tester, find.text('Saved'));
    expect(noteFile('Travel/Trip.md').readAsStringSync(), text);

    await tapWhenShown(tester, find.byTooltip('Read'));
    await pumpUntilFound(tester, find.byType(MarkdownView));
    expect(find.text('Trip plan'), findsOne);
    expect(find.text('Things to book and check:'), findsOne);
    expect(find.text('hotel in Киото'), findsOne);
    expect(find.textContaining('**'), findsNothing);
    expect(editorField(), findsNothing);

    await tester.tapOnText(find.textRange.ofSubstring('the guide'));
    await tester.pumpAndSettle();
    expect(opened, <Uri>[Uri.parse('https://example.com/guide')]);
    await tester.tapOnText(find.textRange.ofSubstring('this'));
    await tester.pumpAndSettle();
    expect(opened, hasLength(1), reason: 'a script link is never opened');
    expect(find.textContaining('links are not opened'), findsOne);

    await chooseMode(tester, EditorMode.source);
    expect(editorText(tester), text);
    await chooseMode(tester, EditorMode.livePreview);
    expect(editorText(tester), text);
    await leaveEditor(tester, 'Trip.md');
    expect(noteFile('Travel/Trip.md').readAsStringSync(), text);

    await startApp(tester);
    await app.openNote('Trip.md');
    await tapWhenShown(tester, find.byTooltip('Read'));
    await pumpUntilFound(tester, find.text('Trip plan'));
    expect(noteFile('Travel/Trip.md').readAsStringSync(), text);
  });

  testWidgets(
    'a CRLF file with a byte-order mark stays byte-identical in every mode, '
    'and an edit keeps its format',
    (tester) async {
      Uint8List file(String text) => Uint8List.fromList(<int>[
        0xEF, 0xBB, 0xBF, //
        ...utf8.encode(text.replaceAll('\n', '\r\n')),
      ]);
      const String original = '# Imported\n\nЗаметка with **bold** 👍🏽\n';

      await createVaultAndNote(tester, 'Inbox', 'Imported');
      await leaveEditor(tester, 'Imported.md');

      // Another program writes the file while the note is closed.
      final File onDisk = noteFile('Inbox/Imported.md');
      onDisk.writeAsBytesSync(file(original), flush: true);

      await app.openNote('Imported.md');
      expect(editorText(tester), original, reason: 'edited with LF');

      for (final EditorMode mode in <EditorMode>[
        EditorMode.reading,
        EditorMode.source,
        EditorMode.livePreview,
        EditorMode.reading,
        EditorMode.livePreview,
      ]) {
        await chooseMode(tester, mode);
        // Longer than the autosave delay.
        await tester.pump(const Duration(milliseconds: 1500));
        expect(onDisk.readAsBytesSync(), file(original), reason: mode.label);
      }
      expect(find.text('Saved'), findsNothing);

      const String edited = '${original}Added line\n';
      await tester.enterText(editorField(), edited);
      await pumpUntilFound(tester, find.text('Saved'));
      expect(onDisk.readAsBytesSync(), file(edited));

      await tapWhenShown(tester, find.byTooltip('Read'));
      await pumpUntilFound(tester, find.textContaining('Added line'));
      await leaveEditor(tester, 'Imported.md');
      expect(onDisk.readAsBytesSync(), file(edited));
    },
  );

  testWidgets('a 10,000-line note opens, reads, and takes an edit', (
    tester,
  ) async {
    final String large = <String>[
      for (int i = 0; i < 2500; i++)
        '## Section $i\n\nParagraph $i with **bold** and `code`.\n',
    ].join('\n');
    expect('\n'.allMatches(large).length, greaterThan(9990));

    await createVaultAndNote(tester, 'Big', 'Large');
    await leaveEditor(tester, 'Large.md');
    final File onDisk = noteFile('Big/Large.md');
    onDisk.writeAsStringSync(large, flush: true);

    final Stopwatch watch = Stopwatch()..start();
    await app.openNote('Large.md');
    await pumpUntilFound(tester, editorField());
    final int openMs = watch.elapsedMilliseconds;

    watch.reset();
    await tapWhenShown(tester, find.byTooltip('Read'));
    await pumpUntilFound(tester, find.text('Section 0'));
    final int readMs = watch.elapsedMilliseconds;

    await tapWhenShown(tester, find.byTooltip('Edit'));
    watch.reset();
    await tester.enterText(editorField(), '${large}The end.\n');
    await tester.pump();
    final int editMs = watch.elapsedMilliseconds;
    await pumpUntilFound(tester, find.text('Saved'));

    // ignore: avoid_print
    print(
      'M3 large note [${Platform.operatingSystem}]: open ${openMs}ms, '
      'to Reading ${readMs}ms, replace text and repaint ${editMs}ms',
    );
    expect(onDisk.readAsStringSync(), '${large}The end.\n');
  });
}
