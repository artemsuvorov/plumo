import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/markdown/domain/tag_name.dart';

void main() {
  group('isTagName accepts', () {
    for (final String name in <String>[
      'work',
      'Work',
      'project/plumo',
      'a/b/c',
      'a-b_c',
      'y2024',
      '_draft',
      // Cyrillic, CJK, a supplementary letter, a decomposed accent.
      '\u{41F}\u{440}\u{438}\u{432}\u{435}\u{442}',
      '\u{65E5}\u{672C}',
      '\u{1D49C}',
      '\u{1D49C}b',
      'cafe\u{301}',
    ]) {
      test(name, () => expect(isTagName(name), isTrue));
    }
  });

  group('isTagName refuses', () {
    for (final (String why, String name) in <(String, String)>[
      ('empty', ''),
      ('digits only', '2024'),
      ('a date', '2024-01-01'),
      ('no letter', '-_-'),
      ('a leading slash', '/a'),
      ('a trailing slash', 'a/'),
      ('an empty level', 'a//b'),
      ('a space', 'a b'),
      ('a comma', 'a,b'),
      ('a hash', '#a'),
      ('a dot', 'a.b'),
      ('an emoji', 'a\u{1F600}'),
      ('only an emoji', '\u{1F600}'),
    ]) {
      test(why, () => expect(isTagName(name), isFalse));
    }
  });

  group('Tag', () {
    test('keeps the spelling and compares by nameKey', () {
      final Tag upper = Tag('Work');
      final Tag lower = Tag('work');
      expect(upper.name, 'Work');
      expect(upper.key, lower.key);
      expect(upper, isNot(lower));
    });

    test('composed and decomposed accents are one key', () {
      final Tag composed = Tag('caf\u{E9}');
      final Tag decomposed = Tag('cafe\u{301}');
      expect(composed.name, isNot(decomposed.name));
      expect(composed.key, decomposed.key);
    });
  });
}
