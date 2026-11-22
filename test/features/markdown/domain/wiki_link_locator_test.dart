import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/links/domain/heading_anchor.dart';
import 'package:plumo/features/markdown/data/markdown_package_parser.dart';
import 'package:plumo/features/markdown/domain/markdown_document.dart';
import 'package:plumo/features/markdown/domain/wiki_link.dart';
import 'package:plumo/features/markdown/domain/wiki_link_locator.dart';

import '../../../support/links_vault.dart';

/// The raw text of every link the locator finds in [text], after checking
/// that the parser agrees and that every range is exact.
List<String> located(String text) {
  final ({List<LocatedWikiLink> links, bool agrees}) result =
      locateWikiLinksChecked(text, parseMarkdown(text));
  expect(
    result.agrees,
    isTrue,
    reason:
        'locator ${result.links.map((l) => l.parts).toList()} vs parser '
        '${wikiLinksOf(parseMarkdown(text)).map((l) => l.parts).toList()}'
        ' in:\n$text',
  );
  for (final LocatedWikiLink link in result.links) {
    expectExactRanges(text, link);
  }
  return <String>[
    for (final LocatedWikiLink link in result.links)
      text.substring(link.start, link.end),
  ];
}

/// Every range of [link] covers exactly the text it names.
void expectExactRanges(String text, LocatedWikiLink link) {
  final String raw = text.substring(link.start, link.end);
  expect(raw, startsWith('[['));
  expect(raw, endsWith(']]'));
  final WikiLinkParts p = link.parts;
  String unescaped(int start, int end) =>
      text.substring(start, end).replaceAll(r'\|', '|');
  expect(unescaped(p.targetStart, p.targetEnd), p.target);
  if (p.heading != null) {
    expect(unescaped(p.headingStart, p.headingEnd), p.heading);
  }
  if (p.label != null) {
    expect(unescaped(p.labelStart, p.labelEnd), p.label);
  }
  expect(p.targetStart, greaterThanOrEqualTo(link.start + 2));
  expect(p.targetEnd, lessThanOrEqualTo(link.end - 2));
}

/// Checks that the locator finds every heading the parser finds, each
/// starting where its text does. Returns how many there were.
int expectHeadingStarts(String text) {
  final List<NoteHeading> headings = headingsOf(parseMarkdown(text));
  final List<int>? starts = locateHeadingStarts(text, headings.length);
  expect(starts, isNotNull, reason: 'heading count differs in:\n$text');
  for (int i = 0; i < headings.length; i++) {
    expect(
      headingKey(text.substring(starts![i])),
      startsWith(headingKey(headings[i].text)),
      reason: 'heading $i in:\n$text',
    );
  }
  return headings.length;
}

