import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:plumo/app/plumo_app.dart';
import 'package:plumo/features/markdown/presentation/markdown_view.dart';
import 'package:plumo/features/notes/presentation/note_editor_page.dart';
import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/data/json_vault_registry.dart';
import 'package:plumo/features/vaults/data/local_vault_locations.dart';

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

  setUp(() async {
    // Android: the app-private locations real vaults use (ADR-007).
    // Desktop: temp folders, so the user's Documents are not touched.
    documents =
        await (Platform.isAndroid
                ? await getApplicationDocumentsDirectory()
                : Directory.systemTemp)
            .createTemp('plumo_m3_docs_');
    support =
        await (Platform.isAndroid
                ? await getApplicationSupportDirectory()
                : Directory.systemTemp)
            .createTemp('plumo_m3_support_');
    opened = <Uri>[];
  });

  tearDown(() async {
    await documents.delete(recursive: true);
    await support.delete(recursive: true);
  });

  Future<void> startApp(WidgetTester tester) async {
    await tester.pumpWidget(
      PlumoApp(
        key: UniqueKey(),
        vaultService: VaultService(
          registry: JsonVaultRegistry(
            File(p.join(support.path, 'vault_registry.json')),
          ),
          locations: LocalVaultLocations(p.join(documents.path, 'Plumo')),
        ),
        // Record instead of leaving the app for a browser.
        openExternalLink: (Uri uri) async {
          opened.add(uri);
          return true;
        },
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pumpUntilFound(WidgetTester tester, Finder finder) async {
    for (int i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(finder, findsWidgets);
  }

  Future<void> tapWhenShown(WidgetTester tester, Finder finder) async {
    await pumpUntilFound(tester, finder);
    await tester.tap(finder.first);
    await tester.pumpAndSettle();
  }

  Future<void> submitName(
    WidgetTester tester,
    String name,
    String confirm,
  ) async {
    await pumpUntilFound(tester, find.byType(AlertDialog));
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      name,
    );
    await tester.tap(find.widgetWithText(TextButton, confirm));
    await tester.pumpAndSettle();
  }

  Finder editorField() => find.descendant(
    of: find.byType(NoteEditorPage),
    matching: find.byType(TextField),
  );

  String editorText(WidgetTester tester) =>
      tester.widget<TextField>(editorField()).controller!.text;

  Future<void> chooseMode(WidgetTester tester, EditorMode mode) async {
    await tapWhenShown(tester, find.byTooltip('View mode'));
    await tester.tap(find.text(mode.label).last);
    await tester.pumpAndSettle();
  }

  /// Leaves the editor and waits until its document is closed, so that a
  /// file written next is not mistaken for a change to an open note.
  Future<void> leaveEditor(WidgetTester tester, String noteInBrowser) async {
    await tester.pageBack();
    await tester.pumpAndSettle();
    for (
      int i = 0;
      i < 50 && find.byType(NoteEditorPage).evaluate().isNotEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(NoteEditorPage), findsNothing);
    await pumpUntilFound(tester, find.text(noteInBrowser));
    await tester.pump(const Duration(milliseconds: 300));
  }

  File noteFile(String relativePath) => File(
    p.joinAll(<String>[documents.path, 'Plumo', ...relativePath.split('/')]),
  );

  /// Creates a vault with one note and leaves the editor open on it.
  Future<void> createVaultAndNote(
    WidgetTester tester,
    String vault,
    String note,
  ) async {
    await startApp(tester);
    await tapWhenShown(tester, find.text('New vault'));
    await submitName(tester, vault, 'Create');
    await tapWhenShown(tester, find.text(vault));
    await tapWhenShown(tester, find.text('Create your first note'));
    await submitName(tester, note, 'Create');
    await pumpUntilFound(tester, editorField());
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
    await tapWhenShown(tester, find.text('Travel'));
    await tapWhenShown(tester, find.text('Trip.md'));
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

      await tapWhenShown(tester, find.text('Imported.md'));
      await pumpUntilFound(tester, editorField());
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
    await tapWhenShown(tester, find.text('Large.md'));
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
