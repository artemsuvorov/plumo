import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/markdown/domain/wiki_link_locator.dart';

/// The names of the inline tags of [text], checking that every range
/// covers exactly `#` and the name, and never splits a surrogate pair.
List<String> _tags(String text) {
  final List<LocatedTag> located = locateTags(text);
  for (final LocatedTag tag in located) {
    expect(text.substring(tag.start, tag.end), '#${tag.tag.name}');
    for (final int offset in <int>[tag.start, tag.end]) {
      if (offset > 0 && offset < text.length) {
        final int before = text.codeUnitAt(offset - 1);
        expect(before >= 0xD800 && before <= 0xDBFF, isFalse);
      }
    }
  }
  return <String>[for (final LocatedTag tag in located) tag.tag.name];
}

void main() {
  group('locateTags finds', () {
    for (final (String why, String text, List<String> names)
        in <(String, String, List<String>)>[
          ('a tag at the start of a line', '#work\n', <String>['work']),
          ('a tag after a space', 'a #work b', <String>['work']),
          ('a tag after a tab', 'a\t#work', <String>['work']),
          (
            'tags on several lines',
            '#a\ntext #b\n\n#c',
            <String>['a', 'b', 'c'],
          ),
          ('nested tags', '#project/plumo', <String>['project/plumo']),
          ('a tag in a heading', '## Plan #todo\n', <String>['todo']),
          ('a tag after a heading marker', '# #todo\n', <String>['todo']),
          ('a tag in a list item', '- item #x\n', <String>['x']),
          ('a tag in a block quote', '> quoted #x\n', <String>['x']),
          ('a tag in a table cell', '| a | #x |\n|---|---|\n', <String>['x']),
          ('a tag beside a Markdown link', '[a](b) #x', <String>['x']),
          ('the same tag twice', '#a #A #a', <String>['a', 'A', 'a']),
        ]) {
      test(why, () => expect(_tags(text), names));
    }
  });

  group('locateTags ends a name', () {
    for (final (String text, String name) in <(String, String)>[
      ('#todo.', 'todo'),
      ('#todo,', 'todo'),
      ('#todo!', 'todo'),
      ('#todo)', 'todo'),
      ('#a/b/', 'a/b'),
      ('#a//', 'a'),
      ('#a\u{1F600}', 'a'),
      ('#a-b_c d', 'a-b_c'),
    ]) {
      test(text, () => expect(_tags(text), <String>[name]));
    }
  });

  group('locateTags finds no tag', () {
    for (final (String why, String text) in <(String, String)>[
      ('in a heading marker', '# Heading\n'),
      ('after a letter', 'foo#bar'),
      ('right after a bracket', '[#x]'),
      ('in a URL fragment', 'https://example.org/#x'),
      ('after an escape', r'\#x'),
      ('of digits only', '#2024'),
      ('of a date', '#2024-01-01'),
      ('without a letter', '#-_'),
      ('with a leading slash', '#/a'),
      ('with an empty level', '#a//b'),
      ('that is only #', 'a # b'),
      ('in a code span', 'a `#x` b'),
      ('in a code span over two lines', 'a `x\n#y` b'),
      ('in a fenced code block', '```\n#x\n```\n'),
      ('in a tilde fence', '~~~\n#x\n~~~\n'),
      ('in an indented code block', '    #x\n'),
      ('in a wiki link', '[[Note#Heading]] [[ #x ]]'),
      ('in an embed', '![[#x]]'),
      ('in Markdown link text', '[see #x](https://a.b)'),
      ('in a Markdown link destination', '[a](#x)'),
      ('in an image', '![#x](a.png)'),
      ('in an autolink', '<https://a.b/#x>'),
      ('in inline HTML', '<span title="a #x">t</span>'),
      ('in an HTML block', '<div>\n#x\n</div>\n'),
    ]) {
      test(why, () => expect(_tags(text), isEmpty));
    }
  });

  group('offsets are UTF-16 code units of the text', () {
    test('after Cyrillic and supplementary characters', () {
      const String text =
          '\u{41F}\u{440}\u{438} \u{1F600} #a \u{1D49C}\u{1D49C} #b\n';
      final List<LocatedTag> tags = locateTags(text);
      expect(_tags(text), <String>['a', 'b']);
      expect(tags.first.start, text.indexOf('#a'));
      expect(tags.last.start, text.indexOf('#b'));
    });

    test('with supplementary letters and decomposed accents in a name', () {
      const String text = 'x #\u{1D49C}b #cafe\u{301} #\u{41C}\u{438}\u{440}';
      expect(_tags(text), <String>[
        '\u{1D49C}b',
        'cafe\u{301}',
        '\u{41C}\u{438}\u{440}',
      ]);
      final LocatedTag first = locateTags(text).first;
      // U+1D49C is two code units; the name is three.
      expect(first.end - first.start, 1 + 3);
    });

    test('on later lines and inside containers', () {
      const String text =
          '\u{1F600}\n\n> a\n> \u{1D49C} #x\n\n- \u{1F600} #y\n';
      expect(_tags(text), <String>['x', 'y']);
    });
  });

  test('tags keep their spelling and share a key', () {
    final List<LocatedTag> tags = locateTags('#Work #work');
    expect(tags[0].tag.name, 'Work');
    expect(tags[1].tag.name, 'work');
    expect(tags[0].tag.key, tags[1].tag.key);
  });

  test('locating tags leaves the links the locator finds unchanged', () {
    const String text = '#a [[Note]] #b [see #c [[X]]](u) [[Y#H]]';
    expect(
      locateWikiLinks(text).map((LocatedWikiLink l) => l.parts.target),
      <String>['Note', 'Y'],
    );
    expect(_tags(text), <String>['a', 'b']);
  });
}
