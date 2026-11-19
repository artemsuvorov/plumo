import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/notes/domain/text_find.dart';

/// The matched parts of [text], as written there.
List<String> found(String text, String query) => <String>[
  for (final TextMatch m in findInText(text, query))
    text.substring(m.start, m.end),
];

void main() {
  test('every occurrence, in order, ignoring case', () {
    expect(found('Plan the plan. PLAN!', 'plan'), <String>[
      'Plan',
      'plan',
      'PLAN',
    ]);
    expect(
      findInText('Plan the plan.', 'plan').map((TextMatch m) => m.start),
      <int>[0, 9],
    );
  });

  test('matches do not overlap', () {
    expect(found('aaaa', 'aa'), <String>['aa', 'aa']);
  });

  test('an empty query or text matches nothing; spaces are literal', () {
    expect(findInText('text', ''), isEmpty);
    expect(findInText('', 'a'), isEmpty);
    expect(found('a b  c', '  '), <String>['  ']);
    expect(findInText('plan', 'zebra'), isEmpty);
  });

  test('Cyrillic case, and letters that only look accented', () {
    expect(
      found(
        '\u0421\u043F\u0438\u0441\u043E\u043A \u0438 \u0421\u041F\u0418\u0421\u041E\u041A',
        '\u0441\u043F\u0438\u0441\u043E\u043A',
      ),
      <String>[
        '\u0421\u043F\u0438\u0441\u043E\u043A',
        '\u0421\u041F\u0418\u0421\u041E\u041A',
      ],
    );
    expect(
      findInText('\u0451\u043B\u043A\u0430', '\u0435\u043B\u043A\u0430'),
      isEmpty,
    );
    expect(findInText('\u043C\u043E\u0439', '\u043C\u043E\u0438'), isEmpty);
  });

  test('composed and decomposed forms match each other', () {
    const String decomposed = 'Cafe\u0301 and \u0438\u0306\u043E\u0434';
    expect(found(decomposed, 'caf\u00E9'), <String>['Cafe\u0301']);
    expect(found(decomposed, '\u0439\u043E\u0434'), <String>[
      '\u0438\u0306\u043E\u0434',
    ]);
    expect(found('Caf\u00E9', 'cafe\u0301'), <String>['Caf\u00E9']);
  });

  test('no match inside a letter with its accents', () {
    expect(findInText('Cafe\u0301', 'cafe'), isEmpty);
    expect(findInText('Caf\u00E9', 'cafe'), isEmpty);
    expect(findInText('x\u0303', 'x'), isEmpty);
  });

  test('ranges are exact around emoji and other two-unit characters', () {
    const String text = '\u{1F600} plan \u{1F600}plan';
    expect(found(text, 'plan'), <String>['plan', 'plan']);
    expect(found(text, '\u{1F600}p'), <String>['\u{1F600}p']);
    expect(findInText(text, 'plan').first.start, 3, reason: 'two units');
  });
}
