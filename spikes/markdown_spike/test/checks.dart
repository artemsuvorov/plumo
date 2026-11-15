// Spike checks shared by `flutter test` (host) and `integration_test`
// (Windows, Android). Lines starting with OBS are observations to record,
// not assertions.
// ignore_for_file: avoid_print

import 'dart:io';

// The deprecated coupled Material library, to compare its Theme lookup with
// material_ui's. flutter_markdown_plus imports this library.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as old;
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart' as fmp;
import 'package:flutter_test/flutter_test.dart';
import 'package:live_markdown_editor/live_markdown_editor.dart';
import 'package:markdown_spike/fixtures.dart';
import 'package:markdown_spike/main.dart';
import 'package:markdown_spike/model.dart';
import 'package:markdown_spike/reading_view.dart';
import 'package:markdown_spike/styled_controller.dart';
import 'package:material_ui/material_ui.dart';

void obs(String message) => print('OBS [${Platform.operatingSystem}] $message');

SpikeHomeState home(WidgetTester t) => t.state(find.byType(SpikeHome));

Future<void> openTab(WidgetTester t, String label) async {
  await t.ensureVisible(find.text(label));
  await t.pumpAndSettle();
  await t.tap(find.text(label));
  await t.pumpAndSettle();
}

/// Inserts [insert] at the selection the way a platform text input does: by
/// sending the whole new editing value to the attached client.
Future<void> ime(
  WidgetTester t,
  TextEditingController c,
  String insert, {
  bool composing = false,
}) async {
  final TextEditingValue v = c.value;
  final TextSelection sel = v.selection.isValid
      ? v.selection
      : TextSelection.collapsed(offset: v.text.length);
  t.testTextInput.updateEditingValue(
    TextEditingValue(
      text: v.text.replaceRange(sel.start, sel.end, insert),
      selection: TextSelection.collapsed(offset: sel.start + insert.length),
      composing: composing
          ? TextRange(start: sel.start, end: sel.start + insert.length)
          : TextRange.empty,
    ),
  );
  await t.pump();
}

Future<void> chord(
  WidgetTester t,
  LogicalKeyboardKey mod,
  LogicalKeyboardKey k,
) async {
  await t.sendKeyDownEvent(mod);
  await t.sendKeyEvent(k);
  await t.sendKeyUpEvent(mod);
  await t.pump();
}

Color? colorOf(WidgetTester t, String containing) {
  for (final RichText r in t.widgetList<RichText>(find.byType(RichText))) {
    if (r.text.toPlainText().contains(containing)) {
      Color? found;
      r.text.visitChildren((InlineSpan s) {
        if (s is TextSpan &&
            (s.text ?? '').contains(containing.split(' ').first)) {
          found = s.style?.color;
          return false;
        }
        return true;
      });
      return found ?? r.text.style?.color;
    }
  }
  return null;
}

/// The same key sequence on any editor, reported for comparison.
Future<void> keyboardProbe(
  WidgetTester t,
  String name,
  TextEditingController c,
) async {
  String show() =>
      '"${c.text.replaceAll('\n', r'\n')}" sel ${c.selection.start}-${c.selection.end}';
  c.value = const TextEditingValue(
    text: 'one **two** three\nsecond line',
    selection: TextSelection.collapsed(offset: 3),
  );
  await t.pump();
  await ime(t, c, 'X');
  await t.pump(const Duration(seconds: 1));
  await ime(t, c, 'Y');
  await t.pump(const Duration(seconds: 1));
  obs('$name keys: typed XY -> ${show()}');
  await chord(t, LogicalKeyboardKey.control, LogicalKeyboardKey.keyZ);
  obs('$name keys: Ctrl+Z -> ${show()}');
  await chord(t, LogicalKeyboardKey.control, LogicalKeyboardKey.keyY);
  obs('$name keys: Ctrl+Y -> ${show()}');
  await t.sendKeyEvent(LogicalKeyboardKey.home);
  await t.pump();
  obs('$name keys: Home -> ${show()}');
  await t.sendKeyDownEvent(LogicalKeyboardKey.shift);
  await t.sendKeyEvent(LogicalKeyboardKey.end);
  await t.sendKeyUpEvent(LogicalKeyboardKey.shift);
  await t.pump();
  obs('$name keys: Shift+End -> ${show()}');
  await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
  await t.pump();
  obs('$name keys: Down -> ${show()}');
  await chord(t, LogicalKeyboardKey.control, LogicalKeyboardKey.keyA);
  obs('$name keys: Ctrl+A -> ${show()}');
  await t.sendKeyEvent(LogicalKeyboardKey.end);
  await t.pump();
  obs('$name keys: End -> ${show()}');
  await t.sendKeyEvent(LogicalKeyboardKey.backspace);
  await t.pump();
  obs('$name keys: Backspace -> ${show()}');
  await t.sendKeyEvent(LogicalKeyboardKey.delete);
  await t.pump();
  obs('$name keys: Delete at end -> ${show()}');
}

