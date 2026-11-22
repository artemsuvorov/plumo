import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/design/design.dart';
import 'package:plumo/features/markdown/presentation/markdown_editing_controller.dart';
import 'package:plumo/features/markdown/presentation/markdown_view.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/notes/presentation/find_bar.dart';
import 'package:plumo/features/notes/presentation/note_editor_page.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../../support/plumo_test_theme.dart';
import '../../../support/vault_fakes.dart';

/// Past the undo history's 500 ms throttle and the autosave delay.
const Duration _settled = Duration(seconds: 1);

void main() {
  late FakeVaultStorage disk;

  Future<void> openEditor(
    WidgetTester tester,
    String content, {
    EditorMode mode = EditorMode.livePreview,
  }) async {
    disk = FakeVaultStorage()..addFile('Idea.md', content);
    final NoteService notes = NoteService(SerializedVaultStorage(disk));
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: NoteEditorPage(
          notes: notes,
          path: VaultPath.parse('Idea.md'),
          initialMode: mode,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  final Finder editorField = find.byWidgetPredicate(
    (Widget w) => w is TextField && w.controller is MarkdownEditingController,
  );
  final Finder findField = find.descendant(
    of: find.byType(FindBar),
    matching: find.byType(TextField),
  );

  MarkdownEditingController editor(WidgetTester tester) =>
      tester.widget<TextField>(editorField).controller!
          as MarkdownEditingController;

  Future<void> ctrlF(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await tester.pumpAndSettle();
  }

  Future<void> focusEditorAt(WidgetTester tester, int offset) async {
    await tester.tap(editorField);
    await tester.pump();
    editor(tester).selection = TextSelection.collapsed(offset: offset);
    await tester.pump(_settled);
  }

  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(findField, query);
    await tester.pumpAndSettle();
  }

  Future<void> next(WidgetTester tester) async {
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  Future<void> previous(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
    await tester.pumpAndSettle();
  }

  /// Whether the editor shows any find highlight.
  bool highlighted(WidgetTester tester) {
    final TextSpan shown = editor(
      tester,
    ).buildTextSpan(context: tester.element(editorField), withComposing: false);
    bool any = false;
    shown.visitChildren((InlineSpan span) {
      any |= span.style?.backgroundColor != null;
      return true;
    });
    return any;
  }

  TextSelection range(int start, int end) =>
      TextSelection(baseOffset: start, extentOffset: end);

  String status(WidgetTester tester) => tester
      .widgetList<Text>(
        find.descendant(of: find.byType(FindBar), matching: find.byType(Text)),
      )
      .map((Text t) => t.data ?? '')
      .firstWhere(
        (String s) => s == 'No matches' || s.contains(' of ') || s.isEmpty,
        orElse: () => '',
      );

  for (final EditorMode mode in <EditorMode>[
    EditorMode.livePreview,
    EditorMode.source,
  ]) {
    group('in ${mode.label}', () {
      testWidgets('Ctrl+F opens the bar and Enter walks the matches round', (
        tester,
      ) async {
        //                  0    5    10   15
        const String text = 'cat Cat dog CAT\n';
        await openEditor(tester, text, mode: mode);
        await focusEditorAt(tester, 0);

        await ctrlF(tester);
        expect(find.byType(FindBar), findsOne);
        expect(tester.widget<TextField>(findField).focusNode!.hasFocus, isTrue);

        await search(tester, 'cat');
        expect(status(tester), '1 of 3');
        expect(
          editor(tester).selection,
          const TextSelection.collapsed(offset: 0),
          reason: 'typing does not move the selection',
        );

        await next(tester);
        expect(editor(tester).selection, range(0, 3));
        expect(status(tester), '1 of 3');
        await next(tester);
        expect(editor(tester).selection, range(4, 7));
        expect(status(tester), '2 of 3');
        await next(tester);
        expect(editor(tester).selection, range(12, 15));
        expect(status(tester), '3 of 3');
        await next(tester);
        expect(editor(tester).selection, range(0, 3), reason: 'past the last');
        expect(status(tester), '1 of 3');

        await previous(tester);
        expect(editor(tester).selection, range(12, 15), reason: 'before first');
        expect(status(tester), '3 of 3');

        await tester.sendKeyEvent(LogicalKeyboardKey.f3);
        await tester.pumpAndSettle();
        expect(editor(tester).selection, range(0, 3));

        expect(editor(tester).text, text);
        expect(disk.textOf('Idea.md'), text);
        expect(disk.writeCount, 0);
      });

      testWidgets('the first match is the one at or after the caret', (
        tester,
      ) async {
        await openEditor(tester, 'a x a x a\n', mode: mode);
        await focusEditorAt(tester, 3);
        await ctrlF(tester);

        await search(tester, 'a');
        expect(status(tester), '2 of 3');
        await next(tester);
        expect(editor(tester).selection, range(4, 5));
      });

      testWidgets('an empty query finds nothing and moves nothing', (
        tester,
      ) async {
        await openEditor(tester, 'one two\n', mode: mode);
        await focusEditorAt(tester, 2);
        await ctrlF(tester);

        expect(status(tester), '');
        await next(tester);
        await previous(tester);
        expect(
          editor(tester).selection,
          const TextSelection.collapsed(offset: 2),
        );
        final Iterable<IconButton> buttons = tester.widgetList<IconButton>(
          find.descendant(
            of: find.byType(FindBar),
            matching: find.byType(IconButton),
          ),
        );
        expect(
          buttons.where((IconButton b) => b.onPressed == null),
          hasLength(2),
          reason: 'previous and next are disabled',
        );
      });

      testWidgets('no match says so and moves nothing', (tester) async {
        await openEditor(tester, 'one two\n', mode: mode);
        await focusEditorAt(tester, 2);
        await ctrlF(tester);

        await search(tester, 'three');
        expect(status(tester), 'No matches');
        await next(tester);
        await previous(tester);
        expect(
          editor(tester).selection,
          const TextSelection.collapsed(offset: 2),
        );
      });

      testWidgets('matches ignore case and Unicode form', (tester) async {
        // The first two words are "yolka" in capitals and in small letters;
        // the second "cafe" has a combining acute accent (NFD).
        const String text =
            '\u0401\u041B\u041A\u0410 \u0451\u043B\u043A\u0430 '
            'caf\u00E9 cafe\u0301 cafe\n';
        await openEditor(tester, text, mode: mode);
        await focusEditorAt(tester, 0);
        await ctrlF(tester);

        await search(tester, '\u0451\u043B\u043A\u0430');
        expect(status(tester), '1 of 2');

        await search(tester, 'caf\u00E9');
        expect(status(tester), '1 of 2', reason: 'NFC and NFD, not plain e');
        await next(tester);
        await next(tester);
        final int nfd = text.indexOf('cafe\u0301');
        expect(editor(tester).selection, range(nfd, nfd + 5));
        expect(editor(tester).text, text);
      });

      testWidgets('Escape closes, clears the highlights, keeps the selection', (
        tester,
      ) async {
        await openEditor(tester, 'one two one\n', mode: mode);
        await focusEditorAt(tester, 0);
        await ctrlF(tester);
        await search(tester, 'one');
        await next(tester);
        await next(tester);
        expect(highlighted(tester), isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        expect(find.byType(FindBar), findsNothing);
        expect(editor(tester).selection, range(8, 11));
        expect(
          tester.widget<TextField>(editorField).focusNode!.hasFocus,
          isTrue,
        );
        expect(highlighted(tester), isFalse);
      });

      testWidgets('the selected text becomes the query', (tester) async {
        await openEditor(tester, 'one two one\n', mode: mode);
        await focusEditorAt(tester, 0);
        editor(tester).selection = range(0, 3);
        await tester.pump();

        await ctrlF(tester);

        expect(tester.widget<TextField>(findField).controller!.text, 'one');
        expect(status(tester), '1 of 2');
      });
    });
  }

  testWidgets('a click on next or previous keeps typing in the field', (
    tester,
  ) async {
    await openEditor(tester, 'one two one\n');
    await focusEditorAt(tester, 0);
    await ctrlF(tester);
    await search(tester, 'one');

    await tester.tap(find.byTooltip('Next match (Enter)'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(findField).focusNode!.hasFocus, isTrue);
    await tester.tap(find.byTooltip('Previous match (Shift+Enter)'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(findField).focusNode!.hasFocus, isTrue);
    expect(editor(tester).selection, range(8, 11));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  group('find never edits, saves, or adds to undo', () {
    testWidgets('an unsaved edit stays the only thing to undo', (tester) async {
      await openEditor(tester, 'one two one\n');
      await focusEditorAt(tester, 0);
      await tester.enterText(editorField, 'one two one three\n');
      await tester.pump(_settled);
      expect(disk.writeCount, 1);
      expect(find.text('Saved'), findsOne);

      await ctrlF(tester);
      await search(tester, 'one');
      await next(tester);
      await next(tester);
      await previous(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(_settled);

      expect(editor(tester).text, 'one two one three\n');
      expect(disk.writeCount, 1, reason: 'nothing more to save');
      expect(find.text('Saved'), findsOne);

      await tester.tap(find.byTooltip('Undo'));
      await tester.pump(_settled);
      expect(editor(tester).text, 'one two one\n', reason: 'one undo step');
      expect(disk.writeCount, 2);
    });

    testWidgets('an edit while finding counts the matches again', (
      tester,
    ) async {
      await openEditor(tester, 'one two\n');
      await focusEditorAt(tester, 0);
      await ctrlF(tester);
      await search(tester, 'one');
      expect(status(tester), '1 of 1');

      await tester.enterText(editorField, 'one two one\n');
      await tester.pump();

      expect(status(tester), '1 of 2');
      expect(find.byType(FindBar), findsOne);
    });
  });

  group('in Reading', () {
    // Reading searches the formatted text: "**cat**" is "cat", the code
    // "`cat`" is "cat", and the wiki link [[Cat|kitty]] is "kitty".
    const String note =
        '# Cat\n\nA **cat**, `cat` and [cat](https://example.com).\n\n'
        '[[Cat|kitty]] cat\n';

    /// The texts drawn with the current match's background in Reading.
    List<String> currentInReading(WidgetTester tester) {
      final PlumoColors colors = PlumoColors.of(
        tester.element(find.byType(MarkdownView)),
      );
      final List<String> out = <String>[];
      for (final RichText r in tester.widgetList<RichText>(
        find.descendant(
          of: find.byType(MarkdownView),
          matching: find.byType(RichText),
        ),
      )) {
        r.text.visitChildren((InlineSpan span) {
          if (span is TextSpan &&
              span.style?.backgroundColor == colors.findCurrent) {
            out.add(span.text ?? '');
          }
          return true;
        });
      }
      return out;
    }

    testWidgets('Ctrl+F finds in what is shown and walks it round', (
      tester,
    ) async {
      await openEditor(tester, note, mode: EditorMode.reading);

      await ctrlF(tester);
      expect(find.byType(FindBar), findsOne);
      await search(tester, 'cat');
      expect(status(tester), '1 of 5');
      expect(currentInReading(tester), <String>['Cat']);

      for (final String expected in <String>[
        '2 of 5',
        '3 of 5',
        '4 of 5',
        '5 of 5',
        '1 of 5',
      ]) {
        await next(tester);
        expect(status(tester), expected);
      }
      await previous(tester);
      expect(status(tester), '5 of 5');
      expect(currentInReading(tester), <String>['cat']);

      await search(tester, 'kitty');
      expect(status(tester), '1 of 1');
      expect(currentInReading(tester), <String>['kitty']);

      expect(disk.textOf('Idea.md'), note);
      expect(disk.writeCount, 0);
    });

    testWidgets('an empty query and no match show nothing', (tester) async {
      await openEditor(tester, note, mode: EditorMode.reading);
      await ctrlF(tester);

      expect(status(tester), '');
      await next(tester);
      expect(currentInReading(tester), isEmpty);

      await search(tester, 'dog');
      expect(status(tester), 'No matches');
      await next(tester);
      await previous(tester);
      expect(currentInReading(tester), isEmpty);
    });

    testWidgets('matches ignore case and Unicode form', (tester) async {
      await openEditor(
        tester,
        '**CAFE\u0301** and caf\u00E9.\n',
        mode: EditorMode.reading,
      );
      await ctrlF(tester);

      await search(tester, 'caf\u00E9');
      expect(status(tester), '1 of 2');
      expect(currentInReading(tester), <String>['CAFE\u0301']);
    });

    testWidgets('a match far down is scrolled into view', (tester) async {
      final String long = <String>[
        for (int i = 0; i < 150; i++) 'Filler paragraph $i.',
        'The needle is here.',
        for (int i = 0; i < 20; i++) 'Tail paragraph $i.',
      ].join('\n\n');
      await openEditor(tester, '$long\n', mode: EditorMode.reading);
      expect(find.text('The needle is here.').hitTestable(), findsNothing);
      await ctrlF(tester);

      await search(tester, 'needle');

      expect(status(tester), '1 of 1');
      expect(find.text('The needle is here.').hitTestable(), findsOne);
    });

    testWidgets('switching modes keeps the bar and counts again', (
      tester,
    ) async {
      await openEditor(tester, note);
      await focusEditorAt(tester, 0);
      await ctrlF(tester);
      await search(tester, 'cat');
      expect(status(tester), '1 of 6', reason: 'the source has [[Cat|...');

      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await tester.pumpAndSettle();

      expect(find.byType(MarkdownView), findsOne);
      expect(find.byType(FindBar), findsOne);
      expect(status(tester), '1 of 5');

      await tester.tap(find.byTooltip('Edit'));
      await tester.pumpAndSettle();
      expect(status(tester), '1 of 6');
      expect(editor(tester).text, note);
      expect(disk.writeCount, 0);
    });

    // ADR-019: Reading shows the properties block's content as written,
    // and Find searches it there too.
    const String withProperties =
        '---\nstatus: draft\ntags: [draft]\n---\nA draft, still a draft.\n';

    testWidgets('finds in the properties block, then in the body', (
      tester,
    ) async {
      await openEditor(tester, withProperties, mode: EditorMode.reading);
      await ctrlF(tester);
      await search(tester, 'draft');
      // Two in the content, two in the body; the chip is not counted.
      expect(status(tester), '1 of 4');
      expect(currentInReading(tester), <String>['draft']);
      await next(tester);
      await next(tester);
      expect(status(tester), '3 of 4');
      expect(disk.writeCount, 0);
    });

    testWidgets('a current match in the properties block stays current '
        'in the editor', (tester) async {
      await openEditor(tester, withProperties, mode: EditorMode.source);
      // The caret between the body's two matches: without the mapping the
      // editor would start at the body's second one.
      await focusEditorAt(tester, withProperties.indexOf('still'));
      await ctrlF(tester);
      await search(tester, 'draft');
      expect(status(tester), '4 of 4');

      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await tester.pumpAndSettle();
      expect(status(tester), '1 of 4');

      await tester.tap(find.byTooltip('Edit'));
      await tester.pumpAndSettle();
      // The first match in the source is the one in `status: draft`.
      expect(status(tester), '1 of 4');
      expect(editor(tester).text, withProperties);
    });
  });

  testWidgets("on a phone, Find is in the note's menu", (tester) async {
    await openEditor(tester, 'one two one\n');
    expect(find.byTooltip('Backlinks'), findsOne, reason: 'touch layout');

    await tester.tap(find.byTooltip('View mode'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Find in note'));
    await tester.pumpAndSettle();

    expect(find.byType(FindBar), findsOne);
    expect(tester.widget<TextField>(findField).focusNode!.hasFocus, isTrue);
    await search(tester, 'one');
    expect(status(tester), '1 of 2');
    await tester.tap(find.byTooltip('Next match (Enter)'));
    await tester.pumpAndSettle();
    expect(editor(tester).selection, range(0, 3));
    await tester.tap(find.byTooltip('Previous match (Shift+Enter)'));
    await tester.pumpAndSettle();
    expect(editor(tester).selection, range(8, 11));
    await tester.tap(find.byTooltip('Close find'));
    await tester.pumpAndSettle();
    expect(find.byType(FindBar), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
