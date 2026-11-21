import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/design/design.dart';
import 'package:plumo/features/markdown/presentation/markdown_editing_controller.dart';
import 'package:plumo/features/markdown/presentation/markdown_toolbar.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/notes/presentation/link_suggestion_views.dart';
import 'package:plumo/features/notes/presentation/note_editor_page.dart';
import 'package:plumo/features/search/application/note_catalog.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../../support/plumo_test_theme.dart';
import '../../../support/vault_fakes.dart';

VaultPath _p(String path) => VaultPath.parse(path);

/// A catalog that lists what it was given, as an index behind the files
/// would.
final class _ListedCatalog implements NoteCatalog {
  _ListedCatalog(this.listed);

  final List<VaultPath> listed;

  @override
  Future<List<VaultPath>> notes() async => listed;
}

final TargetPlatformVariant _desktop = TargetPlatformVariant.only(
  TargetPlatform.windows,
);

void main() {
  late FakeVaultStorage disk;

  Future<void> openEditor(
    WidgetTester tester, {
    NoteCatalog? catalog,
    bool desktop = false,
  }) async {
    final NoteService notes = NoteService(
      SerializedVaultStorage(disk),
      catalog: catalog,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: desktop
            ? buildPlumoTheme(PlumoColors.light, density: PlumoDensity.compact)
            : plumoTestTheme,
        home: NoteEditorPage(
          notes: notes,
          path: _p('Notes.md'),
          initialMode: EditorMode.source,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  setUp(() {
    disk = FakeVaultStorage()
      ..addFile('Notes.md', '')
      ..addFile('Plan.md', '# Plan\n')
      ..addFile('Planets.md', '')
      ..addFile('Ideas.md', '');
  });

  final Finder editorField = find.byWidgetPredicate(
    (Widget w) => w is TextField && w.controller is MarkdownEditingController,
  );

  MarkdownEditingController editor(WidgetTester tester) =>
      tester.widget<TextField>(editorField).controller!
          as MarkdownEditingController;

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(editorField, text);
    await tester.pumpAndSettle();
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  List<String> listed(WidgetTester tester) => <String>[
    for (final Text t in tester.widgetList<Text>(
      find.descendant(
        of: find.byType(LinkSuggestionList),
        matching: find.byType(Text),
      ),
    ))
      t.textSpan?.toPlainText() ?? t.data ?? '',
  ];

  group('on desktop', () {
    testWidgets('typing [[ suggests notes; Enter writes the link', (
      tester,
    ) async {
      await openEditor(tester, desktop: true);
      await type(tester, 'See [[pla');

      expect(find.byType(LinkSuggestionList), findsOne);
      expect(listed(tester), <String>[
        'Plan',
        'the vault',
        'Planets',
        'the vault',
      ]);

      await key(tester, LogicalKeyboardKey.enter);

      expect(editor(tester).text, 'See [[Plan]]');
      expect(
        editor(tester).selection,
        const TextSelection.collapsed(offset: 12),
      );
      expect(find.byType(LinkSuggestionList), findsNothing);
    }, variant: _desktop);

    testWidgets('arrows choose, Tab writes, Esc closes', (tester) async {
      await openEditor(tester, desktop: true);
      await type(tester, '[[pla');
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.tab);
      expect(editor(tester).text, '[[Planets]]');

      await type(tester, '[[pla');
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.byType(LinkSuggestionList), findsNothing);
      expect(editor(tester).text, '[[pla');
      // Still closed while typing on in the same link.
      await type(tester, '[[plan');
      expect(find.byType(LinkSuggestionList), findsNothing);
    }, variant: _desktop);

    testWidgets('a click writes the link and keeps the keyboard in the note', (
      tester,
    ) async {
      await openEditor(tester, desktop: true);
      await type(tester, '[[ide');
      await tester.tap(find.text('Ideas'));
      await tester.pumpAndSettle();

      expect(editor(tester).text, '[[Ideas]]');
      expect(tester.widget<TextField>(editorField).focusNode!.hasFocus, isTrue);
    }, variant: _desktop);

    testWidgets('notes with the same title get the shortest unique path', (
      tester,
    ) async {
      disk.addFile('Work/Plan.md', '');
      await openEditor(tester, desktop: true);
      await type(tester, '[[plan');

      expect(listed(tester).take(4), <String>[
        'Plan',
        'the vault',
        'Plan',
        'Work',
      ]);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.enter);
      expect(editor(tester).text, '[[Work/Plan]]');
    }, variant: _desktop);

    testWidgets('nothing is suggested in code', (tester) async {
      await openEditor(tester, desktop: true);
      // An unclosed fence is code to the end of the note.
      await type(tester, '```\n[[pla');
      expect(find.byType(LinkSuggestionList), findsNothing);
    }, variant: _desktop);

    testWidgets('a note the catalog has not seen with the same title makes '
        'the link a path', (tester) async {
      // The catalog, like an index behind the files, lists one Plan.
      disk.addFile('Archive/Plan.md', '');
      await openEditor(
        tester,
        desktop: true,
        catalog: _ListedCatalog(<VaultPath>[_p('Plan.md'), _p('Notes.md')]),
      );
      await type(tester, '[[pla');
      expect(listed(tester), <String>['Plan', 'the vault']);

      await key(tester, LogicalKeyboardKey.enter);

      // Two notes are called Plan on disk: this one, at the root, is named
      // from the root.
      expect(editor(tester).text, '[[/Plan]]');
    }, variant: _desktop);

    testWidgets('a note gone before it is written is explained, not written', (
      tester,
    ) async {
      await openEditor(tester, desktop: true);
      await type(tester, '[[ide');
      disk.files.remove(_p('Ideas.md'));

      await key(tester, LogicalKeyboardKey.enter);

      expect(editor(tester).text, '[[ide');
      expect(find.textContaining('"Ideas" cannot be linked'), findsOne);
    }, variant: _desktop);

    testWidgets('one undo takes the link back, and it is saved', (
      tester,
    ) async {
      await openEditor(tester, desktop: true);
      await type(tester, '[[pla');
      // A person's next key comes later than the undo history's throttle.
      await tester.pump(const Duration(milliseconds: 600));
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(seconds: 1));
      expect(disk.textOf('Notes.md'), '[[Plan]]');

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(editor(tester).text, '[[pla');
    }, variant: _desktop);

    testWidgets('text an input method is composing is not doubled or lost', (
      tester,
    ) async {
      await openEditor(tester, desktop: true);
      await tester.tap(editorField);
      await tester.pump();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'See [[pla',
          selection: TextSelection.collapsed(offset: 9),
          composing: TextRange(start: 6, end: 9),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(LinkSuggestionList), findsOne);

      await key(tester, LogicalKeyboardKey.enter);

      expect(editor(tester).text, 'See [[Plan]]');
      expect(editor(tester).value.composing, TextRange.empty);
      expect(tester.testTextInput.editingState?['text'], 'See [[Plan]]');
    }, variant: _desktop);

    testWidgets('Tab works as before once nothing is suggested', (
      tester,
    ) async {
      await openEditor(tester, desktop: true);
      await type(tester, '- item');
      await key(tester, LogicalKeyboardKey.tab);
      expect(editor(tester).text, '- item    ');
    }, variant: _desktop);
  });

  group('on a phone', () {
    testWidgets('a strip above the keyboard takes the place of the formatting '
        'buttons, and a tap writes the link', (tester) async {
      await openEditor(tester);
      expect(find.byType(MarkdownToolbar), findsOne);
      await type(tester, '[[pla');

      expect(find.byType(LinkSuggestionStrip), findsOne);
      expect(find.byType(MarkdownToolbar), findsNothing);
      await tester.tap(
        find
            .descendant(
              of: find.byType(LinkSuggestionStrip),
              matching: find.byType(TextButton),
            )
            .first,
      );
      await tester.pumpAndSettle();

      expect(editor(tester).text, '[[Plan]]');
      expect(
        tester.widget<TextField>(editorField).focusNode!.hasFocus,
        isTrue,
        reason: 'the keyboard stays up',
      );
      expect(find.byType(LinkSuggestionStrip), findsNothing);
      expect(find.byType(MarkdownToolbar), findsOne);
    });
  });
}
