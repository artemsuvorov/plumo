import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_spike/fixtures.dart';
import 'package:markdown_spike/model.dart';

void main() {
  test('one parse yields the blocks the renderer needs', () {
    final MdDocument doc = parseMarkdown(fixture);
    final List<String> kinds = <String>[
      for (final MdBlock b in doc.blocks) b.runtimeType.toString(),
    ];
    // ignore: avoid_print
    print(kinds.join(' '));
    expect(
      kinds,
      containsAll(<String>[
        'MdHeading', 'MdParagraph', 'MdList', 'MdQuote', 'MdCodeBlock',
        'MdTable', 'MdRule', //
      ]),
    );

    final MdList tasks = doc.blocks.whereType<MdList>().first;
    expect(tasks.ordered, isFalse);
    expect(tasks.items[0].checked, isTrue);
    expect(tasks.items[1].checked, isFalse);
    expect(tasks.items[1].children.whereType<MdList>(), hasLength(1));

    final MdTable table = doc.blocks.whereType<MdTable>().single;
    expect(table.header.map(plainText), <String>['Mode', 'Editable']);
    expect(table.rows, hasLength(2));

    final MdCodeBlock code = doc.blocks.whereType<MdCodeBlock>().single;
    expect(code.language, 'dart');
    expect(code.text, contains("'[[not a link]]'"));
  });

  test('the same parse yields what M4 indexing needs', () {
    final MdIndexEntry index = parseMarkdown(fixture).index();
    // ignore: avoid_print
    print(
      'headings=${index.headings} links=${index.links} '
      'wiki=${index.wikiLinks} tags=${index.tags} images=${index.images}',
    );
    expect(index.headings.first, (1, 'Roadmap'));
    expect(index.headings.map(((int, String) h) => h.$1), <int>[1, 2]);
    expect(index.wikiLinks, <String>['Editor modes', 'Sync design']);
    expect(index.wikiLinks, isNot(contains('not a link')));
    expect(index.wikiLinks, isNot(contains('also not a link')));
    expect(
      index.links,
      containsAll(<String>['Sync%20design.md', 'https://example.com']),
    );
    expect(index.tags, <String>['planning']);
    expect(index.images, <String>['assets/diagram.png']);
  });

  test('odd input never throws', () {
    for (final String source in <String>[
      '',
      '\n\n\n',
      '[[',
      '[[]]',
      '[[a|]]',
      '**unclosed',
      '```\nunclosed fence',
      '| a |\n|--',
      '<script>alert(1)</script>',
      '- [x',
      '#' * 5000,
      ...formatVariants.values,
    ]) {
      expect(() => parseMarkdown(source).index(), returnsNormally);
    }
  });

  test('timing: parse and index a large note', () {
    for (final int lines in <int>[1000, 10000, 50000]) {
      final String source = largeNote(lines);
      final Stopwatch sw = Stopwatch()..start();
      final MdDocument doc = parseMarkdown(source);
      final int parseMs = sw.elapsedMilliseconds;
      sw.reset();
      final MdIndexEntry index = doc.index();
      // ignore: avoid_print
      print(
        '$lines lines, ${source.length} chars: parse ${parseMs}ms, '
        'index ${sw.elapsedMilliseconds}ms, blocks ${doc.blocks.length}, '
        'wiki ${index.wikiLinks.length}',
      );
    }
  });
}
