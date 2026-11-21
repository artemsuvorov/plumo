import '../../notes/domain/entry_name.dart';
import '../../notes/domain/text_find.dart';
import '../../vaults/domain/name_key.dart';
import '../../vaults/domain/vault_path.dart';

/// A note whose title matches a query, with where in the title it matched
/// (for highlighting).
final class TitleMatch {
  const TitleMatch(this.note, this.title, this.ranges);

  final VaultPath note;
  final String title;

  /// Matched parts of [title] as `(start, end)` pairs, in order and not
  /// overlapping.
  final List<(int, int)> ranges;
}

/// Title search until M4 brings full-text search: which of [notes] match
/// [query], best first.
///
/// Every word of the query must appear in the title, compared as names are
/// everywhere else ([nameKey]: case and Unicode form ignored, so `cafe`
/// with a combining accent matches `café`; see [findInText]). Titles
/// that equal the query come first, then titles that start with it, then
/// titles where every word matches at the start of a word, then the rest.
/// Within a rank, shorter titles come first, then by title and path, so
/// the order is stable. An empty query lists every note by title.
List<TitleMatch> matchTitles(Iterable<VaultPath> notes, String query) {
  final List<String> words = _words(query);
  final String whole = words.join(' ');
  final String wholeKey = nameKey(whole);
  final List<(int, TitleMatch)> found = <(int, TitleMatch)>[];
  for (final VaultPath note in notes) {
    final String title = noteTitleOf(note);
    if (words.isEmpty) {
      found.add((0, TitleMatch(note, title, const <(int, int)>[])));
      continue;
    }
    final List<(int, int)> ranges = <(int, int)>[];
    bool allAtWordStart = true;
    bool all = true;
    for (final String word in words) {
      final List<TextMatch> matches = findInText(title, word);
      if (matches.isEmpty) {
        all = false;
        break;
      }
      final TextMatch? atStart = matches
          .where((TextMatch m) => _startsWord(title, m.start))
          .firstOrNull;
      final TextMatch at = atStart ?? matches.first;
      allAtWordStart &= atStart != null;
      ranges.add((at.start, at.end));
    }
    if (!all) {
      continue;
    }
    final int rank = nameKey(title) == wholeKey
        ? 0
        : findInText(title, whole).firstOrNull?.start == 0
        ? 1
        : allAtWordStart
        ? 2
        : 3;
    found.add((rank, TitleMatch(note, title, _merge(ranges))));
  }
  found.sort(((int, TitleMatch) a, (int, TitleMatch) b) {
    if (a.$1 != b.$1) {
      return a.$1.compareTo(b.$1);
    }
    if (words.isNotEmpty && a.$2.title.length != b.$2.title.length) {
      return a.$2.title.length.compareTo(b.$2.title.length);
    }
    final int byTitle = nameKey(a.$2.title).compareTo(nameKey(b.$2.title));
    return byTitle != 0
        ? byTitle
        : a.$2.note.toString().compareTo(b.$2.note.toString());
  });
  return <TitleMatch>[for (final (_, TitleMatch m) in found) m];
}

List<String> _words(String text) =>
    text.split(RegExp(r'\s+')).where((String w) => w.isNotEmpty).toList();

/// Whether offset [at] of [title] starts a word: the beginning, or after
/// anything that is not a letter or digit.
bool _startsWord(String title, int at) =>
    at == 0 || !_isWordChar(title.codeUnitAt(at - 1));

bool _isWordChar(int unit) {
  final String char = String.fromCharCode(unit);
  return char.toLowerCase() != char.toUpperCase() ||
      (unit >= 0x30 && unit <= 0x39);
}

/// Sorts and joins overlapping ranges.
List<(int, int)> _merge(List<(int, int)> ranges) {
  final List<(int, int)> sorted = <(int, int)>[...ranges]
    ..sort(((int, int) a, (int, int) b) => a.$1.compareTo(b.$1));
  final List<(int, int)> merged = <(int, int)>[];
  for (final (int, int) range in sorted) {
    if (merged.isNotEmpty && range.$1 <= merged.last.$2) {
      final (int, int) last = merged.removeLast();
      merged.add((last.$1, range.$2 > last.$2 ? range.$2 : last.$2));
    } else {
      merged.add(range);
    }
  }
  return merged;
}
