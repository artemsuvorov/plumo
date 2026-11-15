import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/markdown/application/markdown_parser.dart';
import 'package:plumo/features/markdown/data/markdown_package_parser.dart';
import 'package:plumo/features/markdown/domain/markdown_document.dart';

import '../../../support/markdown_outline.dart';

void main() {
  test('a short note is parsed directly', () async {
    int background = 0;
    final MarkdownParser parser = MarkdownParser(
      backgroundThreshold: 100,
      runInBackground: (parse, String source) async {
        background++;
        return parse(source);
      },
    );

    final MarkdownDocument document = await parser.parseNote('# Short\n');

    expect(outlineOf(document), 'h1 Short');
    expect(background, 0);
  });

  test('a note at the threshold is parsed in the background', () async {
    final List<int> lengths = <int>[];
    final MarkdownParser parser = MarkdownParser(
      backgroundThreshold: 10,
      runInBackground: (parse, String source) async {
        lengths.add(source.length);
        return parse(source);
      },
    );

    await parser.parseNote('123456789');
    await parser.parseNote('1234567890');
    await parser.parseNote('# A longer note\n');

    expect(lengths, <int>[10, 16]);
  });

  test('a large note parsed in a real isolate gives the same document', () async {
    final String source = <String>[
      for (int i = 0; i < 1500; i++)
        '## Section $i\n\nText with **bold** and [a link](n$i.md).\n\n- [ ] task\n',
    ].join('\n');
    const MarkdownParser parser = MarkdownParser();
    expect(source.length, greaterThan(parser.backgroundThreshold));

    final MarkdownDocument document = await parser.parseNote(source);

    expect(outlineOf(document), outlineOf(parseMarkdown(source)));
    expect(document.blocks.whereType<HeadingBlock>(), hasLength(1500));
  });

  test('the source passes through unchanged', () async {
    const String source = '# T\r\n\rmixed \u{1F44D} é  \n';
    late String seen;
    final MarkdownParser parser = MarkdownParser(
      backgroundThreshold: 1,
      runInBackground: (parse, String s) async {
        seen = s;
        return parse(s);
      },
    );
    await parser.parseNote(source);
    expect(seen, source);
  });
}
