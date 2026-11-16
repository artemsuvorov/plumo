import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/notes/presentation/note_editor_page.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

import '../../../support/vault_fakes.dart';
import '../../../support/plumo_test_theme.dart';

/// Longer than the autosave delay, so a scheduled save has run.
const Duration _afterAutosave = Duration(seconds: 1);

void main() {
  late FakeVaultStorage disk;

  /// Shows a start page and opens `Idea.md` from it, so the editor can be
  /// left with Back.
  Future<void> openEditor(WidgetTester tester, {String content = ''}) async {
    disk = FakeVaultStorage()..addFile('Idea.md', content);
    final NoteService notes = NoteService(SerializedVaultStorage(disk));
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (BuildContext context) => NoteEditorPage(
                    notes: notes,
                    path: VaultPath.parse('Idea.md'),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
  }

  String editorText(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  testWidgets('shows the note and writes nothing by opening it', (
    tester,
  ) async {
    await openEditor(tester, content: '# Idea\n');

    expect(find.text('Idea'), findsOneWidget, reason: 'title without .md');
    expect(editorText(tester), '# Idea\n');
    expect(find.text('Saved'), findsNothing);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(NoteEditorPage), findsNothing);
    expect(disk.writeCount, 0);
  });

  group('keyboard', () {
    TextField field(WidgetTester tester) =>
        tester.widget<TextField>(find.byType(TextField));

    Future<void> focusAt(WidgetTester tester, int offset) async {
      await tester.tap(find.byType(TextField));
      await tester.pump();
      field(tester).controller!.selection = TextSelection.collapsed(
        offset: offset,
      );
      // Past the undo history's 500 ms throttle, as a person would be.
      await tester.pump(const Duration(milliseconds: 600));
    }

    testWidgets('Tab indents in a code block and keeps focus in the editor', (
      tester,
    ) async {
      const String code = '```\nif (x) {\nreturn;\n}\n```\n';
      await openEditor(tester, content: code);
      await focusAt(tester, code.indexOf('return'));

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      expect(editorText(tester), '```\nif (x) {\n    return;\n}\n```\n');
      expect(field(tester).focusNode!.hasFocus, isTrue);
      expect(
        field(tester).controller!.selection,
        TextSelection.collapsed(offset: code.indexOf('return') + 4),
      );
    });

    testWidgets('Space after Tab presses no control', (tester) async {
      // Before the fix, Tab moved focus to the next control and Space then
      // activated it: here, the note title would open for renaming.
      await openEditor(tester, content: 'text\n');
      await focusAt(tester, 4);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();

      expect(find.text('Note title'), findsNothing);
      expect(find.byTooltip('Read'), findsOne, reason: 'still editing');
      expect(field(tester).focusNode!.hasFocus, isTrue);
    });

    testWidgets('Shift+Tab outdents every selected line', (tester) async {
      await openEditor(tester, content: '\tone\n\ttwo\n');
      await tester.tap(find.byType(TextField));
      await tester.pump();
      field(tester).controller!.selection = const TextSelection(
        baseOffset: 0,
        extentOffset: 9,
      );
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(editorText(tester), 'one\ntwo\n');
      expect(field(tester).focusNode!.hasFocus, isTrue);
    });

    testWidgets('an indent is saved and can be undone', (tester) async {
      await openEditor(tester, content: 'item\n');
      await focusAt(tester, 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump(_afterAutosave);
      await tester.pumpAndSettle();
      expect(disk.textOf('Idea.md'), '    item\n');

      await tester.tap(find.byTooltip('Undo'));
      await tester.pump();
      expect(editorText(tester), 'item\n');
    });
  });

  group('formatting toolbar', () {
    TextField field(WidgetTester tester) =>
        tester.widget<TextField>(find.byType(TextField));

    testWidgets('formats the selection, keeps focus, and is saved', (
      tester,
    ) async {
      await openEditor(tester, content: 'make this bold\n');
      await tester.tap(find.byType(TextField));
      await tester.pump();
      field(tester).controller!.selection = const TextSelection(
        baseOffset: 5,
        extentOffset: 9,
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Bold'));
      await tester.pump();

      expect(editorText(tester), 'make **this** bold\n');
      expect(field(tester).focusNode!.hasFocus, isTrue, reason: 'keyboard up');
      await tester.pump(_afterAutosave);
      await tester.pumpAndSettle();
      expect(disk.textOf('Idea.md'), 'make **this** bold\n');
    });

    testWidgets('Undo and Redo step through button edits', (tester) async {
      await openEditor(tester, content: 'item\n');
      await tester.tap(find.byType(TextField));
      await tester.pump();
      field(tester).controller!.selection = const TextSelection.collapsed(
        offset: 2,
      );
      // The undo history records on a 500 ms throttle; a person's next
      // tap comes later than that.
      await tester.pump(const Duration(milliseconds: 600));

      await tester.tap(find.byTooltip('List'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(editorText(tester), '- item\n');

      await tester.tap(find.byTooltip('Undo'));
      await tester.pump();
      expect(editorText(tester), 'item\n');
      await tester.tap(find.byTooltip('Redo'));
      await tester.pump();
      expect(editorText(tester), '- item\n');
    });

    testWidgets('is not shown while reading', (tester) async {
      await openEditor(tester, content: 'text\n');
      expect(find.byTooltip('Bold'), findsOne);

      await tester.tap(find.byTooltip('Read'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Bold'), findsNothing);
    });
  });

  testWidgets('typing is autosaved and the indicator follows', (tester) async {
    await openEditor(tester);

    await type(tester, 'Hello');
    expect(find.text('Saving…'), findsOneWidget);
    expect(disk.textOf('Idea.md'), '');

    await tester.pump(_afterAutosave);
    expect(find.text('Saved'), findsOneWidget);
    expect(disk.textOf('Idea.md'), 'Hello');
  });

  testWidgets('leaving saves immediately', (tester) async {
    await openEditor(tester);

    await type(tester, 'Quick thought');
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.byType(NoteEditorPage), findsNothing);
    expect(disk.textOf('Idea.md'), 'Quick thought');
  });

  testWidgets('Ctrl+S saves immediately', (tester) async {
    await openEditor(tester);

    await type(tester, 'Now');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(disk.textOf('Idea.md'), 'Now');
    expect(find.text('Saved'), findsOneWidget);
  });

  testWidgets('pausing the app saves immediately', (tester) async {
    await openEditor(tester);

    await type(tester, 'Before the call');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();

    expect(disk.textOf('Idea.md'), 'Before the call');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
  });

  testWidgets('a failed save is shown and can be retried', (tester) async {
    await openEditor(tester);
    disk.failMutations = const StorageIoFailure(null, 'disk full');

    await type(tester, 'Precious');
    await tester.pump(_afterAutosave);

    expect(find.text('Save failed'), findsOneWidget);
    expect(find.textContaining('disk full'), findsOneWidget);
    expect(editorText(tester), 'Precious');

    disk.failMutations = null;
    await tester.tap(find.text('Retry'));
    await tester.pump();

    expect(find.text('Saved'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(disk.textOf('Idea.md'), 'Precious');
  });

  testWidgets('leaving with an unsaveable note asks first', (tester) async {
    await openEditor(tester, content: 'old');
    disk.failMutations = const StorageIoFailure(null, 'disk full');
    await type(tester, 'new');

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Your changes are not saved'), findsOneWidget);

    await tester.tap(find.text('Stay'));
    await tester.pumpAndSettle();
    expect(find.byType(NoteEditorPage), findsOneWidget);
    expect(editorText(tester), 'new');

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard changes'));
    await tester.pumpAndSettle();
    expect(find.byType(NoteEditorPage), findsNothing);

    disk.failMutations = null;
    await tester.pump(_afterAutosave);
    expect(disk.textOf('Idea.md'), 'old', reason: 'discarded, not saved later');
  });

  group('a note changed outside the app', () {
    Future<void> conflict(WidgetTester tester) async {
      await openEditor(tester, content: 'old');
      await type(tester, 'mine');
      disk.addFile('Idea.md', 'theirs');
      await tester.pump(_afterAutosave);
    }

    testWidgets('is not overwritten and offers both versions', (tester) async {
      await conflict(tester);

      expect(find.text('Not saved'), findsOneWidget);
      expect(find.textContaining('changed outside Plumo'), findsOneWidget);
      expect(disk.textOf('Idea.md'), 'theirs');
      expect(editorText(tester), 'mine');
    });

    testWidgets('Keep mine writes the editor text', (tester) async {
      await conflict(tester);

      await tester.tap(find.text('Keep mine'));
      await tester.pump();

      expect(disk.textOf('Idea.md'), 'mine');
      expect(find.text('Saved'), findsOneWidget);
      expect(find.text('Keep mine'), findsNothing);
    });

    testWidgets('Load from disk shows the file text', (tester) async {
      await conflict(tester);

      await tester.tap(find.text('Load from disk'));
      await tester.pump();

      expect(editorText(tester), 'theirs');
      expect(find.text('Load from disk'), findsNothing);
      expect(disk.writeCount, 0);
    });

    testWidgets('leaving while undecided asks first', (tester) async {
      await conflict(tester);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.text('Your changes are not saved'), findsOneWidget);
      await tester.tap(find.text('Discard changes'));
      await tester.pumpAndSettle();
      expect(disk.textOf('Idea.md'), 'theirs');
    });

    testWidgets('a deleted note closes when its disk version is loaded', (
      tester,
    ) async {
      await openEditor(tester, content: 'old');
      await type(tester, 'mine');
      disk.files.clear();
      await tester.pump(_afterAutosave);
      expect(find.textContaining('deleted outside Plumo'), findsOneWidget);

      await tester.tap(find.text('Load from disk'));
      await tester.pumpAndSettle();

      expect(find.byType(NoteEditorPage), findsNothing);
      expect(disk.files, isEmpty);
    });

    testWidgets('is loaded on resume when nothing is unsaved', (tester) async {
      await openEditor(tester, content: 'old');
      disk.addFile('Idea.md', 'edited elsewhere');

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      expect(editorText(tester), 'edited elsewhere');
      expect(disk.writeCount, 0);
    });
  });

  testWidgets('a file that is not UTF-8 text is refused with a message', (
    tester,
  ) async {
    disk = FakeVaultStorage();
    final Uint8List latin1 = Uint8List.fromList(<int>[0x63, 0x61, 0xE9]);
    disk.files[VaultPath.parse('Idea.md')] = latin1;
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: NoteEditorPage(
          notes: NoteService(SerializedVaultStorage(disk)),
          path: VaultPath.parse('Idea.md'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('not valid UTF-8'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(disk.files[VaultPath.parse('Idea.md')], latin1);
  });

  testWidgets('the editor draws no field outline, focused or not', (
    tester,
  ) async {
    await openEditor(tester, content: 'Text');
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();

    final InputDecoration decoration = tester
        .widget<TextField>(find.byType(TextField))
        .decoration!;
    expect(decoration.border, InputBorder.none);
    expect(decoration.enabledBorder, InputBorder.none);
    expect(decoration.focusedBorder, InputBorder.none);
  });
}