void runChecks() {
  group('Reading: own widgets on the app model', () {
    testWidgets('renders, follows the material_ui theme, links are tappable', (
      WidgetTester t,
    ) async {
      await t.pumpWidget(const SpikeApp());
      await t.pumpAndSettle();
      expect(find.byType(ReadingView), findsOneWidget);
      final Color? c = colorOf(t, 'ordinary Markdown files');
      final Color themed = Theme.of(t.element(find.byType(ReadingView)))
          .textTheme
          .bodyLarge!
          .color!;
      obs('own: body color $c, material_ui theme body color $themed');
      expect(c, themed);

      await t.tap(find.text('Editor modes'));
      await t.pumpAndSettle();
      expect(home(t).lastLink, '[[Editor modes]]');
      expect(find.text('[[not a link]]'), findsNothing);
    });
  });

  group('Reading: flutter_markdown_plus', () {
    testWidgets('Theme lookup under a material_ui app', (WidgetTester t) async {
      late Brightness viaMaterialUi;
      late Brightness viaOldLibrary;
      late Color? sheetColor;
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: Builder(
            builder: (BuildContext context) {
              viaMaterialUi = Theme.of(context).brightness;
              viaOldLibrary = old.Theme.of(context).brightness;
              sheetColor = fmp.MarkdownStyleSheet.fromTheme(
                old.Theme.of(context),
              ).p?.color;
              return const SizedBox();
            },
          ),
        ),
      );
      obs(
        'theme: material_ui Theme.of -> $viaMaterialUi; '
        'package:flutter/material.dart Theme.of -> $viaOldLibrary; '
        'fmp sheet p.color $sheetColor; '
        'same Theme class: ${identical(Theme, old.Theme)}',
      );
    });

    testWidgets('renders the fixture inside the spike app', (
      WidgetTester t,
    ) async {
      await t.pumpWidget(const SpikeApp());
      await openTab(t, 'flutter_markdown_plus');
      final Object? error = t.takeException();
      obs('fmp: exception while rendering: $error');
      final bool literalWiki = find
          .textContaining('[[Editor modes]]', findRichText: true)
          .evaluate()
          .isNotEmpty;
      obs('fmp: wiki link shown as literal text: $literalWiki');
      final Color? body = colorOf(t, 'ordinary');
      final Color themed = Theme.of(t.element(find.byKey(const Key('fmp'))))
          .textTheme
          .bodyLarge!
          .color!;
      obs('fmp: body color $body vs material_ui theme $themed');
    });
  });

  group('Editing: styled source in the standard text field', () {
    testWidgets('spans always equal the text; typing and undo work', (
      WidgetTester t,
    ) async {
      await t.pumpWidget(const SpikeApp());
      await openTab(t, 'Styled source');
      final StyledMarkdownController c = home(t).styled;
      final BuildContext context = t.element(find.byKey(const Key('styled')));
      for (final MapEntry<String, String> v in <String, String>{
        ...formatVariants,
        'fixture': fixture,
      }.entries) {
        c.text = v.value;
        await t.pump();
        final TextSpan span = c.buildTextSpan(
          context: context,
          withComposing: false,
        );
        expect(span.toPlainText(), v.value, reason: v.key);
        expect(c.text, v.value, reason: v.key);
      }

      c.value = const TextEditingValue(
        text: '# T\n',
        selection: TextSelection.collapsed(offset: 4),
      );
      await t.tap(find.byKey(const Key('styled')));
      await t.pump();
      c.selection = const TextSelection.collapsed(offset: 4);
      for (final String ch in 'a **b**'.split('')) {
        await ime(t, c, ch);
      }
      expect(c.text, '# T\na **b**');
      await ime(t, c, 'にほ', composing: true);
      expect(c.text, '# T\na **b**にほ');
      obs('styled: composing range kept by controller: ${c.value.composing}');

      await t.pump(const Duration(seconds: 1));
      await chord(t, LogicalKeyboardKey.control, LogicalKeyboardKey.keyZ);
      obs('styled: after Ctrl+Z text is ${c.text.replaceAll('\n', r'\n')}');
      await keyboardProbe(t, 'styled', c);
    });
  });

  group('Editing: live_markdown_editor', () {
    testWidgets('showing a note in any mode leaves the source unchanged', (
      WidgetTester t,
    ) async {
      await t.pumpWidget(const SpikeApp(dark: false));
      await openTab(t, 'live_markdown_editor');
      final MarkdownEditorController c = home(t).live;
      for (final MapEntry<String, String> v in <String, String>{
        ...formatVariants,
        'crlf': '# Title\r\n\r\nSome **bold** text\r\n- item\r\n',
        'fixture': fixture,
      }.entries) {
        for (final MarkdownEditorMode m in <MarkdownEditorMode>[
          MarkdownEditorMode.raw,
          MarkdownEditorMode.live,
          MarkdownEditorMode.read,
          MarkdownEditorMode.live,
        ]) {
          c.value = TextEditingValue(text: v.value);
          c.mode = m;
          await t.pumpAndSettle();
          expect(c.text, v.value, reason: '${v.key} in ${m.name}');
          obs('lme step: ${v.key} ${m.name} shown; tapping');
          await t.tapAt(t.getCenter(find.byKey(const Key('live'))));
          await t.pumpAndSettle();
          expect(c.text, v.value, reason: '${v.key} in ${m.name} after a tap');
        }
      }
      obs('lme: exception: ${t.takeException()}');
    });

    testWidgets('typing: Live and Raw store the same text', (
      WidgetTester t,
    ) async {
      Future<String> typeIn(
        MarkdownEditorMode mode,
        MarkdownEditingBehavior? b,
      ) async {
        final MarkdownEditorController c = MarkdownEditorController(
          text: '# T\n',
          mode: mode,
        );
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: b == null
                  ? LiveMarkdownEditor(key: UniqueKey(), controller: c)
                  : LiveMarkdownEditor(
                      key: UniqueKey(),
                      controller: c,
                      behavior: b,
                    ),
            ),
          ),
        );
        await t.tapAt(t.getCenter(find.byType(LiveMarkdownEditor)));
        await t.pumpAndSettle();
        obs('lme ${mode.name}: focused');
        c.selection = const TextSelection.collapsed(offset: 4);
        await t.pump();
        for (final String ch in 'a **b** `c`\n- x\n'.split('')) {
          await ime(t, c, ch);
        }
        await ime(t, c, 'y');
        final String result = c.text;
        return result;
      }

      const MarkdownEditingBehavior plain = MarkdownEditingBehavior(
        autoPair: false,
        wrapSelection: false,
        smartLists: false,
        autoCloseFences: false,
      );
      final String live = await typeIn(MarkdownEditorMode.live, plain);
      final String raw = await typeIn(MarkdownEditorMode.raw, plain);
      obs('lme typed (helpers off) live: ${live.replaceAll('\n', r'\n')}');
      obs('lme typed (helpers off) raw:  ${raw.replaceAll('\n', r'\n')}');
      expect(live, raw);
      expect(live, '# T\na **b** `c`\n- x\ny');
      final String defaults = await typeIn(MarkdownEditorMode.live, null);
      obs(
        'lme typed (default helpers) live: ${defaults.replaceAll('\n', r'\n')}',
      );
    });

    testWidgets('composition, keyboard selection, undo and redo', (
      WidgetTester t,
    ) async {
      await t.pumpWidget(const SpikeApp(initialText: 'one **two** three\n'));
      await openTab(t, 'live_markdown_editor');
      final MarkdownEditorController c = home(t).live;
      await t.tapAt(t.getCenter(find.byKey(const Key('live'))));
      await t.pumpAndSettle();
      c.selection = const TextSelection.collapsed(offset: 3);
      await t.pump();

      await ime(t, c, 'に', composing: true);
      obs('lme: composing after first IME update: ${c.value.composing}');
      // Replace the composing text, then commit it, as an IME does.
      t.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'one日本 **two** three\n',
          selection: TextSelection.collapsed(offset: 5),
          composing: TextRange(start: 3, end: 5),
        ),
      );
      await t.pump();
      t.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'one日本 **two** three\n',
          selection: TextSelection.collapsed(offset: 5),
        ),
      );
      await t.pump();
      expect(c.text, 'one日本 **two** three\n');

      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.sendKeyDownEvent(LogicalKeyboardKey.shift);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shift);
      await t.pump();
      obs('lme: selection after Right, Shift+Right x2: ${c.selection}');
      await chord(t, LogicalKeyboardKey.control, LogicalKeyboardKey.keyA);
      obs('lme: selection after Ctrl+A: ${c.selection} of ${c.text.length}');
      await t.sendKeyEvent(LogicalKeyboardKey.end);
      await t.sendKeyEvent(LogicalKeyboardKey.backspace);
      await t.pump();
      obs('lme: after End, Backspace: ${c.text.replaceAll('\n', r'\n')}');

      final String beforeUndo = c.text;
      await chord(t, LogicalKeyboardKey.control, LogicalKeyboardKey.keyZ);
      obs(
        'lme: Ctrl+Z changed text: ${c.text != beforeUndo}; canRedo ${c.canRedo}',
      );
      while (c.canUndo) {
        c.undo();
      }
      await t.pump();
      obs('lme: after undoing everything: ${c.text.replaceAll('\n', r'\n')}');
      expect(c.text, 'one **two** three\n');
      while (c.canRedo) {
        c.redo();
      }
      expect(c.text, beforeUndo);
      await keyboardProbe(t, 'lme', c);
    });

    testWidgets('its parse tree has source ranges', (WidgetTester t) async {
      final MarkdownEditorController c = MarkdownEditorController(
        text: fixture,
      );
      final MarkdownBlockNode first = c.document.blocks.first;
      obs(
        'lme: first block ${first.type} range ${first.range.start}-'
        '${first.range.end}; blocks ${c.document.blocks.length}',
      );
      c.dispose();
    });
  });

  group('Lone carriage return (a file with mixed line endings)', () {
    const String mixed = '# Title\r\n\nSome **bold** text\rlast';
    testWidgets('standard text field', (WidgetTester t) async {
      final StyledMarkdownController c = StyledMarkdownController(text: mixed);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TextField(controller: c, maxLines: null, expands: true),
          ),
        ),
      );
      await t.tapAt(t.getCenter(find.byType(TextField)));
      await t.pumpAndSettle();
      await ime(t, c, 'x');
      obs(
        'lone CR: TextField survived; CR kept: ${c.text.contains('\rlast') || c.text.contains('\r')}',
      );
    });
    for (final MarkdownEditorMode m in MarkdownEditorMode.values) {
      testWidgets('live_markdown_editor ${m.name}', (WidgetTester t) async {
        final MarkdownEditorController c = MarkdownEditorController(
          text: mixed,
          mode: m,
        );
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(body: LiveMarkdownEditor(controller: c)),
          ),
        );
        await t.pumpAndSettle();
        obs('lone CR: lme ${m.name} laid out');
        await t.tapAt(t.getCenter(find.byType(LiveMarkdownEditor)));
        await t.pumpAndSettle();
        obs(
          'lone CR: lme ${m.name} survived a tap; text intact ${c.text == mixed}',
        );
      });
    }
  });

  largeNoteChecks();
}

