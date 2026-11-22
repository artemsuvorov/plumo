import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/markdown/data/markdown_package_parser.dart';
import 'package:plumo/features/markdown/domain/markdown_document.dart';
import 'package:plumo/features/markdown/domain/source_scanner.dart';

import '../../../support/markdown_outline.dart';

/// Each span as `kind:"text"`, with `@N` for a heading level.
List<String> describe(String text, {int start = 0, int? end}) => <String>[
  for (final SourceSpan s in scanSource(text, start: start, end: end))
    '${s.kind.name}${s.headingLevel > 0 ? '@${s.headingLevel}' : ''}:'
        '"${text.substring(s.start, s.end)}"',
];

void main() {
  group('scanSource', () {
    test('plain text has no spans', () {
      expect(scanSource(''), isEmpty);
      expect(scanSource('Just words.\n\nMore words.'), isEmpty);
    });

    test('marks inline syntax and what it styles', () {
      expect(describe('a **b** *c* _d_ ~~e~~ `f` g'), <String>[
        'marker:"**"', 'strong:"b"', 'marker:"**"', //
        'marker:"*"', 'emphasis:"c"', 'marker:"*"',
        'marker:"_"', 'emphasis:"d"', 'marker:"_"',
        'marker:"~~"', 'strikethrough:"e"', 'marker:"~~"',
        'marker:"`"', 'code:"f"', 'marker:"`"',
      ]);
    });

    test('marks links and images', () {
      expect(describe('[text](http://x.y) ![alt](a.png)'), <String>[
        'marker:"["', 'link:"text"', 'marker:"](http://x.y)"', //
        'marker:"!["', 'link:"alt"', 'marker:"](a.png)"',
      ]);
    });

    test('marks headings and carries the level through the line', () {
      expect(describe('## Two **b** end'), <String>[
        'marker:"## "', 'text@2:"Two "', 'marker@2:"**"', //
        'strong@2:"b"', 'marker@2:"**"', 'text@2:" end"',
      ]);
      // Not a heading; since ADR-019 a tag.
      expect(describe('#hashtag, not a heading'), <String>['tag:"#hashtag"']);
      expect(describe('####### seven is not a heading'), isEmpty);
    });

    test('marks list, task, quote and rule prefixes', () {
      expect(describe('- item'), <String>['marker:"- "']);
      expect(describe('  12. item'), <String>['marker:"  12. "']);
      expect(describe('- [x] done'), <String>['marker:"- [x] "']);
      expect(describe('> quoted *text*'), <String>[
        'marker:"> "', 'marker:"*"', 'emphasis:"text"', 'marker:"*"', //
      ]);
      expect(describe('> # Quoted heading'), <String>[
        'marker:"> "', 'marker:"# "', 'text@1:"Quoted heading"', //
      ]);
      expect(describe('---'), <String>['marker:"---"']);
      expect(describe('* * *'), <String>['marker:"* * *"']);
    });

    test('fenced code is code, and its fences are markers', () {
      expect(describe('```dart\n# not **bold**\n```\nafter *x*'), <String>[
        'marker:"```dart"', 'code:"# not **bold**"', 'marker:"```"', //
        'marker:"*"', 'emphasis:"x"', 'marker:"*"',
      ]);
      expect(describe('~~~\n```\n~~~'), <String>[
        'marker:"~~~"', 'code:"```"', 'marker:"~~~"', //
      ]);
      expect(describe('```\nunclosed'), <String>[
        'marker:"```"', 'code:"unclosed"', //
      ]);
    });

    test('escapes and identifiers are not syntax', () {
      expect(describe(r'a \*not emphasis\* b'), isEmpty);
      expect(describe('snake_case_name and 2*3*4'), isEmpty);
      expect(describe('** not strong **'), isEmpty);
    });

    test('a window reports only its own lines but knows about fences', () {
      const String text = '```\ncode *a*\nmore\n```\n*b*\n*c*';
      final int more = text.indexOf('more');
      final int b = text.indexOf('*b*');
      expect(describe(text, start: more, end: b + 1), <String>[
        'code:"more"', 'marker:"```"', //
        'marker:"*"', 'emphasis:"b"', 'marker:"*"',
      ]);
    });

    test('offsets are right with CRLF, lone CR, and non-BMP characters', () {
      for (final String text in <String>[
        '# T\r\n\r\n**b**\r\n',
        '# T\r**b** after a lone CR\n*c*',
        '👍🏽 **b** 日本語 *c* é',
        '﻿# heading after a stray mark\n*c*',
      ]) {
        final List<SourceSpan> spans = scanSource(text);
        expect(spans, isNotEmpty, reason: text);
        for (final SourceSpan s in spans) {
          expect(text.substring(s.start, s.end), isNot(contains('\n')));
          expect(text.substring(s.start, s.end), isNot(contains('\r')));
        }
      }
      expect(describe('# T\r\n**b**\r\n'), <String>[
        'marker:"# "', 'text@1:"T"', //
        'marker:"**"', 'strong:"b"', 'marker:"**"',
      ]);
      expect(describe('👍🏽 **b**'), <String>[
        'marker:"**"', 'strong:"b"', 'marker:"**"', //
      ]);
    });

    test('spans are ordered, in range, and never overlap', () {
      for (final String name in <String>[
        'text.md',
        'links.md',
        'lists.md',
        'blocks.md',
        'edge_cases.md',
      ]) {
        final String text = markdownFixture(name);
        int previousEnd = 0;
        for (final SourceSpan s in scanSource(text)) {
          expect(s.start, greaterThanOrEqualTo(previousEnd), reason: name);
          expect(s.end, greaterThan(s.start), reason: name);
          expect(s.end, lessThanOrEqualTo(text.length), reason: name);
          previousEnd = s.end;
        }
      }
    });

    test('never throws on unusual input', () {
      for (final String text in <String>[
        '*' * 3000,
        '[' * 500,
        '`' * 999,
        '#' * 5000,
        '> ' * 400,
        '\n' * 1000,
        '\u0000�',
      ]) {
        expect(() => scanSource(text), returnsNormally);
      }
    });
  });

  // The adapter decides structure. These hold the scanner to the same
  // answers where it claims to know something.
  group('agreement with the Markdown adapter', () {
    const String source = '''
# One

Text with a [first link](a.md) and **strong**.

```
# not a heading
[not a link](x)
```

## Two with `code`

> ### Three in a quote

- item with a [second link](https://example.com)

###### Six
''';

    test('ATX heading levels', () {
      final List<int> fromAdapter = <int>[];
      void collect(List<MarkdownBlock> blocks) {
        for (final MarkdownBlock block in blocks) {
          switch (block) {
            case HeadingBlock():
              fromAdapter.add(block.level);
            case QuoteBlock():
              collect(block.children);
            default:
              break;
          }
        }
      }

      collect(parseMarkdown(source).blocks);

      final List<int> fromScanner = <int>[];
      int lastLine = -1;
      for (final SourceSpan s in scanSource(source)) {
        final int line = '\n'.allMatches(source.substring(0, s.start)).length;
        if (s.headingLevel > 0 && line != lastLine) {
          fromScanner.add(s.headingLevel);
          lastLine = line;
        }
      }
      expect(fromScanner, fromAdapter);
      expect(fromAdapter, <int>[1, 2, 3, 6]);
    });

    test('inline link texts', () {
      final List<String> fromAdapter = <String>[];
      void inlines(List<MarkdownInline> nodes) {
        for (final MarkdownInline node in nodes) {
          if (node is LinkInline) {
            fromAdapter.add(plainTextOf(node.children));
          }
        }
      }

      void collect(List<MarkdownBlock> blocks) {
        for (final MarkdownBlock block in blocks) {
          switch (block) {
            case ParagraphBlock():
              inlines(block.inlines);
            case ListBlock():
              for (final ListItem item in block.items) {
                collect(item.children);
              }
            default:
              break;
          }
        }
      }

      collect(parseMarkdown(source).blocks);
      final List<String> fromScanner = <String>[
        for (final SourceSpan s in scanSource(source))
          if (s.kind == SourceSpanKind.link) source.substring(s.start, s.end),
      ];
      expect(fromScanner, fromAdapter);
      expect(fromAdapter, <String>['first link', 'second link']);
    });
  });

  group('scanSource and ADR-019', () {
    test('a front-matter block is one span with nothing inside it', () {
      // Before ADR-019: a rule marker, then a setext heading's text.
      expect(describe('---\ntitle: **x**\n---\n# H\n'), <String>[
        'frontMatter:"---\ntitle: **x**\n---\n"',
        'marker:"# "',
        'text@1:"H"',
      ]);
    });

    test('an unclosed block is ordinary Markdown', () {
      expect(describe('---\ntitle: **x**\n'), <String>[
        'marker:"---"',
        'marker:"**"',
        'strong:"x"',
        'marker:"**"',
      ]);
    });

    test('a window clips the block span to its own lines', () {
      const String text = '---\na: 1\nb: 2\n---\nBody #t\n';
      final int second = text.indexOf('b:');
      expect(describe(text, start: second, end: text.indexOf('Body')), <String>[
        'frontMatter:"b: 2\n---\n"',
      ]);
      expect(describe(text, start: text.indexOf('Body')), <String>['tag:"#t"']);
      expect(describe(text, end: second), <String>[
        'frontMatter:"---\na: 1\n"',
      ]);
    });

    test('tags are styled where they are tags, also in headings', () {
      expect(describe('a #x, #y/z/ and #2024'), <String>[
        'tag:"#x"',
        'tag:"#y/z"',
      ]);
      expect(describe('## Plan #todo'), <String>[
        'marker:"## "',
        'text@2:"Plan "',
        'tag@2:"#todo"',
      ]);
    });

    test('tags are not styled in code, links, wiki links, or brackets', () {
      for (final String text in <String>[
        'a `#x` b',
        '[see #x](u)',
        '[[ #x ]]',
        '<https://a.b/ #x>',
        'foo#x',
        r'\#x',
      ]) {
        expect(
          describe(text).where((String s) => s.startsWith('tag')),
          isEmpty,
          reason: text,
        );
      }
    });

    test('tag spans are exact after supplementary characters', () {
      const String text = '\u{1F600} #\u{1D49C}b \u{41F} #cafe\u{301}';
      expect(describe(text), <String>[
        'tag:"#\u{1D49C}b"',
        'tag:"#cafe\u{301}"',
      ]);
    });
  });
}
