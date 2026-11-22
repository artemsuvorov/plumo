import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/markdown/application/markdown_parser.dart';
import 'package:plumo/features/markdown/domain/markdown_document.dart';
import 'package:plumo/features/markdown/presentation/external_links.dart';
import 'package:plumo/features/markdown/presentation/markdown_editing_controller.dart';
import 'package:plumo/features/markdown/presentation/markdown_view.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/notes/presentation/note_editor_page.dart';
import 'package:plumo/features/search/presentation/search_page.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

import '../../../support/vault_fakes.dart';
import '../../../support/plumo_test_theme.dart';

/// Longer than the autosave delay, so a scheduled save has run.
const Duration _afterAutosave = Duration(seconds: 1);

const List<int> _bom = <int>[0xEF, 0xBB, 0xBF];

Uint8List _bytes(String text, {bool bom = false}) =>
    Uint8List.fromList(<int>[if (bom) ..._bom, ...utf8.encode(text)]);

/// Note files as they can exist on disk, by what makes each one special.
final Map<String, Uint8List> _files = <String, Uint8List>{
  'LF': _bytes('# Title\n\nSome **bold** text\n- item\n'),
  'no trailing newline': _bytes('# Title\n\nSome **bold** text'),
  'CRLF': _bytes('# Title\r\n\r\nSome **bold** text\r\n- item\r\n'),
  'CRLF without a final line ending': _bytes('# Title\r\n\r\ntext'),
  'mixed line endings': _bytes('# Title\r\n\nSome **bold** text\rlast'),
  'lone carriage returns': _bytes('# Title\rone\rtwo\r'),
  'byte-order mark': _bytes('# Title\n\ntext\n', bom: true),
  'byte-order mark and CRLF': _bytes('# Title\r\n\r\ntext\r\n', bom: true),
  'only a byte-order mark': _bytes('', bom: true),
  'trailing whitespace and blank lines': _bytes('# T  \n\n\n\ntext   \n\t\n\n'),
  'tabs': _bytes('-\titem\n\t- nested\n'),
  'Cyrillic, CJK, emoji, combining marks': _bytes(
    '# Заметка\n\n日本語 ✓ 👍🏽 é ‍ zero-width\n',
  ),
  'a stray mark inside the text': _bytes('one﻿two\n'),
  'empty': _bytes(''),
  'front matter': _bytes('---\ntags: [a, 1]\nk:  "v"  # c\n---\n# T #x\n'),
  'front matter, byte-order mark and CRLF': _bytes(
    '---\r\ntags: [a]\r\n...\r\nBody #y\r\n',
    bom: true,
  ),
  'malformed front matter': _bytes('---\ntags: [a\n---\nBody\n'),
  'only front matter': _bytes('---\nk: v\n---'),
};

MarkdownDocument _throwingParse(String source) =>
    throw StateError('parser bug');

