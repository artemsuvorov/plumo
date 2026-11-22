import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/markdown/data/yaml_front_matter_reader.dart';
import 'package:plumo/features/markdown/domain/front_matter.dart';
import 'package:plumo/features/markdown/domain/tag_name.dart';

FrontMatter _read(String content) {
  final String text = '---\n$content---\nBody\n';
  final FrontMatter result = readFrontMatter(
    text,
    splitFrontMatter(text).block!,
  );
  return result;
}

List<String> _tags(FrontMatter fm) => <String>[
  for (final Tag tag in fm.tags) tag.name,
];

List<String> _unsupported(FrontMatter fm) => <String>[
  for (final FrontMatterProblem problem in fm.problems)
    if (problem is UnsupportedTagValue) problem.source,
];

void _expectValid(FrontMatter fm) {
  expect(fm.malformed, isFalse);
}

void _expectMalformed(FrontMatter fm) {
  expect(fm.malformed, isTrue);
  expect(fm.tags, isEmpty);
  expect(fm.problems.single, isA<MalformedFrontMatter>());
}

void main() {
  group('a valid block', () {
    test('may be empty', () {
      final FrontMatter fm = _read('');
      _expectValid(fm);
      expect(fm.tags, isEmpty);
      expect(fm.problems, isEmpty);
    });

    test('may hold only blank lines or comments', () {
      for (final String content in <String>['\n\n', '# note\n', '  \n# a\n']) {
        final FrontMatter fm = _read(content);
        _expectValid(fm);
        expect(fm.problems, isEmpty, reason: content);
      }
    });

    test('ignores every key but tags', () {
      final FrontMatter fm = _read(
        'title: Other\ndate: 2024-01-01\nTags: [x]\naliases: [y]\n',
      );
      _expectValid(fm);
      expect(fm.tags, isEmpty);
      expect(fm.problems, isEmpty);
    });

    test('reads CRLF content', () {
      const String text = '---\r\ntags: [a, b]\r\n---\r\n';
      final FrontMatter fm = readFrontMatter(
        text,
        splitFrontMatter(text).block!,
      );
      expect(_tags(fm), <String>['a', 'b']);
    });
  });

  group('tags', () {
    test('absent, null, or empty gives no tags and no problem', () {
      for (final String content in <String>[
        'a: 1\n',
        'tags:\n',
        'tags: ~\n',
        'tags: []\n',
      ]) {
        final FrontMatter fm = _read(content);
        expect(fm.tags, isEmpty, reason: content);
        expect(fm.problems, isEmpty, reason: content);
      }
    });

    test('a string is one tag', () {
      expect(_tags(_read('tags: work\n')), <String>['work']);
      expect(_tags(_read('tags: "project/plumo"\n')), <String>[
        'project/plumo',
      ]);
    });

    test('a flow or block list of strings', () {
      expect(_tags(_read('tags: [a, B]\n')), <String>['a', 'B']);
      expect(_tags(_read('tags:\n  - a\n  - "b/c"\n')), <String>['a', 'b/c']);
    });

    test('keeps the spelling as written and counts a key once', () {
      final FrontMatter fm = _read('tags: [Work, work, WORK, Caf\u{E9}]\n');
      expect(_tags(fm), <String>['Work', 'Caf\u{E9}']);
      expect(fm.problems, isEmpty);
    });

    test('counts composed and decomposed spellings once', () {
      expect(_tags(_read('tags: [caf\u{E9}, cafe\u{301}]\n')), <String>[
        'caf\u{E9}',
      ]);
    });

    test('accepts supplementary letters', () {
      expect(_tags(_read('tags: [\u{1D49C}x]\n')), <String>['\u{1D49C}x']);
    });

    test('reports values that are not strings, never coercing them', () {
      final FrontMatter fm = _read(
        'tags: [a, 1, true, [x], {k: v}, 2024-01-01, b]\n',
      );
      _expectValid(fm);
      expect(_tags(fm), <String>['a', 'b']);
      expect(_unsupported(fm), <String>[
        '1',
        'true',
        '[x]',
        '{k: v}',
        '2024-01-01',
      ]);
    });

    test('reports an empty list item', () {
      final FrontMatter fm = _read('tags:\n  - a\n  -\n');
      expect(_tags(fm), <String>['a']);
      expect(fm.problems, hasLength(1));
    });

    test('reports strings that are not tag names, as written', () {
      for (final (String content, String source) in <(String, String)>[
        ('tags: work, home\n', 'work, home'),
        ('tags: "#work"\n', '"#work"'),
        ('tags: 2024\n', '2024'),
        ('tags: "2024"\n', '"2024"'),
        ("tags: ' work'\n", "' work'"),
        ('tags: a b\n', 'a b'),
      ]) {
        final FrontMatter fm = _read(content);
        _expectValid(fm);
        expect(fm.tags, isEmpty, reason: content);
        expect(_unsupported(fm), <String>[source], reason: content);
      }
    });

    test('reports a mapping as one unsupported value', () {
      final FrontMatter fm = _read('tags:\n  a: b\n');
      expect(fm.tags, isEmpty);
      expect(_unsupported(fm), <String>['a: b']);
    });
  });

  group('a malformed block', () {
    test('does not parse', () {
      _expectMalformed(_read('tags: [a, b\n'));
      _expectMalformed(_read('a: "unterminated\n'));
    });

    test('has a duplicate key', () {
      _expectMalformed(_read('status: a\nstatus: b\n'));
      _expectMalformed(_read('tags: [a]\ntags: [b]\n'));
    });

    test('is not a mapping', () {
      _expectMalformed(_read('just text\n'));
      _expectMalformed(_read('- a\n- b\n'));
    });

    test('holds a second YAML document', () {
      _expectMalformed(_read('a: 1\n--- x\nb: 2\n'));
    });
  });

  test('reading never changes the text', () {
    const String text = '---\ntags: [B, a]   # kept\nz: 1\n---\nBody\n';
    final String copy = String.fromCharCodes(text.codeUnits);
    readFrontMatter(text, splitFrontMatter(text).block!);
    expect(text, copy);
  });
}