void main() {
  group('the parts of a link', () {
    test('target, heading path, and label are trimmed', () {
      final WikiLinkParts p = parseWikiLinkInner(' Note # A#B | the label ')!;
      expect(p.target, 'Note');
      expect(p.heading, 'A#B');
      expect(p.label, 'the label');
      expect(p.text, 'the label');
    });

    test('without a label the link shows what is written inside it', () {
      expect(parseWikiLinkInner('Ideas#Setup')!.text, 'Ideas#Setup');
      expect(parseWikiLinkInner('#Links')!.target, '');
    });

    test('a link needs a target or a heading', () {
      for (final String inner in <String>['', ' ', '|label', '#', ' # |x']) {
        expect(parseWikiLinkInner(inner), isNull, reason: '"$inner"');
      }
    });

    test(r'only a table reads \| as the label separator', () {
      expect(parseWikiLinkInner(r'A\|B')!.target, r'A\');
      final WikiLinkParts t = parseWikiLinkInner(
        r'A\|B\|C',
        escapedPipes: true,
      )!;
      expect(t.target, 'A');
      expect(t.label, 'B|C');
    });
  });

  group('what is a link', () {
    test('links in paragraphs, headings, lists, quotes, and emphasis', () {
      expect(
        located(
          '# Title [[A]]\n\n'
          'Text [[B]] and *[[C|c]]*.\n\n'
          '- item [[D]]\n'
          '  - nested [[E#h]]\n\n'
          '> quote [[F]]\n'
          '> > deeper [[G]]\n',
        ),
        <String>[
          '[[A]]',
          '[[B]]',
          '[[C|c]]',
          '[[D]]',
          '[[E#h]]',
          '[[F]]',
          '[[G]]',
        ],
      );
    });

    test('never inside code, escapes, embeds, or Markdown links', () {
      expect(
        located(
          'Inline `[[a]]` and ``x `[[b]]` y``.\n\n'
          'A span `across\n[[c]] lines` ends.\n\n'
          '```\n[[d]]\n```\n\n'
          '~~~md\n[[e]]\n~~~\n\n'
          '    [[f]] indented code\n\n'
          r'Escaped \[[g]] and embed ![[h.png]].'
          '\n\n'
          '[text [[i]]](https://example.com) and ![alt [[j]]](x.png).\n\n'
          '<https://example.com/[[k]]> and <span title="[[l]]">x</span>\n\n'
          '<div>\n[[m]]\n</div>\n\n'
          'Real [[n]].\n',
        ),
        <String>['[[n]]'],
      );
    });

    test('an escaped bang does not make an embed', () {
      expect(located(r'\![[a]]'), <String>['[[a]]']);
    });

    test('a link never spans lines and the first ]] closes it', () {
      expect(located('[[a\nb]] and [[c]]]]'), <String>['[[c]]']);
    });

    test('table cells, with the escaped separator', () {
      expect(
        located(
          '| A | B |\n'
          '| --- | --- |\n'
          r'| [[x\|label]] | `[[y]]` |'
          '\n'
          '| [[z]] | plain |\n',
        ),
        <String>[r'[[x\|label]]', '[[z]]'],
      );
    });

    test('a fence inside a list item is code', () {
      expect(located('- item\n\n  ```\n  [[a]]\n  ```\n\n- [[b]]\n'), <String>[
        '[[b]]',
      ]);
    });

    test('front matter holds no links (ADR-019, section 6)', () {
      // Until ADR-019 this block was ordinary Markdown and [[a]] a link.
      expect(located('---\nrelated: "[[a]]"\n---\n\nBody [[b]]\n'), <String>[
        '[[b]]',
      ]);
      expect(located('---\r\nrelated: [[a]]\r\n...\r\n[[b]]\n'), <String>[
        '[[b]]',
      ]);
      expect(located('---\n[[a]]\n---'), isEmpty);
    });

    test('an unclosed block is ordinary Markdown', () {
      expect(located('---\nrelated: "[[a]]"\n\nBody [[b]]\n'), <String>[
        '[[a]]',
        '[[b]]',
      ]);
    });

    test('a --- block that is not on line 1 is ordinary Markdown', () {
      expect(located('\n---\nrelated: "[[a]]"\n---\n'), <String>['[[a]]']);
    });

    test('ranges are exact with CRLF, a BOM-free start, and non-ASCII', () {
      const String text =
          'Ёж\r\n\r\nСм. [[Список дел#Шаг 1|шаги]] 🙂 [[b]]\r\n';
      expect(located(text), <String>['[[Список дел#Шаг 1|шаги]]', '[[b]]']);
    });
  });

  test('the links_vault notes: every link as the manifest lists it', () {
    final Map<String, Object?> notes =
        linksVaultManifest()['notes']! as Map<String, Object?>;
    for (final MapEntry<String, Object?> note in notes.entries) {
      final String text = linksVaultNote(note.key);
      final List<Object?> expected =
          (note.value! as Map<String, Object?>)['links']! as List<Object?>;
      expect(located(text), <String>[
        for (final Object? link in expected)
          (link! as Map<String, Object?>)['raw']! as String,
      ], reason: note.key);
    }
  });

  test('generated documents: parser and locator always agree', () {
    // Pieces that combine into many block and inline structures. Every
    // generated document must read the same to both.
    const List<String> blocks = <String>[
      '# Heading [[h1]]',
      'Paragraph with [[p1]] and `code [[c1]]` text.',
      'Line one [[l1]]\nline two `span\nacross` [[l2]]',
      '- item [[i1]]\n- item two',
      '1. first [[o1]]\n2. second',
      '> quote [[q1]]\n> more',
      '```\n[[f1]]\n```',
      '    [[ind]] code',
      '| a | b |\n| - | - |\n| [[t1]] | x |',
      '<div>\n[[html]]\n</div>',
      '[md [[m1]]](https://x.y) after [[m2]]',
      r'esc \[[e1]] ![[em]] [[ok]]',
      '***',
      'Setext [[s1]]\n===',
      '- a\n\n  ```\n  [[lf]]\n  ```',
      '[[a|b]] [[#only]] [[x/y.md#z|w]]',
    ];
    int seed = 1;
    int next(int bound) {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed % bound;
    }

    int links = 0;
    int headings = 0;
    for (int doc = 0; doc < 400; doc++) {
      final int count = 1 + next(6);
      final String text = <String>[
        for (int i = 0; i < count; i++) blocks[next(blocks.length)],
      ].join(next(4) == 0 ? '\r\n\r\n' : '\n\n');
      links += located(text).length;
      headings += expectHeadingStarts(text);
    }
    expect(links, greaterThan(1000));
    expect(headings, greaterThan(100));
  });

  test('heading starts: ATX, setext, in quotes and lists, not in code', () {
    const String text =
        '# A\n\n```\n# not a heading\n```\n\n> ## B\n\n- ### C\n\n'
        'D line one\nline two\n---\n\n    # indented code\n';
    expect(expectHeadingStarts(text), 4);
    final List<int> starts = locateHeadingStarts(text, 4)!;
    expect(text.substring(starts[0], starts[0] + 3), '# A');
    expect(text.substring(starts[1], starts[1] + 4), '## B');
    expect(text.substring(starts[2], starts[2] + 5), '### C');
    expect(text.substring(starts[3], starts[3] + 10), 'D line one');
    expect(locateHeadingStarts(text, 5), isNull, reason: 'counts must agree');
  });

  test('a reading the locator does not model is caught as a disagreement', () {
    // A reference-style link: the parser makes [[a]] its text, while the
    // locator, which knows only inline links, calls it a link. Such a note
    // is never rewritten (ADR-011, section 3).
    const String text = '[see [[a]]][ref]\n\n[ref]: https://example.com\n';
    expect(locateWikiLinksChecked(text, parseMarkdown(text)).agrees, isFalse);
  });
}
