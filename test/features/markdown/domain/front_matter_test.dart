import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/markdown/domain/front_matter.dart';
import 'package:plumo/features/notes/domain/note_text_format.dart';

/// The block's text, content, and body of [text], with the invariant that
/// they are slices of [text] that rebuild it exactly.
({String block, String content, String body}) _parts(String text) {
  final FrontMatterSplit split = splitFrontMatter(text);
  final FrontMatterBlock block = split.block!;
  final String blockText = text.substring(0, block.end);
  final String body = text.substring(split.bodyStart);
  expect(blockText + body, text);
  return (block: blockText, content: block.contentOf(text), body: body);
}

/// Every code unit offset of [block] lies on a code point boundary.
void _expectNoSplitSurrogates(String text, FrontMatterBlock block) {
  for (final int offset in <int>[
    block.contentStart,
    block.contentEnd,
    block.end,
  ]) {
    if (offset > 0 && offset < text.length) {
      final int before = text.codeUnitAt(offset - 1);
      expect(
        before >= 0xD800 && before <= 0xDBFF,
        isFalse,
        reason: 'offset $offset splits a surrogate pair',
      );
    }
  }
}

void main() {
  group('splitFrontMatter recognizes', () {
    test('a block closed by ---', () {
      const String text = '---\ntags: [a]\n---\n# Title\n';
      final ({String block, String content, String body}) parts = _parts(text);
      expect(parts.block, '---\ntags: [a]\n---\n');
      expect(parts.content, 'tags: [a]\n');
      expect(parts.body, '# Title\n');
    });

    test('a block closed by ...', () {
      expect(_parts('---\na: 1\n...\nBody').content, 'a: 1\n');
    });

    test('delimiters followed by spaces or tabs', () {
      final ({String block, String content, String body}) parts = _parts(
        '--- \t\na: 1\n---  \nBody',
      );
      expect(parts.content, 'a: 1\n');
      expect(parts.body, 'Body');
    });

    test('an empty block', () {
      const String text = '---\n---\nBody\n';
      final FrontMatterBlock block = splitFrontMatter(text).block!;
      expect(block.contentStart, 4);
      expect(block.contentEnd, 4);
      expect(block.contentOf(text), '');
      expect(_parts(text).body, 'Body\n');
    });

    test('a block of blank lines or comments only', () {
      expect(_parts('---\n\n\n---\n').content, '\n\n');
      expect(_parts('---\n# a comment\n---\n').content, '# a comment\n');
    });

    test('a note that is only the block, with or without a final newline', () {
      final ({String block, String content, String body}) withNewline = _parts(
        '---\na: 1\n---\n',
      );
      expect(withNewline.body, '');
      final ({String block, String content, String body}) without = _parts(
        '---\na: 1\n---',
      );
      expect(without.block, '---\na: 1\n---');
      expect(without.body, '');
    });

    test('CRLF line ends, which a file with mixed endings keeps', () {
      const String text = '---\r\na: 1\r\n---\r\nBody\n';
      final ({String block, String content, String body}) parts = _parts(text);
      expect(parts.block, '---\r\na: 1\r\n---\r\n');
      expect(parts.content, 'a: 1\r\n');
      expect(parts.body, 'Body\n');
    });

    test('mixed line ends inside one block', () {
      expect(_parts('---\r\na: 1\n---\r\nBody').body, 'Body');
      expect(_parts('---\na: 1\r\n---\nBody').body, 'Body');
    });

    test('the first closing line, not a later one', () {
      final ({String block, String content, String body}) parts = _parts(
        '---\na: 1\n---\nText\n\n---\n\nMore',
      );
      expect(parts.content, 'a: 1\n');
      expect(parts.body, 'Text\n\n---\n\nMore');
    });

    test('a file with a byte-order mark and CRLF, as decodeNote reads it', () {
      final List<int> bytes = <int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('---\r\ntags: [a]\r\n---\r\nBody\r\n'),
      ];
      final String text = decodeNote(bytes).text;
      final ({String block, String content, String body}) parts = _parts(text);
      expect(parts.block, '---\ntags: [a]\n---\n');
      expect(parts.body, 'Body\n');
    });
  });

  group('splitFrontMatter finds no block when', () {
    for (final (String name, String text) in <(String, String)>[
      ('the note is empty', ''),
      ('the note has no front matter', '# Title\n\nText\n'),
      ('a blank line comes first', '\n---\na: 1\n---\n'),
      ('a space comes first', ' ---\na: 1\n---\n'),
      ('a byte-order mark is left in the text', '\uFEFF---\na: 1\n---\n'),
      ('the opening has four dashes', '----\na: 1\n---\n'),
      ('the opening has other text', '--- x\na: 1\n---\n'),
      ('the opening is dots', '...\na: 1\n...\n'),
      ('the only --- is a later thematic break', 'Text\n\n---\n\nMore\n'),
    ]) {
      test(name, () {
        final FrontMatterSplit split = splitFrontMatter(text);
        expect(split.block, isNull);
        expect(split.unclosed, isFalse);
        expect(split.bodyStart, 0);
      });
    }
  });

  group('splitFrontMatter reports an unclosed block when', () {
    for (final (String name, String text) in <(String, String)>[
      ('the note is only ---', '---'),
      ('the note is only --- and a newline', '---\n'),
      ('no line closes it', '---\na: 1\nb: 2\n'),
      ('the closing line has four dashes', '---\na: 1\n----\nBody'),
      ('the closing line has other text', '---\na: 1\n--- x\nBody'),
      ('the closing line is indented', '---\na: 1\n ---\nBody'),
      ('the closing dots are four', '---\na: 1\n....\nBody'),
    ]) {
      test(name, () {
        final FrontMatterSplit split = splitFrontMatter(text);
        expect(split.block, isNull);
        expect(split.unclosed, isTrue);
        // An unclosed block is ordinary Markdown: the whole text is body.
        expect(split.bodyStart, 0);
      });
    }
  });

  group('offsets are UTF-16 code units of the text', () {
    test('with Cyrillic and composed and decomposed accents', () {
      // 'e' + U+0301 is a decomposed e-acute: two code units, kept as
      // written; U+00E9 is the composed one.
      const String content =
          'заг: Привет\n'
          'name: Cafe\u0301 Caf\u00e9\n';
      const String body = 'Текст e\u0301\n';
      const String text = '---\n$content---\n$body';
      final ({String block, String content, String body}) parts = _parts(text);
      expect(parts.content, content);
      expect(parts.body, body);
      final FrontMatterBlock block = splitFrontMatter(text).block!;
      expect(block.contentEnd, 4 + content.length);
      expect(block.end, 4 + content.length + 4);
    });

    test('with supplementary characters before and after each delimiter', () {
      // U+1D49C and U+1F600 are each two UTF-16 code units.
      const String content =
          '\u{1D49C}: \u{1F600}\ntags: [\u{1D49C}b]\n\u{1F600}\n';
      const String body = '\u{1F600} body \u{1D49C}\n';
      const String text = '---\n$content---\n$body';
      final FrontMatterBlock block = splitFrontMatter(text).block!;
      expect(content.length, greaterThan(content.runes.length));
      expect(block.contentStart, 4);
      expect(block.contentEnd, 4 + content.length);
      expect(block.contentOf(text), content);
      expect(_parts(text).body, body);
      _expectNoSplitSurrogates(text, block);
    });

    test('with a supplementary character as the last body character', () {
      const String text = '---\na: 1\n---\n\u{1D49C}';
      final FrontMatterSplit split = splitFrontMatter(text);
      expect(text.substring(split.bodyStart), '\u{1D49C}');
      _expectNoSplitSurrogates(text, split.block!);
    });
  });

  test('never changes the text it reads', () {
    for (final String text in <String>[
      '---\ntags: [a]\n---\nBody\n',
      '---\r\nkey:   "spaced"   # comment\r\n...\r\n',
      '---\n\t\n---',
      '---\na: 1\n',
    ]) {
      final String copy = String.fromCharCodes(text.codeUnits);
      splitFrontMatter(text);
      expect(text, copy);
    }
  });
}
