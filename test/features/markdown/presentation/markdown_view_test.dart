import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/design/design.dart';
import 'package:plumo/features/markdown/data/markdown_package_parser.dart';
import 'package:plumo/features/markdown/presentation/markdown_view.dart';

import '../../../support/markdown_outline.dart';
import '../../../support/plumo_test_theme.dart';

void main() {
  late List<String> followed;

  Future<void> show(
    WidgetTester tester,
    String source, {
    ThemeData? theme,
    Size size = const Size(900, 3000),
  }) async {
    followed = <String>[];
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme ?? plumoTestTheme,
        home: Scaffold(
          body: MarkdownView(
            document: parseMarkdown(source),
            onOpenLink: followed.add,
          ),
        ),
      ),
    );
  }

  /// The text of every rendered paragraph, in order.
  List<String> shownText(WidgetTester tester) => tester
      .widgetList<RichText>(find.byType(RichText))
      .map((RichText r) => r.text.toPlainText())
      .toList();

  /// The effective style of the span whose own text is [text].
  TextStyle styleOf(WidgetTester tester, String text) {
    TextStyle? search(InlineSpan span, TextStyle inherited) {
      if (span is! TextSpan) {
        return null;
      }
      final TextStyle style = inherited.merge(span.style);
      if (span.text == text) {
        return style;
      }
      for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
        final TextStyle? found = search(child, style);
        if (found != null) {
          return found;
        }
      }
      return null;
    }

    for (final RichText r in tester.widgetList<RichText>(
      find.byType(RichText),
    )) {
      final TextStyle? found = search(r.text, const TextStyle());
      if (found != null) {
        return found;
      }
    }
    fail('no span with text "$text"');
  }

  testWidgets('text fixture: headings, inline styles and line breaks', (
    tester,
  ) async {
    await show(tester, markdownFixture('text.md'));

    expect(
      shownText(tester),
      containsAll(<String>[
        'Heading one',
        'Heading two with code',
        'Six',
        'Setext heading',
        'Nested strong with emphasis inside and a literal *star*.',
        'Unicode: Заметка 日本語 ✓ 👍🏽',
      ]),
    );
    expect(find.textContaining('two spaces\nbreaks here'), findsOne);
    expect(styleOf(tester, 'strong').fontWeight, FontWeight.w700);
    expect(styleOf(tester, 'also emphasis').fontStyle, FontStyle.italic);
    expect(styleOf(tester, 'struck').decoration, TextDecoration.lineThrough);
    expect(find.textContaining('**'), findsNothing);
    expect(find.textContaining('#'), findsNothing);
  });

  testWidgets('lists fixture: bullets, numbers, nesting and task state', (
    tester,
  ) async {
    await show(tester, markdownFixture('lists.md'));

    expect(find.text('•'), findsNWidgets(6));
    for (final String number in <String>['1.', '2.', '5.', '6.']) {
      expect(find.text(number), findsAtLeast(1), reason: number);
    }
    final List<String?> tasks = tester
        .widgetList<Icon>(find.byType(Icon))
        .map((Icon icon) => icon.semanticLabel)
        .toList();
    expect(tasks, <String>['Done', 'Not done', 'Not done']);
    expect(find.text('nested bold'), findsOne);
    expect(find.text('with a second paragraph'), findsOne);
    expect(find.textContaining('[x]'), findsNothing);
    expect(find.byType(Checkbox), findsNothing, reason: 'read-only');
  });

  testWidgets('a soft line break reads as a space, a hard one breaks', (
    tester,
  ) async {
    await show(tester, 'one\ntwo  \nthree\\\nfour');

    expect(shownText(tester), <String>['one two\nthree\nfour']);
  });

  testWidgets('blocks fixture: quote, code, table and rule', (tester) async {
    await show(tester, markdownFixture('blocks.md'));

    expect(find.text('A quote on two lines.'), findsOne);
    expect(find.text("final x = '**not bold**';\n\nprint(x);"), findsOne);
    expect(find.text('indented code'), findsOne);
    expect(find.text('tilde fence'), findsOne);
    expect(find.byType(Table), findsOne);
    for (final String cell in <String>[
      'Mode',
      'Editable',
      'Notes',
      'Source',
      'raw',
      'rendered',
    ]) {
      expect(find.text(cell), findsOne, reason: cell);
    }
    expect(find.byType(Divider), findsOne);
    expect(find.text('After the rule.'), findsOne);
    expect(find.textContaining('```'), findsNothing);
    expect(find.textContaining('|'), findsNothing);
  });

  testWidgets('unsupported syntax is shown as the text that was written', (
    tester,
  ) async {
    await show(tester, markdownFixture('edge_cases.md'));

    expect(tester.takeException(), isNull);
    expect(
      shownText(tester),
      containsAll(<String>[
        '<div class="box">raw <b>html</b></div>',
        'Inline <span>html</span> stays literal.',
        '**unclosed strong and `unclosed code',
        '[broken link](',
        '| not | a table',
        'unclosed fence',
      ]),
    );
  });

  testWidgets('a tapped link is reported with its destination as written', (
    tester,
  ) async {
    await show(tester, markdownFixture('links.md'));

    await tester.tapOnText(find.textRange.ofSubstring('inline link'));
    await tester.tapOnText(find.textRange.ofSubstring('relative link'));
    await tester.tapOnText(find.textRange.ofSubstring('script'));
    await tester.tapOnText(find.textRange.ofSubstring('strong link'));

    expect(followed, <String>[
      'https://example.com/a?b=c',
      'Other%20note.md#part',
      'javascript:alert(1)',
      'http://example.com',
    ]);
    expect(find.textContaining('[image: a diagram]'), findsOne);
    expect(find.byType(Image), findsNothing, reason: 'images are not loaded');
  });

  testWidgets('an empty note says so', (tester) async {
    await show(tester, '\n\n');

    expect(find.text('This note is empty.'), findsOne);
  });

  testWidgets('colors come from the design tokens', (tester) async {
    final ThemeData dark = buildPlumoTheme(
      PlumoColors.dark,
      density: PlumoDensity.compact,
    );
    await show(tester, 'Plain and [a link](https://example.com).', theme: dark);

    final RichText paragraph = tester
        .widgetList<RichText>(find.byType(RichText))
        .firstWhere((RichText r) => r.text.toPlainText().startsWith('Plain'));
    expect(paragraph.text.style!.color, PlumoColors.dark.text);
    expect(styleOf(tester, 'a link').color, PlumoColors.dark.accent);
  });

  testWidgets('a large note builds only the blocks near the viewport', (
    tester,
  ) async {
    final String source = <String>[
      for (int i = 0; i < 3000; i++) 'Paragraph number $i.',
    ].join('\n\n');

    await show(tester, source, size: const Size(800, 600));

    expect(find.text('Paragraph number 0.'), findsOne);
    expect(find.text('Paragraph number 2999.'), findsNothing);
    expect(
      tester.widgetList(find.byType(RichText)).length,
      lessThan(100),
      reason: 'blocks are built lazily',
    );
  });

  testWidgets('text can be selected', (tester) async {
    await show(tester, 'Selectable text.');

    expect(find.byType(SelectionArea), findsOne);
  });

  group('document layout', () {
    Rect rectOf(WidgetTester tester, String text) => tester.getRect(
      find.byWidgetPredicate(
        (Widget w) => w is RichText && w.text.toPlainText() == text,
      ),
    );

    testWidgets('short blocks start at the left of a centered column', (
      tester,
    ) async {
      await show(
        tester,
        '# Title\n\nShort.\n\n- item\n\n> quote',
        size: const Size(1600, 1200),
      );
      final MarkdownStyle style = MarkdownStyle.fromTheme(plumoTestTheme);
      final double column = (1600 - style.maxWidth) / 2;

      expect(rectOf(tester, 'Title').left, column);
      expect(rectOf(tester, 'Short.').left, column);
      expect(rectOf(tester, 'item').left, column + style.listIndent);
      expect(rectOf(tester, 'quote').left, greaterThan(column));
    });

    testWidgets('lines keep to the measure, with a margin when narrow', (
      tester,
    ) async {
      final String long = List<String>.filled(80, 'word').join(' ');
      await show(tester, long, size: const Size(1600, 1200));
      final MarkdownStyle style = MarkdownStyle.fromTheme(plumoTestTheme);
      expect(rectOf(tester, long).width, lessThanOrEqualTo(style.maxWidth));

      await show(tester, long, size: const Size(400, 1200));
      expect(rectOf(tester, long).left, style.pagePadding);
      expect(rectOf(tester, long).right, 400 - style.pagePadding);
    });

    testWidgets('headings have more space above than below', (tester) async {
      await show(tester, 'Before.\n\n## Heading\n\nAfter.\n\nLast.');
      final MarkdownStyle style = MarkdownStyle.fromTheme(plumoTestTheme);
      final Rect before = rectOf(tester, 'Before.');
      final Rect heading = rectOf(tester, 'Heading');
      final Rect after = rectOf(tester, 'After.');
      final Rect last = rectOf(tester, 'Last.');

      expect(
        heading.top - before.bottom,
        style.paragraphSpacing + style.headingSpaceAbove,
      );
      expect(after.top - heading.bottom, style.headingSpaceBelow);
      expect(last.top - after.bottom, style.paragraphSpacing);
    });

    testWidgets('list items sit closer together than paragraphs', (
      tester,
    ) async {
      await show(tester, '- one\n- two\n\nAfter.');
      final MarkdownStyle style = MarkdownStyle.fromTheme(plumoTestTheme);

      expect(
        rectOf(tester, 'two').top - rectOf(tester, 'one').bottom,
        style.listItemSpacing,
      );
      expect(
        rectOf(tester, 'After.').top - rectOf(tester, 'two').bottom,
        style.paragraphSpacing,
      );
    });
  });
}
