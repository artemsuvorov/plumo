import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/markdown/presentation/markdown_editing_controller.dart';
import 'package:plumo/features/markdown/presentation/markdown_view.dart';

import '../../../support/markdown_outline.dart';
import '../../../support/plumo_test_theme.dart';

/// Text as the editor can hold it: the note codec gives LF for an all-CRLF
/// file and leaves mixed and lone-CR endings as they are.
const Map<String, String> _texts = <String, String>{
  'empty': '',
  'lf': '# Title\n\nSome **bold** and *italic* text\n- item\n',
  'no trailing newline': '# Title\n\nSome **bold** text',
  'crlf kept in a mixed file': '# Title\r\n\nSome **bold** text\rlast *x*',
  'lone carriage returns': '# One\r**b**\r- item',
  'trailing whitespace': '# Title  \n\n\n\ntext   \n\t\n',
  'unicode': 'Заметка **日本語** ✓ 👍🏽 é `код`\n',
  'only syntax': '**\n# \n```\n> \n- [ ] \n',
  'front matter': '---\ntags: [a]\n\u{1D49C}: **x**\n---\n# T #tag\n',
  'front matter, crlf kept': '---\r\na: 1\r\n...\r\nBody #x\n',
  'only front matter': '---\na: 1\n---',
  'unclosed front matter': '---\na: #x\n',
};

