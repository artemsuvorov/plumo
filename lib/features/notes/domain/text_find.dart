import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// A match of Find in note: the range of the original text, in UTF-16
/// code units, [start] inclusive, [end] exclusive.
typedef TextMatch = ({int start, int end});

final RegExp _mark = RegExp(r'\p{M}', unicode: true);

/// Every occurrence of [query] in [text], in order and not overlapping.
///
/// Letter case is ignored, and composed and decomposed forms of a letter
/// are the same (`é` as one character or as `e` plus an accent), as for
/// names (ADR-011, section 1a). A match never starts or ends inside a
/// letter with its accents, so `e` does not match the `e` of a decomposed
/// `é`. Accents are not ignored: `e` does not find `é`, and `е` does not
/// find `ё`. An empty [query] matches nothing. Ranges point into [text]
/// as it is; nothing is changed.
List<TextMatch> findInText(String text, String query) {
  final String needle = _fold(query);
  if (needle.isEmpty || text.isEmpty) {
    return const <TextMatch>[];
  }
  // The text folded cluster by cluster (a character with the marks that
  // follow it), with where each cluster starts in the folded text and in
  // the original.
  final StringBuffer folded = StringBuffer();
  final List<int> foldedStarts = <int>[];
  final List<int> originalStarts = <int>[];
  final List<int> runes = text.runes.toList();
  int offset = 0;
  int i = 0;
  while (i < runes.length) {
    final int clusterStart = offset;
    final StringBuffer cluster = StringBuffer()..writeCharCode(runes[i]);
    offset += runes[i] > 0xFFFF ? 2 : 1;
    i++;
    while (i < runes.length && _mark.hasMatch(String.fromCharCode(runes[i]))) {
      cluster.writeCharCode(runes[i]);
      offset += runes[i] > 0xFFFF ? 2 : 1;
      i++;
    }
    foldedStarts.add(folded.length);
    originalStarts.add(clusterStart);
    folded.write(_fold(cluster.toString()));
  }
  foldedStarts.add(folded.length);
  originalStarts.add(text.length);

  final String haystack = folded.toString();
  // Folded position -> cluster index, for positions at cluster starts.
  final Map<int, int> clusterAt = <int, int>{
    for (int c = 0; c < foldedStarts.length; c++) foldedStarts[c]: c,
  };
  final List<TextMatch> found = <TextMatch>[];
  int from = 0;
  while (true) {
    final int at = haystack.indexOf(needle, from);
    if (at < 0) {
      break;
    }
    final int? first = clusterAt[at];
    final int? after = clusterAt[at + needle.length];
    if (first != null && after != null) {
      found.add((start: originalStarts[first], end: originalStarts[after]));
      from = at + needle.length;
    } else {
      from = at + 1;
    }
  }
  return found;
}

/// Lower case, then NFC.
String _fold(String s) => unorm.nfc(s.toLowerCase());
