import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/markdown/presentation/markdown_editing_controller.dart';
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
}
