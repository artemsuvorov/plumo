import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/markdown/data/markdown_package_parser.dart';
import 'package:plumo/features/markdown/domain/front_matter.dart';
import 'package:plumo/features/markdown/domain/markdown_document.dart';
import 'package:plumo/features/markdown/domain/wiki_link_locator.dart';

import '../../../support/markdown_outline.dart';

/// The tag names the parser finds. The parser decides what the tags are;
/// the locator, which places them, must agree unless [agrees] is false.
List<String> _tags(String text, {bool agrees = true}) {
  final List<String> parsed = <String>[
    for (final TagInline t in tagsOf(parseMarkdown(text))) t.tag.name,
  ];
  final List<String> located = <String>[
    for (final LocatedTag t in locateTags(text)) t.tag.name,
  ];
  if (agrees) {
    expect(located, parsed, reason: 'parser and locator differ on: $text');
  } else {
    expect(located, isNot(parsed));
  }
  return parsed;
}

void main() {
  group('the parser and the locator agree', () {
    for (final (String text, List<String> names) in <(String, List<String>)>[
      ('#work', <String>['work']),
      ('a #work b\n#next', <String>['work', 'next']),
      ('## Plan #todo', <String>['todo']),
      ('# #todo', <String>['todo']),
      ('- item #x\n> quote #y', <String>['x', 'y']),
      ('| a | #x |\n|---|---|\n| #y | b |', <String>['x', 'y']),
      ('#todo. #a/b/ #a//', <String>['todo', 'a/b', 'a']),
      ('#2024 #2024-01-01 #-_ #/a #a//b', <String>[]),
      ('foo#bar https://a.b/#x [#x]', <String>[]),
      (r'\#x', <String>[]),
      ('a `#x` b\n\n```\n#y\n```\n\n    #z', <String>[]),
      ('[[Note#H]] [[ #x ]] ![[#y]]', <String>[]),
      ('[see #x](https://a.b) [a](#y) ![#z](i.png)', <String>[]),
      ('<https://a.b/#x> <span title="#y">t</span>', <String>[]),
      ('<div>\n#x\n</div>\n', <String>[]),
      ('---\n# c #x\ntags: [y]\n---\n#z', <String>['z']),
      ('---\nunclosed #x\n', <String>['x']),
      (
        '\u{1F600} #\u{1D49C}b #cafe\u{301} #\u{41C}\u{438}\u{440}',
        <String>['\u{1D49C}b', 'cafe\u{301}', '\u{41C}\u{438}\u{440}'],
      ),
      ('**bold #x** *em #y*', <String>['x', 'y']),
      // `_` is a tag character, so a name runs through it, even where it
      // could close emphasis (ADR-019, section 5).
      ('_em #y_', <String>['y_']),
    ]) {
      test(text, () => expect(_tags(text), names));
    }
  });

  test('the parser decides; the locator does not know reference links', () {
    // The parser makes `[ #x][r]` a link, whose text holds no tag.
    expect(_tags('[ #x][r]\n\n[r]: https://a.b\n', agrees: false), isEmpty);
  });

  test('a tag keeps its text in the outline and in headings', () {
    expect(
      outlineOf(parseMarkdown('## Plan #todo\n\nSee #x.')),
      'h2 Plan <tag todo>\np See <tag x>.',
    );
    expect(
      plainTextOf(
        (parseMarkdown('## Plan #todo').blocks.single as HeadingBlock).inlines,
      ),
      'Plan #todo',
    );
  });

  test('the document carries its front matter as read', () {
    final MarkdownDocument document = parseMarkdown(
      '---\ntags: [a, 1]\nk: v\n---\nBody',
    );
    final FrontMatter frontMatter = document.frontMatter!;
    expect(frontMatter.content, 'tags: [a, 1]\nk: v\n');
    expect(frontMatter.tags.single.name, 'a');
    expect(frontMatter.problems.single, const UnsupportedTagValue('1'));
    expect(parseMarkdown('No front matter').frontMatter, isNull);
    expect(parseMarkdown('---\nunclosed\n').frontMatter, isNull);
  });
}