void largeNoteChecks() {
  group('Large note', () {
    for (final int lines in <int>[2000, 10000]) {
      testWidgets('$lines lines', (WidgetTester t) async {
        final String source = largeNote(lines);
        final Stopwatch sw = Stopwatch();

        sw.start();
        final MdDocument doc = parseMarkdown(source);
        final int parse = sw.elapsedMilliseconds;
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(body: ReadingView(document: doc)),
          ),
        );
        obs(
          'large $lines: own parse ${parse}ms + first frame '
          '${sw.elapsedMilliseconds - parse}ms; text widgets built '
          '${t.widgetList(find.byType(RichText)).length}',
        );

        sw
          ..reset()
          ..start();
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(body: fmp.Markdown(data: source)),
          ),
        );
        obs(
          'large $lines: fmp first frame ${sw.elapsedMilliseconds}ms; text '
          'widgets built ${t.widgetList(find.byType(RichText)).length}',
        );

        final TextEditingController plain = TextEditingController(text: source);
        sw
          ..reset()
          ..start();
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: TextField(controller: plain, maxLines: null, expands: true),
            ),
          ),
        );
        final int plainFirst = sw.elapsedMilliseconds;
        await t.tap(find.byType(TextField));
        await t.pump();
        plain.selection = const TextSelection.collapsed(offset: 10);
        sw
          ..reset()
          ..start();
        await ime(t, plain, 'x');
        obs(
          'large $lines: plain TextField (M2 editor) first frame '
          '${plainFirst}ms, one keystroke ${sw.elapsedMilliseconds}ms',
        );
        await t.pumpWidget(const SizedBox());

        sw
          ..reset()
          ..start();
        final StyledMarkdownController styled = StyledMarkdownController(
          text: source,
        );
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: TextField(
                controller: styled,
                maxLines: null,
                expands: true,
              ),
            ),
          ),
        );
        final int styledFirst = sw.elapsedMilliseconds;
        await t.tap(find.byType(TextField));
        await t.pump();
        styled.selection = const TextSelection.collapsed(offset: 10);
        sw
          ..reset()
          ..start();
        await ime(t, styled, 'x');
        obs(
          'large $lines: styled TextField first frame ${styledFirst}ms, one '
          'keystroke ${sw.elapsedMilliseconds}ms',
        );

        final StyledMarkdownController windowed = StyledMarkdownController(
          text: source,
          styleWindow: 200,
        );
        await t.pumpWidget(const SizedBox());
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: TextField(
                controller: windowed,
                maxLines: null,
                expands: true,
              ),
            ),
          ),
        );
        await t.tap(find.byType(TextField));
        await t.pump();
        windowed.selection = TextSelection.collapsed(
          offset: source.length ~/ 2,
        );
        await t.pump();
        sw
          ..reset()
          ..start();
        await ime(t, windowed, 'x');
        final BuildContext wc = t.element(find.byType(TextField));
        obs(
          'large $lines: styled TextField, 200-line window: one keystroke '
          '${sw.elapsedMilliseconds}ms; spans equal text '
          '${windowed.buildTextSpan(context: wc, withComposing: false).toPlainText() == windowed.text}',
        );
        await t.pumpWidget(const SizedBox());

        sw
          ..reset()
          ..start();
        final MarkdownEditorController live = MarkdownEditorController(
          text: source,
        );
        final int liveParse = sw.elapsedMilliseconds;
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(body: LiveMarkdownEditor(controller: live)),
          ),
        );
        final int liveFirst = sw.elapsedMilliseconds - liveParse;
        await t.tapAt(t.getCenter(find.byType(LiveMarkdownEditor)));
        await t.pump();
        live.selection = const TextSelection.collapsed(offset: 10);
        await t.pump();
        sw
          ..reset()
          ..start();
        await ime(t, live, 'x');
        obs(
          'large $lines: lme parse ${liveParse}ms, first frame ${liveFirst}ms, '
          'one keystroke ${sw.elapsedMilliseconds}ms; '
          'length change ${live.text.length - source.length}, unchanged ${live.text == source}, expected ${live.text == source.replaceRange(10, 10, 'x')}',
        );
        await t.pumpWidget(const SizedBox());
      });
    }
  });
}
