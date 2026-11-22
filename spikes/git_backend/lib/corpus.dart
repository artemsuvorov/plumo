// Copied from spikes/index_spike/lib/corpus.dart (M4), so M5 slice 8 measures
// the same deterministic corpus as the M4 index timings.

/// A deterministic synthetic vault: the same notes on every platform and
/// every run, so timings and results can be compared.
library;

/// One note of the corpus: its vault-relative path and its text.
final class CorpusNote {
  const CorpusNote(this.path, this.text);

  final String path;
  final String text;

  String get title {
    final String name = path.split('/').last;
    return name.substring(0, name.length - 3);
  }
}

/// A small linear congruential generator, so the corpus does not depend on
/// `dart:math`'s implementation.
final class Lcg {
  Lcg(int seed) : _state = seed & 0x7fffffff;

  int _state;

  int next(int bound) {
    _state = (_state * 1103515245 + 12345) & 0x7fffffff;
    return _state % bound;
  }

  T pick<T>(List<T> items) => items[next(items.length)];
}

const List<String> _english = <String>[
  'project',
  'meeting',
  'notes',
  'idea',
  'plan',
  'review',
  'design',
  'garden',
  'travel',
  'budget',
  'reading',
  'list',
  'today',
  'week',
  'architecture',
  'search',
  'index',
  'link',
  'sync',
  'conflict',
  'merge',
  'flutter',
  'dart',
  'android',
  'windows',
  'release',
  'build',
  'test',
  'recipe',
  'coffee',
  'mountain',
  'river',
  'history',
  'question',
  'answer',
  'summary',
  'draft',
  'chapter',
  'book',
  'paper',
  'research',
  'method',
  'result',
  'problem',
  'solution',
  'example',
  'pattern',
  'model',
  'data',
  'value',
  'state',
  'event',
  'time',
  'place',
  'person',
  'team',
  'goal',
  'task',
  'habit',
  'health',
  'music',
  'film',
  'language',
  'learning',
  'the',
  'and',
  'with',
  'from',
  'about',
  'into',
  'over',
  'under',
  'after',
  'before',
  'because',
  'while',
  'every',
  'small',
  'large',
  'quick',
  'slow',
];

const List<String> _russian = <String>[
  'заметка',
  'проект',
  'встреча',
  'идея',
  'план',
  'обзор',
  'дизайн',
  'сад',
  'путешествие',
  'бюджет',
  'чтение',
  'список',
  'сегодня',
  'неделя',
  'архитектура',
  'поиск',
  'индекс',
  'ссылка',
  'синхронизация',
  'конфликт',
  'ёжик',
  'ёлка',
  'мой',
  'мои',
  'край',
  'краи',
  'объём',
  'подъезд',
  'история',
  'вопрос',
  'ответ',
  'черновик',
  'глава',
  'книга',
  'метод',
  'результат',
  'задача',
  'решение',
  'пример',
  'модель',
  'данные',
  'время',
];

const List<String> _folders = <String>[
  'Projects',
  'Projects/Plumo',
  'Projects/Garden',
  'Journal',
  'Journal/2026',
  'Reading',
  'Reading/Books',
  'Work',
  'Work/Meetings',
  'Archive',
  'Заметки',
  'Заметки/Дом',
  'Ideas',
  'Recipes',
  'Travel',
];

/// [count] notes with titles, headings, paragraphs in English and Russian,
/// and wiki links to other titles. About 5% of titles repeat in another
/// folder, as real vaults have duplicate names.
List<CorpusNote> generateCorpus(int count, {int seed = 42}) {
  final Lcg random = Lcg(seed);
  final List<String> titles = <String>[];
  final List<String> paths = <String>[];
  for (int i = 0; i < count; i++) {
    final String folder = random.pick(_folders);
    String title;
    if (i > 20 && random.next(20) == 0) {
      title = titles[random.next(titles.length)];
    } else {
      final List<String> words = random.next(4) == 0 ? _russian : _english;
      title = '${_capital(random.pick(words))} ${random.pick(words)} $i';
    }
    String path = '$folder/$title.md';
    if (paths.contains(path)) {
      path = '$folder/$title ($i).md';
    }
    titles.add(title);
    paths.add(path);
  }
  return <CorpusNote>[
    for (int i = 0; i < count; i++)
      CorpusNote(paths[i], _body(random, titles[i], titles)),
  ];
}

String _body(Lcg random, String title, List<String> titles) {
  final StringBuffer out = StringBuffer('# $title\n\n');
  final int sections = 1 + random.next(4);
  for (int s = 0; s < sections; s++) {
    out.write(
      '## ${_capital(random.pick(_english))} ${random.pick(_russian)}\n\n',
    );
    final int paragraphs = 1 + random.next(3);
    for (int p = 0; p < paragraphs; p++) {
      final int words = 40 + random.next(80);
      for (int w = 0; w < words; w++) {
        if (w > 0) {
          out.write(' ');
        }
        final int roll = random.next(100);
        if (roll < 25) {
          // Rare words: a long tail, so that queries are selective as in
          // real notes.
          out.write(rareWord(random.next(20000)));
        } else if (roll < 27) {
          out.write('[[${random.pick(titles)}]]');
        } else if (roll < 30) {
          out.write(random.pick(_russian));
        } else {
          out.write(random.pick(_english));
        }
      }
      out.write('.\n\n');
    }
  }
  return out.toString();
}

const List<String> _syllables = <String>[
  'ka',
  'lo',
  'mi',
  'ru',
  'te',
  'sa',
  'vo',
  'ne',
  'pi',
  'da',
  'zu',
  'fe',
  'go',
  'ha',
  'ji',
  'ke',
  'li',
  'mo',
  'nu',
  'po',
  'ri',
  'su',
  'ta',
  'wi',
];

/// The [n]th word of a synthetic vocabulary of three-syllable words.
/// Word 0 is "kalomiru"... see [_syllables]; used with a skewed choice, so
/// some rare words are common and most appear in a few notes.
String rareWord(int n) {
  final int skewed = (n * n) ~/ 20000;
  final int a = skewed % 24;
  final int b = (skewed ~/ 24) % 24;
  final int c = (skewed ~/ 576) % 24;
  return '${_syllables[a]}${_syllables[b]}${_syllables[c]}${_syllables[(a + b + c) % 24]}';
}

String _capital(String word) =>
    word.isEmpty ? word : word[0].toUpperCase() + word.substring(1);

final RegExp _wikiLink = RegExp(r'\[\[([^\[\]|#\n]+)');

/// The link targets of [text], lower-cased: enough to compare backlink
/// storage and queries. The real locator (ADR-011) is M4 slice 1.
List<String> linkTargets(String text) => <String>[
  for (final RegExpMatch match in _wikiLink.allMatches(text))
    match[1]!.trim().toLowerCase(),
];
