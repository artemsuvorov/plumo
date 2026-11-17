import '../../notes/domain/entry_name.dart';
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
/// Every word of the query must appear in the title, ignoring case. Titles
/// that equal the query come first, then titles that start with it, then
/// titles where every word matches at the start of a word, then the rest.
/// Within a rank, shorter titles come first, then by title and path, so
/// the order is stable. An empty query lists every note by title.
List<TitleMatch> matchTitles(Iterable<VaultPath> notes, String query) {
  final List<String> words = _words(query);
  final String whole = words.join(' ');
  final List<(int, TitleMatch)> found = <(int, TitleMatch)>[];
  for (final VaultPath note in notes) {
    final String title = noteTitleOf(note);
    final String lower = title.toLowerCase();
    if (words.isEmpty) {
      found.add((0, TitleMatch(note, title, const <(int, int)>[])));
      continue;
    }
    final List<(int, int)> ranges = <(int, int)>[];
    bool allAtWordStart = true;
    bool all = true;
    for (final String word in words) {
      final int atStart = _wordStart(lower, word);
      final int at = atStart >= 0 ? atStart : lower.indexOf(word);
      if (at < 0) {
        all = false;
        break;
      }
      allAtWordStart &= atStart >= 0;
      ranges.add((at, at + word.length));
    }
    if (!all) {
      continue;
    }
    final int rank = lower == whole
        ? 0
        : lower.startsWith(whole)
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
    final int byTitle = a.$2.title.toLowerCase().compareTo(
      b.$2.title.toLowerCase(),
    );
    return byTitle != 0
        ? byTitle
        : a.$2.note.toString().compareTo(b.$2.note.toString());
  });
  return <TitleMatch>[for (final (_, TitleMatch m) in found) m];
}

List<String> _words(String text) => text
    .toLowerCase()
    .split(RegExp(r'\s+'))
    .where((String w) => w.isNotEmpty)
    .toList();

/// Where [word] starts a word of [title], or -1. A word starts at the
/// beginning or after anything that is not a letter or digit.
int _wordStart(String title, String word) {
  for (
    int at = title.indexOf(word);
    at >= 0;
    at = title.indexOf(word, at + 1)
  ) {
    if (at == 0 || !_isWordChar(title.codeUnitAt(at - 1))) {
      return at;
    }
  }
  return -1;
}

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
