import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/markdown/presentation/properties_view.dart';
import 'package:plumo/features/notes/domain/entry_name.dart';
import 'package:plumo/features/notes/presentation/find_bar.dart';
import 'package:plumo/features/notes/presentation/note_editor_page.dart';
import 'package:plumo/features/search/presentation/note_search.dart';
import 'package:plumo/features/search/presentation/search_page.dart';
import 'package:plumo/features/search/presentation/search_panel.dart';

import 'support/app_driver.dart';

/// Metadata milestone smoke test on the real platform (ADR-019): front
/// matter in all three modes, tag navigation from a chip, an inline tag
/// and Ctrl+click, Find in the properties block, and a file with a
/// byte-order mark and CRLF that keeps its bytes until it is edited, and
/// its block byte for byte after.
///
/// Text and clicks come through the test binding, not a real keyboard,
/// mouse, or input method; those stay on the manual checklist.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('metadata');
  });

  tearDown(() => AppDriver.deleteDirectories(documents, support));

  Uint8List crlfWithBom(String text) => Uint8List.fromList(<int>[
    0xEF, 0xBB, 0xBF, //
    ...utf8.encode(text.replaceAll('\n', '\r\n')),
  ]);

  testWidgets('front matter and tags across modes, search, and saving', (
    tester,
  ) async {
    const String block =
        '---\n'
        'tags: [Work, plumo/m1]\n'
        'status: draft   # kept as written\n'
        '---\n';
    const String body =
        '# Plan\n\n'
        'A draft with #todo and \u{1F600} <b title="#no">x</b>.\n';
    const String original = block + body;

    final AppDriver app = AppDriver(
      tester,
      documents: documents,
      support: support,
    );
    await app.start();
    await app.createVault('Garden');
    await app.createNote('Plan');
    await app.leaveNote('Plan.md');
    await app.createNote('Other');
    await tester.enterText(app.editorField(), 'Also #todo, and #work.\n');
    await app.pumpUntilFound(find.text('Saved'));
    await app.leaveNote('Other.md');

    // Another program writes the note while it is closed.
    final File onDisk = app.noteFile('Garden/Plan.md');
    onDisk.writeAsBytesSync(crlfWithBom(original), flush: true);
    // There is no file watcher (M4): the index reconciles an outside change
    // when the vault opens, so the app starts again, as after a restart.
    await app.start();
    await app.openNote('Plan.md');
    expect(app.editorText(), original, reason: 'edited with LF');

    Future<void> chooseMode(EditorMode mode) async {
      await app.tapWhenShown(find.byTooltip('View mode'));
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

    // 1. Every mode shows the note; none writes it.
    for (final EditorMode mode in <EditorMode>[
      EditorMode.reading,
      EditorMode.source,
      EditorMode.livePreview,
      EditorMode.reading,
    ]) {
      await chooseMode(mode);
      await tester.pump(const Duration(milliseconds: 1500));
      expect(
        onDisk.readAsBytesSync(),
        crlfWithBom(original),
        reason: mode.label,
      );
    }
    expect(find.text('Saved'), findsNothing);

    // 2. Reading: the properties block, not a rule and a heading.
    expect(find.byType(PropertiesView), findsOne);
    expect(find.text('#Work'), findsOne);
    expect(find.textContaining('status: draft   # kept as written'), findsOne);
    expect(find.text('Plan'), findsWidgets);

    /// The titles of the notes search lists, once the index has them. The
    /// desktop panel shows [SearchResultRow]s; a phone's [SearchPage] shows
    /// list tiles.
    Future<List<String>> found() async {
      if (app.workspace) {
        await app.pumpUntilFound(find.byType(SearchResultRow));
        return <String>[
          for (final SearchResultRow r in tester.widgetList<SearchResultRow>(
            find.byType(SearchResultRow),
          ))
            noteTitleOf(r.hit.note),
        ];
      }
      final Finder tiles = find.descendant(
        of: find.byType(SearchPage),
        matching: find.byType(ListTile),
      );
      await app.pumpUntilFound(tiles);
      return <String>[
        for (final ListTile t in tester.widgetList<ListTile>(tiles))
          (t.title! as Text).data!,
      ];
    }

    Future<void> closeSearch() async {
      if (app.workspace) {
        await app.tapWhenShown(find.byTooltip('Close search'));
      } else {
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
      await app.pumpUntilGone(
        find.byType(app.workspace ? SearchPanel : SearchPage),
      );
    }

    // 3. A tag chip finds its notes, by key: #Work and #work.
    await tester.tap(find.text('#Work'));
    await tester.pumpAndSettle();
    expect(await found(), <String>['Other', 'Plan']);
    // Labeled by the first occurrence by path: Other.md writes #work.
    expect(find.text('2 notes tagged #work'), findsOne);
    await closeSearch();

    // 4. An inline tag in Reading, tapped through the real hit test.
    // The span's screen-reader label is "tag todo", so the tap goes to
    // where the paragraph lays out the drawn "#todo".
    final RenderParagraph paragraph = tester
        .renderObjectList<RenderParagraph>(find.byType(RichText))
        .firstWhere(
          (RenderParagraph r) => r.text
              .toPlainText(includeSemanticsLabels: false)
              .contains('#todo'),
        );
    final String drawn = paragraph.text.toPlainText(
      includeSemanticsLabels: false,
    );
    final int tagAt = drawn.indexOf('#todo');
    final TextBox box = paragraph
        .getBoxesForSelection(
          TextSelection(baseOffset: tagAt + 1, extentOffset: tagAt + 4),
        )
        .first;
    await tester.tapAt(paragraph.localToGlobal(box.toRect().center));
    await tester.pumpAndSettle();
    expect(await found(), <String>['Other', 'Plan']);
    await closeSearch();

    // 5. Find in note in Reading searches the properties block first.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await tester.pumpAndSettle();
    if (find.byType(FindBar).evaluate().isEmpty) {
      // A phone has Find in the note's menu.
      await app.tapWhenShown(find.byTooltip('View mode'));
      await app.tapWhenShown(find.text('Find in note'));
    }
    await tester.enterText(
      find.descendant(
        of: find.byType(FindBar),
        matching: find.byType(TextField),
      ),
      'draft',
    );
    await tester.pumpAndSettle();
    expect(
      find.text('1 of 2'),
      findsOne,
      reason: 'one in the block, one in the body',
    );
    await app.tapWhenShown(find.byTooltip('Close find'));

    // 6. Live Preview: Ctrl+click on a tag (desktop), never in HTML.
    await chooseMode(EditorMode.livePreview);
    if (app.workspace) {
      final EditableTextState field = tester.state<EditableTextState>(
        find.descendant(
          of: app.editorField(),
          matching: find.byType(EditableText),
        ),
      );
      Offset at(String before) => field.renderEditable.localToGlobal(
        field.renderEditable
            .getLocalRectForCaret(TextPosition(offset: before.length))
            .center,
      );
      Future<void> ctrlClick(Offset where) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.tapAt(where, kind: PointerDeviceKind.mouse);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      final String text = app.editorText();
      await ctrlClick(at(text.substring(0, text.indexOf('#no') + 2)));
      expect(find.byType(SearchPanel), findsNothing);
      await ctrlClick(at(text.substring(0, text.indexOf('#todo') + 3)));
      expect(await found(), <String>['Other', 'Plan']);
      await closeSearch();
    }

    // 7. An edit of the body saves in the file's format; the block keeps
    // every byte.
    const String edited = '${original}Added #later\n';
    await tester.enterText(app.editorField(), edited);
    await app.pumpUntilFound(find.text('Saved'));
    final Uint8List saved = onDisk.readAsBytesSync();
    expect(saved, crlfWithBom(edited));
    final Uint8List blockBytes = crlfWithBom(block);
    expect(saved.sublist(0, blockBytes.length), blockBytes);

    await chooseMode(EditorMode.reading);
    await app.pumpUntilFound(find.textContaining('Added', findRichText: true));
    await app.leaveNote('Plan.md');
    expect(onDisk.readAsBytesSync(), crlfWithBom(edited));
  });
}
