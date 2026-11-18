import 'dart:convert';
import 'dart:io';

import 'corpus.dart';

/// Candidate B: an in-memory inverted index, rebuilt from a saved snapshot
/// of the notes' text (or from the files) when a vault opens.
final class MemoryIndex {
  final Map<String, _Doc> _docs = <String, _Doc>{};
  Map<String, Set<String>>? _postings;
  List<String>? _sortedTokens;

  int get length => _docs.length;

  void upsert(
    String path,
    String text, {
    required int size,
    required int mtime,
    required String hash,
  }) {
    _docs[path] = _Doc(path, text, size, mtime, hash);
    _postings = null;
  }

  void delete(String path) {
    _docs.remove(path);
    _postings = null;
  }

  /// Builds the token table; queries call it lazily after changes.
  void prepare() {
    final Map<String, Set<String>> postings = <String, Set<String>>{};
    for (final _Doc doc in _docs.values) {
      for (final String token in tokens('${doc.title} ${doc.text}')) {
        (postings[token] ??= <String>{}).add(doc.path);
      }
    }
    _postings = postings;
    _sortedTokens = postings.keys.toList()..sort();
  }

  List<String> search(String query, {int limit = 50}) {
    if (_postings == null) {
      prepare();
    }
    final List<String> words = tokens(query).toList();
    if (words.isEmpty) {
      return const <String>[];
    }
    Set<String>? hits;
    for (final String word in words) {
      final Set<String> matches = <String>{};
      final List<String> sorted = _sortedTokens!;
      int i = _lowerBound(sorted, word);
      while (i < sorted.length && sorted[i].startsWith(word)) {
        matches.addAll(_postings![sorted[i]]!);
        i++;
      }
      hits = hits == null ? matches : hits.intersection(matches);
      if (hits.isEmpty) {
        return const <String>[];
      }
    }
    final List<String> result = hits!.toList()
      ..sort((String a, String b) {
        final int ta = _titleScore(_docs[a]!, words);
        final int tb = _titleScore(_docs[b]!, words);
        return ta != tb ? tb - ta : a.compareTo(b);
      });
    return result.take(limit).toList();
  }

  List<String> backlinks(String title) {
    final String key = title.toLowerCase();
    return <String>[
      for (final _Doc doc in _docs.values)
        if (doc.links.contains(key)) doc.path,
    ]..sort();
  }

  String dump() {
    final StringBuffer out = StringBuffer();
    final List<_Doc> docs = _docs.values.toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final _Doc doc in docs) {
      out.writeln('${doc.path}|${doc.title}|${doc.hash}|${doc.text.length}');
    }
    return out.toString();
  }

  /// Saves the notes' text and file state, so a restart need not read every
  /// note again.
  void save(File file) {
    final String json = jsonEncode(<Object>[
      for (final _Doc d in _docs.values)
        <Object>[d.path, d.size, d.mtime, d.hash, d.text],
    ]);
    final File temp = File('${file.path}.tmp')
      ..writeAsStringSync(json, flush: true);
    temp.renameSync(file.path);
  }

  static MemoryIndex load(File file) {
    final MemoryIndex index = MemoryIndex();
    for (final Object? item
        in jsonDecode(file.readAsStringSync()) as List<Object?>) {
      final List<Object?> d = item! as List<Object?>;
      index.upsert(
        d[0]! as String,
        d[4]! as String,
        size: d[1]! as int,
        mtime: d[2]! as int,
        hash: d[3]! as String,
      );
    }
    return index;
  }

  static int _titleScore(_Doc doc, List<String> words) {
    final String title = doc.title.toLowerCase();
    return words.where(title.contains).length;
  }

  static int _lowerBound(List<String> sorted, String value) {
    int low = 0;
    int high = sorted.length;
    while (low < high) {
      final int mid = (low + high) >> 1;
      if (sorted[mid].compareTo(value) < 0) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }
}

final class _Doc {
  _Doc(this.path, this.text, this.size, this.mtime, this.hash)
    : title = CorpusNote(path, '').title,
      links = linkTargets(text).toSet();

  final String path;
  final String title;
  final String text;
  final int size;
  final int mtime;
  final String hash;
  final Set<String> links;
}

final RegExp _split = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// Lower-cased words, as unicode61 without diacritic removal splits them.
Iterable<String> tokens(String text) =>
    text.toLowerCase().split(_split).where((String t) => t.isNotEmpty);
