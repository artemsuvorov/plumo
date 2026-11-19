import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/markdown/data/markdown_package_parser.dart';
import 'package:plumo/features/markdown/domain/markdown_document.dart';

import '../../../support/markdown_outline.dart';

/// The structure the adapter reports for each fixture in
/// `test/fixtures/markdown/`. The outline format is in `markdown_outline.dart`.
const Map<String, String> _expected = <String, String>{
  'text.md': r'''
h1 Heading one
p A paragraph with <strong strong>, <emphasis emphasis>, <emphasis also emphasis>, <strikethrough struck> and `inline code`. A line that ends with two spaces<br>breaks here.
h2 Heading two with `code`
h3 Three
h4 Four
h5 Five
h6 Six
h2 Setext heading
p Nested <strong strong with <emphasis emphasis> inside> and a literal *star*.
p Unicode: Заметка 日本語 ✓ 👍🏽
''',
  'links.md': r'''
p An <link inline link -> https://example.com/a?b=c>, an autolink <link https://example.com -> https://example.com>, a bare <link https://example.org/path -> https://example.org/path>, mail <link mailto:someone@example.com -> mailto:someone@example.com>, a <link relative link -> Other%20note.md#part>, and a <link reference link -> https://example.com/ref>.
p A <strong <link strong link -> http://example.com>> and an image <image a diagram -> assets/d.png>.
p Risky: <link script -> javascript:alert(1)> and <link file -> file:///C:/Windows/win.ini>.
''',
  'lists.md': r'''
ul
  item
    p one
  item
    p two
    ul
      item
        p nested <strong bold>
      item
        p nested two
  item
    p three
ol(1)
  item
    p first
  item
    p second
p A paragraph between lists.
ol(5)
  item
    p starts at five
  item
    p six
p Tasks:
ul
  item[x]
    p done task
  item[ ]
    p open task
    ol(1)
      item
        p numbered inside a task
p Loose:
ul
  item[ ]
    p loose task
    p with a second paragraph
  item
    p another loose item
''',
  'blocks.md': r'''
quote
  p A quote on two lines.
  ul
    item
      p with a list
code(dart) final x = '**not bold**';\n\nprint(x);
code() indented code
code() tilde fence
table Mode | Editable | Notes
  row Source | yes | `raw`
  row Reading | no | <strong rendered>
rule
p After the rule.
''',
  'edge_cases.md': r'''
p <div class="box">raw <b>html</b></div>
p Inline <span>html</span> stays literal.
p **unclosed strong and `unclosed code
p [broken link](
p | not | a table
h1
ul
  item
    p [x
code() unclosed fence
''',
};

void main() {
  group('fixtures', () {
    _expected.forEach((String name, String outline) {
      test(name, () {
        expect('${outlineOf(parseMarkdown(markdownFixture(name)))}\n', outline);
      });
    });
  });

  test('an empty note has no blocks', () {
    expect(parseMarkdown('').blocks, isEmpty);
    expect(parseMarkdown('\n\n  \n').blocks, isEmpty);
  });

  test('code keeps its text exactly and drops only the fence', () {
    final CodeBlock code =
        parseMarkdown('```\n  indented\n\n<b>&amp;</b>\n```\n').blocks.single
            as CodeBlock;
    expect(code.text, '  indented\n\n<b>&amp;</b>');
    expect(code.language, isNull);
  });

  test('raw HTML is kept as the literal text written', () {
    expect(
      outlineOf(parseMarkdown('<script>alert(1)</script>\n\nA <i>x</i>')),
      'p <script>alert(1)</script>\np A <i>x</i>',
    );
  });

  test('syntax right after words in any script still parses', () {
    // Runs of words pass through as text in one step (for speed); what
    // follows them must still be seen: autolinks, emphasis, and links.
    final ParagraphBlock p =
        parseMarkdown(
              'Ёжик www.example.com и *важно*, **жирно** ~~нет~~ '
              'Смотри[[Note]]и https://example.com/a конец',
            ).blocks.single
            as ParagraphBlock;
    final List<MarkdownInline> inlines = p.inlines;
    expect(
      inlines.whereType<LinkInline>().map((LinkInline l) => l.destination),
      <String>['http://www.example.com', 'https://example.com/a'],
    );
    expect(
      inlines.whereType<StyledInline>().map(
        (StyledInline s) => '${s.style.name}:${plainTextOf(s.children)}',
      ),
      <String>['emphasis:важно', 'strong:жирно', 'strikethrough:нет'],
    );
    expect(inlines.whereType<WikiLinkInline>().single.parts.target, 'Note');
    expect(
      plainTextOf(inlines),
      'Ёжик www.example.com и важно, жирно нет СмотриNoteи '
      'https://example.com/a конец',
    );
  });

  test('link destinations are reported as written, not validated', () {
    final ParagraphBlock p =
        parseMarkdown('[x](javascript:alert(1))').blocks.single
            as ParagraphBlock;
    expect((p.inlines.single as LinkInline).destination, 'javascript:alert(1)');
  });

  test('plainTextOf drops formatting', () {
    final HeadingBlock h =
        parseMarkdown('# A **b** `c` [d](e) ![f](g)').blocks.single
            as HeadingBlock;
    expect(plainTextOf(h.inlines), 'A b c d f');
  });

  test('malformed and unusual input never throws', () {
    for (final String source in <String>[
      '**',
      '[[',
      '[a](',
      '```',
      '| a |\n|--',
      '- [x',
      '> > > deep',
      '#' * 5000,
      '\r\n# crlf\r\n\r\ntext\r\n',
      'lone\rcarriage\rreturns',
      '\u0000 nul and \uFFFD replacement',
      '👍🏽' * 200,
      '*' * 2000,
      '[' * 500,
    ]) {
      expect(() => parseMarkdown(source), returnsNormally, reason: source);
    }
  });

  test('CRLF text gives the same structure as LF text', () {
    final String lf = markdownFixture('blocks.md');
    expect(
      outlineOf(parseMarkdown(lf.replaceAll('\n', '\r\n'))),
      outlineOf(parseMarkdown(lf)),
    );
  });
}
