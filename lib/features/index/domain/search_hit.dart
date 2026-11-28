import '../../vaults/domain/name_key.dart';
import '../../vaults/domain/vault_path.dart';

/// A note found by full-text search.
final class SearchHit {
  const SearchHit({
    required this.note,
    required this.inTitle,
    required this.snippet,
    required this.matched,
    this.conflictCopy = false,
  });

  final VaultPath note;

  /// Whether every word was found in the title. Such notes come first.
  final bool inTitle;

  /// A few words of the note's text around the first match, on one line,
  /// or empty.
  final String snippet;

  /// The ranges of [snippet] that matched.
  final List<(int, int)> matched;

  /// A conflict copy: shown marked, after the other notes (ADR-018,
  /// section 6).
  final bool conflictCopy;

  @override
  String toString() => '$note${inTitle ? ' (title)' : ''}';
}

final RegExp _notWordCharacter = RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true);

/// The words of a search [query], as search compares them: split at
/// anything that is not a letter, mark, or digit, each word through
/// [nameKey] (Unicode NFC and lower case), so a query matches text in
/// either normalization form and any letter case. Everything else, such
/// as quotes, `*`, or `-`, is only a separator: typed search syntax is
/// never interpreted.
List<String> searchTerms(String query) => <String>[
  for (final String word in nameKey(query).split(_notWordCharacter))
    if (word.isNotEmpty) word,
];