void main() {
  late FakeVaultStorage disk;
  late List<Uri> opened;
  final VaultPath path = VaultPath.parse('Idea.md');

  /// Shows a start page and opens `Idea.md` from it, so the editor can be
  /// left with Back.
  Future<void> openEditor(
    WidgetTester tester,
    Uint8List file, {
    MarkdownParser parser = const MarkdownParser(),
    EditorMode initialMode = EditorMode.livePreview,
  }) async {
    disk = FakeVaultStorage();
    disk.files[path] = file;
    opened = <Uri>[];
    final NoteService notes = NoteService(SerializedVaultStorage(disk));
    await tester.pumpWidget(
      ExternalLinks(
        open: (Uri uri) async {
          opened.add(uri);
          return true;
        },
        child: MaterialApp(
          theme: plumoTestTheme,
          home: Builder(
            builder: (BuildContext context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (BuildContext context) => NoteEditorPage(
                      notes: notes,
                      path: path,
                      parser: parser,
                      initialMode: initialMode,
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  MarkdownEditingController controller(WidgetTester tester) =>
      tester
              .widget<TextField>(find.byType(TextField, skipOffstage: false))
              .controller!
          as MarkdownEditingController;

  Future<void> choose(WidgetTester tester, EditorMode mode) async {
    await tester.tap(find.byTooltip('View mode'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(mode.label).last);
    await tester.pumpAndSettle();
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(NoteEditorPage), findsNothing);
  }

  group('modes', () {
    testWidgets('a note opens in Live Preview and can be read and edited', (
      tester,
    ) async {
      await openEditor(tester, _bytes('# Heading\n\nSome **bold** text\n'));

      expect(controller(tester).styling, MarkdownStyling.livePreview);
      expect(find.byType(MarkdownView), findsNothing);

      await tester.tap(find.byTooltip('Read'));
      await tester.pumpAndSettle();

      expect(find.byType(MarkdownView), findsOne);
      expect(find.text('Heading'), findsOne);
      expect(find.text('Some bold text'), findsOne);
      expect(find.byType(TextField), findsNothing, reason: 'not editable');

      await tester.tap(find.byTooltip('Edit'));
      await tester.pumpAndSettle();

      expect(find.byType(MarkdownView), findsNothing);
      expect(find.byType(TextField), findsOne);
      expect(controller(tester).text, '# Heading\n\nSome **bold** text\n');
    });

    testWidgets('the view menu selects each mode and shows the current one', (
      tester,
    ) async {
      await openEditor(tester, _bytes('# Heading\n'));

      await choose(tester, EditorMode.source);
      expect(controller(tester).styling, MarkdownStyling.source);
      expect(find.byType(TextField), findsOne);

      await choose(tester, EditorMode.reading);
      expect(find.byType(MarkdownView), findsOne);

      // Edit returns to the editing mode used last.
      await tester.tap(find.byTooltip('Edit'));
      await tester.pumpAndSettle();
      expect(controller(tester).styling, MarkdownStyling.source);

      await tester.tap(find.byTooltip('View mode'));
      await tester.pumpAndSettle();
      final List<bool> checked = tester
          .widgetList<CheckedPopupMenuItem<VoidCallback>>(
            find.byType(CheckedPopupMenuItem<VoidCallback>),
          )
          .map((CheckedPopupMenuItem<VoidCallback> item) => item.checked)
          .toList();
      expect(checked, <bool>[true, false, false]);
    });

    testWidgets('Ctrl+E switches between editing and reading', (tester) async {
      await openEditor(tester, _bytes('text\n'));
      await tester.tap(find.byType(TextField));
      await tester.pump();

      Future<void> ctrlE() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
        await tester.pumpAndSettle();
      }

      await ctrlE();
      expect(find.byType(MarkdownView), findsOne);
      await ctrlE();
      expect(find.byType(MarkdownView), findsNothing);
      expect(controller(tester).text, 'text\n');
    });

    testWidgets('a note can open in Reading', (tester) async {
      await openEditor(
        tester,
        _bytes('# Heading\n'),
        initialMode: EditorMode.reading,
      );

      expect(find.byType(MarkdownView), findsOne);
      await tester.tap(find.byTooltip('Edit'));
      await tester.pumpAndSettle();
      expect(controller(tester).styling, MarkdownStyling.livePreview);
    });

    testWidgets('a tag tapped in Reading opens search for it', (tester) async {
      await openEditor(
        tester,
        _bytes('---\ntags: [Work]\n---\nBody\n'),
        initialMode: EditorMode.reading,
      );

      await tester.tap(find.text('#Work'));
      await tester.pumpAndSettle();
      expect(find.byType(SearchPage), findsOne);
      expect(find.widgetWithText(TextField, '#Work'), findsOne);
    });

    testWidgets('an inline tag tapped in Reading opens search for it', (
      tester,
    ) async {
      await openEditor(
        tester,
        _bytes('Plan #todo\n'),
        initialMode: EditorMode.reading,
      );
      TextSpan? tag;
      for (final RichText text in tester.widgetList<RichText>(
        find.byType(RichText),
      )) {
        text.text.visitChildren((InlineSpan span) {
          if (span is TextSpan && span.text == '#todo') {
            tag = span;
          }
          return true;
        });
      }
      (tag!.recognizer! as TapGestureRecognizer).onTap!();
      await tester.pumpAndSettle();
      expect(find.byType(SearchPage), findsOne);
      expect(find.widgetWithText(TextField, '#todo'), findsOne);
    });

    testWidgets('selection survives a visit to Reading', (tester) async {
      await openEditor(tester, _bytes('one two three\n'));
      const TextSelection selection = TextSelection(
        baseOffset: 4,
        extentOffset: 7,
      );
      controller(tester).selection = selection;

      await tester.tap(find.byTooltip('Read'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Edit'));
      await tester.pumpAndSettle();

      expect(controller(tester).selection, selection);
    });
  });

  group('the file is never changed by showing it', () {
    _files.forEach((String name, Uint8List file) {
      testWidgets(name, (tester) async {
        await openEditor(tester, file);

        for (final EditorMode mode in <EditorMode>[
          EditorMode.source,
          EditorMode.reading,
          EditorMode.livePreview,
          EditorMode.reading,
          EditorMode.source,
        ]) {
          await choose(tester, mode);
          await tester.pump(_afterAutosave);
          expect(disk.files[path], file, reason: mode.label);
          expect(find.text('Saved'), findsNothing, reason: mode.label);
        }
        expect(tester.takeException(), isNull);

        await leave(tester);
        expect(disk.files[path], file);
        expect(disk.writeCount, 0);
      });
    });
  });

  group('editing gives the same file in Source and Live Preview', () {
    /// Appends [added] at the end of the note in [mode] and returns the file.
    Future<Uint8List> edit(
      WidgetTester tester,
      Uint8List file,
      EditorMode mode,
      String added,
    ) async {
      await openEditor(tester, file);
      await choose(tester, mode);
      final String before = controller(tester).text;
      await tester.enterText(find.byType(TextField), before + added);
      // Look at it in the other modes before it is saved.
      await choose(tester, EditorMode.reading);
      await choose(tester, mode);
      await tester.pump(_afterAutosave);
      await leave(tester);
      return disk.files[path]!;
    }

    const String added = 'Новая **строка** 👍🏽\nand one more\n';
    final Map<String, (Uint8List, Uint8List)> cases =
        <String, (Uint8List, Uint8List)>{
          'LF': (_bytes('# T\n'), _bytes('# T\n$added')),
          'CRLF stays CRLF': (
            _bytes('# T\r\n'),
            _bytes('# T\r\n${added.replaceAll('\n', '\r\n')}'),
          ),
          'byte-order mark is kept': (
            _bytes('# T\n', bom: true),
            _bytes('# T\n$added', bom: true),
          ),
          'byte-order mark and CRLF': (
            _bytes('# T\r\n', bom: true),
            _bytes('# T\r\n${added.replaceAll('\n', '\r\n')}', bom: true),
          ),
          'mixed endings are left as they are': (
            _bytes('# T\r\n\nx\r'),
            _bytes('# T\r\n\nx\r$added'),
          ),
          // ADR-019: the block round-trips byte for byte.
          'front matter is kept as written': (
            _bytes('---\ntags: [a]\nk:   "v"  # c\n---\n# T\n'),
            _bytes('---\ntags: [a]\nk:   "v"  # c\n---\n# T\n$added'),
          ),
          'front matter with a byte-order mark and CRLF': (
            _bytes('---\r\ntags: [a]\r\n...\r\n# T\r\n', bom: true),
            _bytes(
              '---\r\ntags: [a]\r\n...\r\n# T\r\n'
              '${added.replaceAll('\n', '\r\n')}',
              bom: true,
            ),
          ),
        };

    cases.forEach((String name, (Uint8List, Uint8List) files) {
      testWidgets(name, (tester) async {
        final Uint8List live = await edit(
          tester,
          files.$1,
          EditorMode.livePreview,
          added,
        );
        final Uint8List source = await edit(
          tester,
          files.$1,
          EditorMode.source,
          added,
        );

        expect(live, files.$2);
        expect(source, files.$2);
      });
    });
  });

  group('one document in every mode', () {
    testWidgets('unsaved text is read, autosaved, and kept when switching', (
      tester,
    ) async {
      await openEditor(tester, _bytes('old\n'));
      await tester.enterText(find.byType(TextField), '# New text\n');
      await tester.pump();

      await tester.tap(find.byTooltip('Read'));
      await tester.pump();
      await tester.pump();

      expect(find.text('New text'), findsOne);
      expect(disk.textOf('Idea.md'), 'old\n', reason: 'autosave not due yet');
      expect(find.text('Saving…'), findsOne);

      await tester.pump(_afterAutosave);

      expect(disk.textOf('Idea.md'), '# New text\n');
      expect(find.text('Saved'), findsOne);
      expect(disk.writeCount, 1);

      await tester.tap(find.byTooltip('Edit'));
      await tester.pumpAndSettle();
      expect(controller(tester).text, '# New text\n');
    });

    testWidgets('a failed save is shown while reading and can be retried', (
      tester,
    ) async {
      await openEditor(tester, _bytes('old\n'));
      disk.failMutations = const StorageIoFailure(null, 'disk full');
      await tester.enterText(find.byType(TextField), 'new\n');
      await tester.tap(find.byTooltip('Read'));
      await tester.pump(_afterAutosave);
      await tester.pump();

      expect(find.text('Save failed'), findsOne);
      expect(find.byType(MarkdownView), findsOne);

      disk.failMutations = null;
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();

      expect(disk.textOf('Idea.md'), 'new\n');
    });

    testWidgets('a note changed outside the app can be loaded while reading', (
      tester,
    ) async {
      await openEditor(tester, _bytes('mine\n'));
      await tester.enterText(find.byType(TextField), 'my edit\n');
      await tester.tap(find.byTooltip('Read'));
      await tester.pump();
      disk.addFile('Idea.md', '# From elsewhere\n');
      await tester.pump(_afterAutosave);
      await tester.pump();

      expect(find.textContaining('changed outside Plumo'), findsOne);
      expect(find.text('my edit'), findsOne);

      await tester.tap(find.text('Load from disk'));
      await tester.pumpAndSettle();

      expect(find.text('From elsewhere'), findsOne);
      expect(find.text('my edit'), findsNothing);
      expect(disk.textOf('Idea.md'), '# From elsewhere\n');
    });
  });

  group('links in Reading', () {
    testWidgets('a web link is opened outside the app', (tester) async {
      await openEditor(
        tester,
        _bytes('See [the site](https://example.com/a).\n'),
        initialMode: EditorMode.reading,
      );

      await tester.tapOnText(find.textRange.ofSubstring('the site'));
      await tester.pump();

      expect(opened, <Uri>[Uri.parse('https://example.com/a')]);
    });

    testWidgets('a script link is explained and not opened', (tester) async {
      await openEditor(
        tester,
        _bytes('[click](javascript:alert(1)) and [file](file:///etc/passwd)\n'),
        initialMode: EditorMode.reading,
      );

      await tester.tapOnText(find.textRange.ofSubstring('click'));
      await tester.pump();
      expect(
        find.textContaining('"javascript:" links are not opened'),
        findsOne,
      );

      await tester.tapOnText(find.textRange.ofSubstring('file'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('"file:" links are not opened'), findsOne);
      expect(opened, isEmpty);
    });

    testWidgets('links are not followed while editing', (tester) async {
      await openEditor(tester, _bytes('[the site](https://example.com)\n'));

      await tester.tap(find.byType(TextField));
      await tester.pump();

      expect(opened, isEmpty);
    });
  });

  group('parsing', () {
    testWidgets('a large note is parsed in the background', (tester) async {
      int background = 0;
      final String large = <String>[
        for (int i = 0; i < 400; i++) 'Paragraph $i with **bold** text.',
      ].join('\n\n');
      await openEditor(
        tester,
        _bytes(large),
        parser: MarkdownParser(
          backgroundThreshold: 1000,
          runInBackground: (parse, String source) async {
            background++;
            return parse(source);
          },
        ),
      );
      expect(background, 0, reason: 'nothing is parsed while editing');

      await tester.tap(find.byTooltip('Read'));
      await tester.pumpAndSettle();

      expect(background, 1);
      expect(find.text('Paragraph 0 with bold text.'), findsOne);
    });

    testWidgets('a parser failure is reported and the note stays editable', (
      tester,
    ) async {
      final Uint8List file = _bytes('# Fine\n');
      await openEditor(
        tester,
        file,
        parser: const MarkdownParser(parse: _throwingParse),
      );

      await tester.tap(find.byTooltip('Read'));
      await tester.pumpAndSettle();

      expect(find.textContaining('could not be shown as formatted'), findsOne);

      await choose(tester, EditorMode.source);
      expect(controller(tester).text, '# Fine\n');
      await leave(tester);
      expect(disk.files[path], file);
      expect(disk.writeCount, 0);
    });
  });

  testWidgets('editing and reading share one centered column', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await openEditor(tester, _bytes('Hello\n'));
    final double column =
        (1400 - MarkdownStyle.fromTheme(plumoTestTheme).maxWidth) / 2;

    expect(tester.getTopLeft(find.byType(EditableText)).dx, column);

    await choose(tester, EditorMode.reading);
    final Finder paragraph = find.byWidgetPredicate(
      (Widget w) => w is RichText && w.text.toPlainText() == 'Hello',
    );
    expect(tester.getTopLeft(paragraph).dx, column);
  });
}