void main() {
  late BuildContext context;
  late MarkdownStyle look;

  Future<void> pumpContext(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: Builder(
          builder: (BuildContext c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    look = MarkdownStyle.fromTheme(Theme.of(context));
  }

  TextSpan build(MarkdownEditingController c, {bool withComposing = false}) =>
      c.buildTextSpan(context: context, withComposing: withComposing);

  /// The effective style of the first span whose text is [text].
  TextStyle styleOf(TextSpan root, String text) {
    for (final InlineSpan child in root.children!) {
      if (child is TextSpan && child.text == text) {
        return child.style ?? const TextStyle();
      }
    }
    fail('no span "$text" in ${root.children}');
  }

  group('never changes the text', () {
    for (final MarkdownStyling styling in MarkdownStyling.values) {
      testWidgets('spans add up to the text: ${styling.name}', (tester) async {
        await pumpContext(tester);
        for (final MapEntry<String, String> entry in <String, String>{
          ..._texts,
          for (final String name in <String>[
            'text.md',
            'links.md',
            'lists.md',
            'blocks.md',
            'edge_cases.md',
          ])
            name: markdownFixture(name),
        }.entries) {
          final MarkdownEditingController c = MarkdownEditingController(
            text: entry.value,
            styling: styling,
          );
          expect(build(c).toPlainText(), entry.value, reason: entry.key);
          for (final int caret in <int>[0, entry.value.length ~/ 2]) {
            c.selection = TextSelection.collapsed(offset: caret);
            expect(build(c).toPlainText(), entry.value, reason: entry.key);
          }
          expect(c.text, entry.value, reason: entry.key);
          c.dispose();
        }
      });
    }

    testWidgets('switching the styling leaves value and selection alone', (
      tester,
    ) async {
      await pumpContext(tester);
      const TextEditingValue value = TextEditingValue(
        text: '# T\r\n\r**b** 👍🏽',
        selection: TextSelection(baseOffset: 2, extentOffset: 9),
      );
      final MarkdownEditingController c = MarkdownEditingController()
        ..value = value;
      int notified = 0;
      c.addListener(() => notified++);

      c.styling = MarkdownStyling.source;
      c.styling = MarkdownStyling.livePreview;
      c.styling = MarkdownStyling.livePreview;

      expect(c.value, value);
      expect(notified, 2);
    });
  });

  group('styling', () {
    testWidgets('live preview sizes headings and renders inline styles', (
      tester,
    ) async {
      await pumpContext(tester);
      final MarkdownEditingController c = MarkdownEditingController(
        text: '# Big\n\n**b** *i* ~~s~~ `c` [l](u)\n',
      );
      final TextSpan span = build(c);

      expect(styleOf(span, 'Big').fontSize, look.headings[0].fontSize);
      expect(styleOf(span, 'b').fontWeight, FontWeight.w700);
      expect(styleOf(span, 'i').fontStyle, FontStyle.italic);
      expect(styleOf(span, 's').decoration, TextDecoration.lineThrough);
      expect(styleOf(span, 'c').fontFamily, look.code.fontFamily);
      expect(styleOf(span, 'l').color, look.linkColor);
      expect(styleOf(span, '](u)').color, look.fadedColor);
    });

    testWidgets('markers stay in place and are clearer on the caret line', (
      tester,
    ) async {
      await pumpContext(tester);
      final MarkdownEditingController c = MarkdownEditingController(
        text: '**one**\n__two__\n',
      );
      c.selection = const TextSelection.collapsed(offset: 3);
      final TextSpan span = build(c);

      expect(styleOf(span, '**').color, look.mutedColor);
      expect(styleOf(span, '__').color, look.fadedColor);
    });

    testWidgets('source styling keeps one text size', (tester) async {
      await pumpContext(tester);
      final MarkdownEditingController c = MarkdownEditingController(
        text: '# Big **b**\n',
        styling: MarkdownStyling.source,
      );
      final TextSpan span = build(c);

      expect(styleOf(span, 'Big ').fontSize, isNull);
      expect(styleOf(span, 'Big ').fontWeight, FontWeight.w700);
      expect(styleOf(span, '# ').color, look.mutedColor);
    });

    testWidgets('text being composed is underlined, as in a plain field', (
      tester,
    ) async {
      await pumpContext(tester);
      final MarkdownEditingController c = MarkdownEditingController()
        ..value = const TextEditingValue(
          text: 'ab **cd** ef',
          selection: TextSelection.collapsed(offset: 7),
          composing: TextRange(start: 1, end: 6),
        );

      final TextSpan span = build(c, withComposing: true);
      final List<String> underlined = <String>[
        for (final InlineSpan s in span.children!)
          if ((s as TextSpan).style?.decoration == TextDecoration.underline)
            s.text!,
      ];

      expect(underlined.join(), 'b **c');
      expect(span.toPlainText(), 'ab **cd** ef');
      expect(
        build(c).children!.any(
          (InlineSpan s) =>
              (s as TextSpan).style?.decoration == TextDecoration.underline,
        ),
        isFalse,
      );
    });
  });

  group('large notes', () {
    final String large = <String>[
      for (int i = 0; i < 3000; i++) 'Line $i has **bold$i** text',
    ].join('\n');

    bool styled(TextSpan span, int line) => span.children!.any(
      (InlineSpan s) =>
          (s as TextSpan).text == 'bold$line' &&
          s.style?.fontWeight == FontWeight.w700,
    );

    testWidgets('only lines near the caret and the viewport are styled', (
      tester,
    ) async {
      await pumpContext(tester);
      final MarkdownEditingController c = MarkdownEditingController(
        text: large,
      );
      c.selection = TextSelection.collapsed(
        offset: large.indexOf('Line 1500 '),
      );
      TextSpan span = build(c);

      expect(span.toPlainText(), large);
      expect(styled(span, 1500), isTrue, reason: 'caret line');
      expect(styled(span, 1350), isTrue, reason: 'inside the window');
      expect(styled(span, 0), isTrue, reason: 'top of the note is in view');
      expect(styled(span, 700), isFalse, reason: 'far from both');
      expect(styled(span, 2999), isFalse);
      expect(span.children!.length, lessThan(5000));

      c.scrolledTo(1);
      span = build(c);
      expect(span.toPlainText(), large);
      expect(styled(span, 2999), isTrue, reason: 'scrolled into view');
      expect(styled(span, 1500), isTrue, reason: 'caret line stays styled');
      expect(styled(span, 0), isFalse);
    });

    testWidgets('scrolling repaints only after moving a good distance', (
      tester,
    ) async {
      await pumpContext(tester);
      final MarkdownEditingController c = MarkdownEditingController(
        text: large,
      );
      int notified = 0;
      c.addListener(() => notified++);

      c.scrolledTo(0.001);
      c.scrolledTo(0.01);
      expect(notified, 0);
      c.scrolledTo(0.5);
      expect(notified, 1);
    });

    testWidgets('a note within the limit is styled completely', (tester) async {
      await pumpContext(tester);
      final String text = <String>[
        for (int i = 0; i < 400; i++) 'Line $i has **bold$i** text',
      ].join('\n');
      final MarkdownEditingController c = MarkdownEditingController(text: text);
      int notified = 0;
      c.addListener(() => notified++);
      c.scrolledTo(1);

      final TextSpan span = build(c);
      expect(styled(span, 0), isTrue);
      expect(styled(span, 399), isTrue);
      expect(notified, 0);
    });
  });

  group('front matter and tags (ADR-019)', () {
    const String text = '---\ntitle: **x**\n---\nSee #todo\n';

    testWidgets('Live Preview mutes the block and styles nothing in it', (
      tester,
    ) async {
      await pumpContext(tester);
      final TextSpan root = build(
        MarkdownEditingController(
          text: text,
          styling: MarkdownStyling.livePreview,
        ),
      );
      final TextStyle block = styleOf(root, '---\ntitle: **x**\n---\n');
      expect(block.color, look.mutedColor);
      expect(block.fontFamily, look.code.fontFamily);
      expect(styleOf(root, '#todo').color, look.linkColor);
    });

    testWidgets('Source leaves the block plain', (tester) async {
      await pumpContext(tester);
      final TextSpan root = build(
        MarkdownEditingController(text: text, styling: MarkdownStyling.source),
      );
      expect(styleOf(root, '---\ntitle: **x**\n---\n').color, isNull);
    });
  });
}
