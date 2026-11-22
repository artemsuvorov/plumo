import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/design/design.dart';
import 'package:plumo/features/markdown/data/markdown_package_parser.dart';
import 'package:plumo/features/markdown/domain/markdown_document.dart';
import 'package:plumo/features/markdown/domain/wiki_link.dart';
import 'package:plumo/features/markdown/presentation/markdown_view.dart';
import 'package:plumo/features/notes/domain/text_find.dart';

import '../../../support/plumo_test_theme.dart';

/// Every kind of block and inline the renderer draws.
const String _everything = '''
# Heading with *emphasis*

A **bold**, ~~struck~~, `code`, [link](https://example.com) and
![alt text](a.png) and ![](b.png) and [[Note|alias]] and [[Other]].
Hard break here\\
next line.

> Quoted *text*
>
> - in a list

1. first
2. second
   - [ ] open task
   - [x] done task

| Name | Value |
| ---- | ----- |
| one  | **1** |
| two  | `2`   |

```dart
var code = 1;
```

---

<div>raw html</div>
''';

void main() {
  Future<void> show(
    WidgetTester tester,
    MarkdownDocument document, {
    FoundRanges? found,
    WikiLinkState Function(WikiLinkParts)? state,
  }) async {
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: Scaffold(
          body: MarkdownView(
            document: document,
            found: found,
            wikiLinkState: state,
            onOpenWikiLink: (WikiLinkParts link, Offset at) {},
            onOpenLink: (String link) {},
          ),
        ),
      ),
    );
  }

  List<String> shown(WidgetTester tester, {bool labels = false}) => tester
      .widgetList<RichText>(find.byType(RichText))
      .map((RichText r) => r.text.toPlainText(includeSemanticsLabels: labels))
      .toList();

  /// Every match of [query] in each run of [document], as Find shows them.
  FoundRanges findAll(MarkdownDocument document, String query) {
    final Map<Object, List<FoundRange>> ranges =
        Map<Object, List<FoundRange>>.identity();
    int index = 0;
    for (final ReadingText run in readingTexts(document)) {
      for (final TextMatch m in findInText(run.text, query)) {
        ranges.putIfAbsent(run.container, () => <FoundRange>[]).add((
          start: m.start,
          end: m.end,
          current: index++ == 0,
        ));
      }
    }
    return (Object container) => ranges[container] ?? const <FoundRange>[];
  }

  testWidgets('the text Find searches is the text that is drawn', (
    tester,
  ) async {
    final MarkdownDocument document = parseMarkdown(_everything);
    await show(tester, document);

    final List<String> drawn = shown(tester);
    final List<String> runs = <String>[
      for (final ReadingText run in readingTexts(document)) run.text,
    ];
    expect(runs, isNotEmpty);
    // In drawing order; list markers are drawn too and are not searched.
    int at = 0;
    for (final String run in runs) {
      at = drawn.indexOf(run, at);
      expect(at, isNot(-1), reason: 'not drawn in order: "$run"');
      at++;
    }
    expect(runs.any((String r) => r.contains(' alias and Other.')), isTrue);
    expect(runs.any((String r) => r.contains('[image: alt text]')), isTrue);
    expect(runs.any((String r) => r.contains('here\nnext')), isTrue);
    expect(runs, contains('var code = 1;'));
    expect(runs, contains('1'));
  });

  testWidgets('highlighting keeps the text, the taps and the labels', (
    tester,
  ) async {
    final MarkdownDocument document = parseMarkdown(
      'An a [[Target|a link a]] and **bold a** a.\n\n```\na code a\n```\n',
    );
    WikiLinkState state(WikiLinkParts link) => WikiLinkState.unresolved;
    await show(tester, document, state: state);
    final List<String> plain = shown(tester);
    final List<String> labelled = shown(tester, labels: true);

    await show(tester, document, found: findAll(document, 'a'), state: state);

    expect(shown(tester), plain);
    expect(shown(tester, labels: true), labelled);

    final PlumoColors colors = PlumoColors.of(
      tester.element(find.byType(MarkdownView)),
    );
    final List<TextSpan> leaves = <TextSpan>[];
    for (final RichText r in tester.widgetList<RichText>(
      find.byType(RichText),
    )) {
      r.text.visitChildren((InlineSpan span) {
        if (span is TextSpan && (span.text?.isNotEmpty ?? false)) {
          leaves.add(span);
        }
        return true;
      });
    }
    final Iterable<TextSpan> current = leaves.where(
      (TextSpan s) => s.style?.backgroundColor == colors.findCurrent,
    );
    expect(current.map((TextSpan s) => s.text), <String>['A']);
    expect(current.single.style!.decoration, TextDecoration.underline);
    expect(
      leaves.where(
        (TextSpan s) => s.style?.backgroundColor == colors.findMatch,
      ),
      hasLength(8),
      reason: 'a, a link a, and, bold a, a., a code a',
    );
    final Iterable<TextSpan> link = leaves.where(
      (TextSpan s) => s.recognizer is TapGestureRecognizer,
    );
    expect(link.map((TextSpan s) => s.text).join(), 'a link a');
  });

  group('the properties block (ADR-019)', () {
    // Supplementary characters, a decomposed accent, and Cyrillic before
    // and inside the content, and mixed line endings kept as \r\n.
    const String source =
        '---\r\n\u{1D49C}: \u{1F600} draft\nname: cafe\u{301} draft\r\n'
        'tags: [draft]\n---\n\u{41F} draft\n';

    test('is searched first, and its matches map to the source', () {
      final MarkdownDocument document = parseMarkdown(source);
      final ReadingText run = readingTexts(document).first;
      expect(run.block, propertiesBlock);
      expect(identical(run.container, document.frontMatter), isTrue);
      final int at = run.sourceStart!;
      final List<TextMatch> found = findInText(run.text, 'draft');
      expect(found, hasLength(3));
      for (final TextMatch m in found) {
        expect(
          source.substring(at + m.start, at + m.end),
          run.text.substring(m.start, m.end),
        );
      }
      expect(at + found.first.start, source.indexOf('draft'));
      expect(at + found.last.start, source.indexOf('[draft]') + 1);
      // Body runs have no such mapping.
      expect(readingTexts(document).last.sourceStart, isNull);
    });

    test('an empty or absent block adds no run', () {
      for (final String text in <String>['---\n---\nBody', 'Body']) {
        expect(
          readingTexts(parseMarkdown(text)).map((ReadingText r) => r.block),
          <int>[0],
        );
      }
    });

    testWidgets('matches are drawn in the content as written', (tester) async {
      final MarkdownDocument document = parseMarkdown(source);
      await show(tester, document, found: findAll(document, 'draft'));
      final PlumoColors colors = PlumoColors.of(
        tester.element(find.byType(MarkdownView)),
      );
      final List<String> marked = <String>[];
      for (final RichText r in tester.widgetList<RichText>(
        find.byType(RichText),
      )) {
        r.text.visitChildren((InlineSpan span) {
          if (span is TextSpan && span.style?.backgroundColor != null) {
            marked.add(
              '${span.text}:${span.style!.backgroundColor == colors.findCurrent}',
            );
          }
          return true;
        });
      }
      expect(marked, <String>[
        'draft:true',
        'draft:false',
        'draft:false',
        'draft:false',
      ]);
    });
  });
}
