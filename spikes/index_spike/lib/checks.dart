import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'corpus.dart';
import 'memory_index.dart';
import 'sqlite_index.dart';

/// The spike's checks and measurements. The same code runs on the host
/// (`flutter test`), in integration tests, and in a release build (the app
/// in `main.dart`), so the release run is the one that counts for D-09.
///
/// Everything runs in a background isolate, as the app's indexer would:
/// that also proves SQLite loads outside the UI isolate.
Future<Map<String, Object?>> runSpike(
  Directory work, {
  int benchmarkNotes = 5000,
}) {
  final String path = work.path;
  return Isolate.run(() => _run(Directory(path), benchmarkNotes));
}

Map<String, Object?> _run(Directory work, int benchmarkNotes) {
  if (work.existsSync()) {
    work.deleteSync(recursive: true);
  }
  work.createSync(recursive: true);
  final Map<String, Object?> report = <String, Object?>{
    'platform':
        '${Platform.operatingSystem} ${Platform.version.split(' ').first}',
    'checks': <Map<String, Object?>>[],
  };
  void check(String name, Object? Function() body) {
    final List<Map<String, Object?>> checks =
        report['checks']! as List<Map<String, Object?>>;
    try {
      final Object? detail = body();
      checks.add(<String, Object?>{'name': name, 'ok': true, 'detail': detail});
    } catch (error) {
      checks.add(<String, Object?>{
        'name': name,
        'ok': false,
        'detail': '$error',
      });
    }
  }

  check('sqlite and fts5 available', () => _availability());
  check('unicode and cyrillic search', () => _unicode());
  check('query input is never fts syntax', () => _queryEscaping(work));
  check('incremental equals rebuild', () => _consistency(work));
  check('corrupt index is detected and rebuilt', () => _corruption(work));
  check('index write failures are catchable', () => _writeFailures(work));
  report['benchmark'] = _benchmark(work, benchmarkNotes);
  return report;
}

void _expect(bool condition, String message) {
  if (!condition) {
    throw StateError(message);
  }
}

// --- Availability -----------------------------------------------------------

Object? _availability() {
  final Database db = sqlite3.openInMemory();
  try {
    final bool fts5 =
        db
            .select("SELECT sqlite_compileoption_used('ENABLE_FTS5')")
            .first
            .columnAt(0) ==
        1;
    db.execute("CREATE VIRTUAL TABLE t USING fts5(x, tokenize = 'unicode61')");
    db.execute("INSERT INTO t VALUES ('hello world')");
    _expect(
      db.select("SELECT * FROM t WHERE t MATCH 'hello'").length == 1,
      'fts5 match',
    );
    bool trigram = true;
    try {
      db.execute("CREATE VIRTUAL TABLE g USING fts5(x, tokenize = 'trigram')");
    } on SqliteException {
      trigram = false;
    }
    _expect(fts5, 'ENABLE_FTS5 not compiled in');
    return <String, Object?>{
      'sqlite': sqlite3.version.libVersion,
      'sourceId': sqlite3.version.sourceId.substring(0, 19),
      'fts5': fts5,
      'trigramTokenizer': trigram,
    };
  } finally {
    db.close();
  }
}

// --- Unicode ----------------------------------------------------------------

const List<String> _unicodeDocs = <String>[
  'Список дел на неделю',
  'ЁЖИК и ёлка',
  'мой дом',
  'мои книги',
  'Café crème brûlée',
  '日本語のノート',
  'Straße und Fluss',
];

/// What each query finds with each `remove_diacritics` setting, and the
/// expectations for the chosen setting, 2: Latin accents are folded
/// (cafe finds café), while ё and е, й and и stay distinct letters, as
/// Russian needs.
Object? _unicode() {
  const Map<String, List<int>> expectedWithTwo = <String, List<int>>{
    'список': <int>[0],
    'СПИСОК': <int>[0],
    'спис': <int>[0],
    'ёжик': <int>[1],
    'ЁЛКА': <int>[1],
    'ежик': <int>[],
    'мой': <int>[2],
    'мои': <int>[3],
    'café': <int>[4],
    'CAFÉ': <int>[4],
    'cafe': <int>[4],
    '日本': <int>[5],
    'ノート': <int>[],
    'straße': <int>[6],
    'strasse': <int>[],
  };
  final Map<String, Object?> table = <String, Object?>{};
  for (final int mode in <int>[0, 1, 2]) {
    final Database db = sqlite3.openInMemory();
    db.execute(
      "CREATE VIRTUAL TABLE t USING fts5(x, tokenize = 'unicode61 remove_diacritics $mode')",
    );
    for (int i = 0; i < _unicodeDocs.length; i++) {
      db.execute('INSERT INTO t(rowid, x) VALUES (?, ?)', <Object>[
        i,
        _unicodeDocs[i],
      ]);
    }
    final Map<String, List<int>> found = <String, List<int>>{
      for (final String query in expectedWithTwo.keys)
        query: <int>[
          for (final Row row in db.select(
            'SELECT rowid FROM t WHERE t MATCH ? ORDER BY rowid',
            <Object>[ftsQuery(query)],
          ))
            row.columnAt(0) as int,
        ],
    };
    db.close();
    table['remove_diacritics=$mode'] = <String, Object?>{
      for (final MapEntry<String, List<int>> e in found.entries) e.key: e.value,
    };
    if (mode == 2) {
      for (final MapEntry<String, List<int>> e in expectedWithTwo.entries) {
        _expect(
          const ListEquality().equals(found[e.key]!, e.value),
          '"${e.key}" found ${found[e.key]}, expected ${e.value}',
        );
      }
    }
  }
  return table;
}

final class ListEquality {
  const ListEquality();

  bool equals(List<int> a, List<int> b) =>
      a.length == b.length &&
      <int>[
        for (int i = 0; i < a.length; i++)
          if (a[i] != b[i]) i,
      ].isEmpty;
}

Object? _queryEscaping(Directory work) {
  final SqliteIndex index = SqliteIndex.open(
    File(p.join(work.path, 'escape.sqlite')),
  );
  try {
    index.upsert(
      'a.md',
      'NOT OR AND near "quoted" text*',
      size: 1,
      mtime: 1,
      hash: 'x',
    );
    final List<String> inputs = <String>[
      'NOT',
      'OR',
      '"',
      'near(',
      'text*',
      '-x',
      'title:a',
      '^a',
      '',
      '   ',
      '"quoted"',
    ];
    return <String, Object?>{
      for (final String input in inputs) input: index.search(input).length,
    };
  } finally {
    index.close();
  }
}

// --- Consistency ------------------------------------------------------------

/// A scripted sequence of edits, renames, moves, deletes, and creations,
/// applied to a set of files.
Map<String, String> _applyScript(
  Map<String, String> files,
  void Function(String op, String path, [String? to]) record,
) {
  final Lcg random = Lcg(7);
  final List<String> paths = files.keys.toList()..sort();
  for (int i = 0; i < 30; i++) {
    final String path = paths[random.next(paths.length)];
    if (!files.containsKey(path)) {
      continue;
    }
    files[path] =
        '${files[path]!}\nEdited $i with [[Created note $i]] and ёжик.\n';
    record('edit', path);
  }
  for (int i = 0; i < 15; i++) {
    final String from = paths[(i * 7) % paths.length];
    if (!files.containsKey(from)) {
      continue;
    }
    final String to = i.isEven
        ? 'Renamed/${CorpusNote(from, '').title} renamed.md'
        : 'Moved/${from.split('/').last}';
    if (files.containsKey(to)) {
      continue;
    }
    files[to] = files.remove(from)!;
    record('move', from, to);
  }
  for (int i = 0; i < 15; i++) {
    final String path = paths[(i * 13 + 5) % paths.length];
    if (files.remove(path) != null) {
      record('delete', path);
    }
  }
  for (int i = 0; i < 15; i++) {
    final String path = 'Created/Created note $i.md';
    files[path] = '# Created note $i\n\nNew text about список and [[Home]].\n';
    record('create', path);
  }
  return files;
}

const List<String> _consistencyQueries = <String>[
  'project',
  'proj',
  'project meeting',
  'список',
  'ёжик',
  'renamed',
  'created note',
  'edited',
  'zzzz',
];

Object? _consistency(Directory work) {
  final Map<String, String> files = <String, String>{
    for (final CorpusNote note in generateCorpus(400, seed: 3))
      note.path: note.text,
  };
  String hash(String text) => sha256.convert(utf8.encode(text)).toString();

  final File incrementalFile = File(p.join(work.path, 'incremental.sqlite'));
  final SqliteIndex incremental = SqliteIndex.open(incrementalFile);
  final MemoryIndex memoryIncremental = MemoryIndex();
  void put(String path, String text) {
    incremental.upsert(
      path,
      text,
      size: text.length,
      mtime: 0,
      hash: hash(text),
    );
    memoryIncremental.upsert(
      path,
      text,
      size: text.length,
      mtime: 0,
      hash: hash(text),
    );
  }

  incremental.transaction(() => files.forEach(put));
  int operations = 0;
  _applyScript(files, (String op, String path, [String? to]) {
    operations++;
    // One transaction per operation, as the app would apply change events.
    incremental.transaction(() {
      switch (op) {
        case 'edit' || 'create':
          put(path, files[path]!);
        case 'move':
          incremental.delete(path);
          memoryIncremental.delete(path);
          put(to!, files[to]!);
        case 'delete':
          incremental.delete(path);
          memoryIncremental.delete(path);
      }
    });
  });

  final SqliteIndex rebuilt = SqliteIndex.open(
    File(p.join(work.path, 'rebuilt.sqlite')),
  );
  final MemoryIndex memoryRebuilt = MemoryIndex();
  rebuilt.transaction(() {
    files.forEach((String path, String text) {
      rebuilt.upsert(path, text, size: text.length, mtime: 0, hash: hash(text));
      memoryRebuilt.upsert(
        path,
        text,
        size: text.length,
        mtime: 0,
        hash: hash(text),
      );
    });
  });
  try {
    _expect(
      incremental.dump() == rebuilt.dump(),
      'sqlite: incremental dump differs from rebuild',
    );
    _expect(
      memoryIncremental.dump() == memoryRebuilt.dump(),
      'memory: incremental dump differs from rebuild',
    );
    _expect(
      incremental.integrityProblem() == null,
      'sqlite integrity after updates',
    );
    for (final String query in _consistencyQueries) {
      final List<String> a = incremental.search(query, limit: 1000);
      final List<String> b = rebuilt.search(query, limit: 1000);
      _expect(
        a.join('\n') == b.join('\n'),
        'sqlite results for "$query" differ',
      );
      final Set<String> m = memoryIncremental
          .search(query, limit: 1000)
          .toSet();
      _expect(
        m.length == a.length && m.containsAll(a),
        'memory and sqlite disagree on "$query"',
      );
    }
    for (final String title in <String>['home', 'created note 3']) {
      _expect(
        incremental.backlinks(title).join() ==
                rebuilt.backlinks(title).join() &&
            incremental.backlinks(title).join() ==
                memoryRebuilt.backlinks(title).join(),
        'backlinks of "$title" differ',
      );
    }
    return <String, Object?>{
      'notes': files.length,
      'operations': operations,
      'queriesCompared': _consistencyQueries.length,
    };
  } finally {
    incremental.close();
    rebuilt.close();
  }
}

// --- Corruption -------------------------------------------------------------

/// Damages a built index in several ways; each must be detected on open or
/// by the integrity checks, after which the files are deleted and rebuilt.
Object? _corruption(Directory work) {
  final List<CorpusNote> notes = generateCorpus(300, seed: 5);
  final File file = File(p.join(work.path, 'corrupt.sqlite'));

  void build() {
    SqliteIndex.deleteFiles(file);
    final SqliteIndex index = SqliteIndex.open(file);
    index.transaction(() {
      for (final CorpusNote note in notes) {
        index.upsert(
          note.path,
          note.text,
          size: note.text.length,
          mtime: 0,
          hash: '',
        );
      }
    });
    index.db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    index.close();
  }

  /// Opens and checks; returns how the damage showed, or null if unnoticed.
  String? detect() {
    SqliteIndex? index;
    try {
      index = SqliteIndex.open(file);
      final String? problem = index.integrityProblem();
      if (problem != null) {
        return problem;
      }
      index.search('project');
      return null;
    } on SqliteException catch (e) {
      return 'SqliteException ${e.extendedResultCode}: ${e.message}';
    } on StateError catch (e) {
      return 'StateError: ${e.message}';
    } finally {
      index?.close();
    }
  }

  final Map<String, void Function()> damages = <String, void Function()>{
    'garbage header': () {
      final RandomAccessFile raf = file.openSync(mode: FileMode.append);
      raf.setPositionSync(0);
      raf.writeFromSync(List<int>.filled(100, 0x41));
      raf.closeSync();
    },
    'truncated to half': () {
      final RandomAccessFile raf = file.openSync(mode: FileMode.append);
      raf.truncateSync(raf.lengthSync() ~/ 2);
      raf.closeSync();
    },
    'scrambled pages in the middle': () {
      final RandomAccessFile raf = file.openSync(mode: FileMode.append);
      final int length = raf.lengthSync();
      for (int at = length ~/ 3; at < length * 2 ~/ 3; at += 4096) {
        raf.setPositionSync(at + 100);
        raf.writeFromSync(List<int>.generate(64, (int i) => (i * 37) & 0xff));
      }
      raf.closeSync();
    },
    'empty file': () => file.writeAsBytesSync(const <int>[]),
    'newer schema version': () {
      final Database db = sqlite3.open(file.path);
      db.execute('PRAGMA user_version = 99');
      db.close();
    },
  };
  final Map<String, Object?> outcome = <String, Object?>{};
  for (final MapEntry<String, void Function()> damage in damages.entries) {
    build();
    damage.value();
    final String? how = detect();
    // Recovery: delete every index file and rebuild from the notes.
    build();
    final String? after = detect();
    outcome[damage.key] = <String, Object?>{
      'detected': how == null
          ? 'NOT DETECTED'
          : how.length > 160
          ? '${how.substring(0, 160)}...'
          : how,
      'afterRebuild': after ?? 'ok',
    };
  }
  for (final Object? value in outcome.values) {
    final Map<String, Object?> v = value! as Map<String, Object?>;
    _expect(v['afterRebuild'] == 'ok', 'rebuild did not recover: $outcome');
  }
  // An empty file is a fresh database to SQLite: not an error. The index
  // is simply empty and reconciliation fills it.
  for (final MapEntry<String, Object?> e in outcome.entries) {
    if (e.key != 'empty file') {
      _expect(
        (e.value! as Map<String, Object?>)['detected'] != 'NOT DETECTED',
        '${e.key} not detected',
      );
    }
  }
  return outcome;
}

// --- Write failures ---------------------------------------------------------

Object? _writeFailures(Directory work) {
  final File file = File(p.join(work.path, 'busy.sqlite'));
  SqliteIndex.open(file).close();
  final Map<String, Object?> result = <String, Object?>{};

  // Read-only: an index that cannot be written must fail with a catchable
  // exception, never take the note write with it.
  final Database readOnly = sqlite3.open(file.path, mode: OpenMode.readOnly);
  try {
    readOnly.execute(
      "INSERT INTO notes(path, title, title_key, size, mtime, hash) VALUES ('a', 'a', 'a', 0, 0, '')",
    );
    result['readOnly'] = 'no error';
  } on SqliteException catch (e) {
    result['readOnly'] = 'SqliteException ${e.extendedResultCode}';
  } finally {
    readOnly.close();
  }

  // Busy: another connection holds the write lock.
  final Database holder = sqlite3.open(file.path)..execute('BEGIN IMMEDIATE');
  final SqliteIndex writer = SqliteIndex.open(file);
  try {
    writer.db.execute('PRAGMA busy_timeout = 100');
    writer.upsert('b.md', 'text', size: 4, mtime: 0, hash: '');
    result['busy'] = 'no error';
  } on SqliteException catch (e) {
    result['busy'] = 'SqliteException ${e.extendedResultCode}';
  } finally {
    holder.execute('ROLLBACK');
    holder.close();
    writer.close();
  }
  _expect(
    result.values.every((Object? v) => '$v'.startsWith('SqliteException')),
    'failures: $result',
  );
  return result;
}

// --- Benchmark --------------------------------------------------------------

const List<String> _benchmarkQueries = <String>[
  'kalomiru',
  'kalo',
  'kalomiru tesavo',
  'proj',
  'project meeting',
  'architecture sync release',
  'список',
  'спис',
  'ёжик заметка',
  'zzzz',
];

double _ms(Stopwatch watch) => watch.elapsedMicroseconds / 1000;

/// Average milliseconds of [runs] calls of [body].
double _average(int runs, void Function() body) {
  final Stopwatch watch = Stopwatch()..start();
  for (int i = 0; i < runs; i++) {
    body();
  }
  return double.parse((_ms(watch) / runs).toStringAsFixed(3));
}

Object? _benchmark(Directory work, int count) {
  final Map<String, Object?> out = <String, Object?>{'notes': count};
  final Directory vault = Directory(p.join(work.path, 'vault'));
  int bytes = 0;
  for (final CorpusNote note in generateCorpus(count)) {
    final File file = File(
      p.joinAll(<String>[vault.path, ...note.path.split('/')]),
    );
    file.parent.createSync(recursive: true);
    final List<int> encoded = utf8.encode(note.text);
    bytes += encoded.length;
    file.writeAsBytesSync(encoded);
  }
  out['vaultBytes'] = bytes;

  // Reconciliation on open: list every file with its size and time.
  final Stopwatch watch = Stopwatch()..start();
  final Map<String, (int, int)> stats = <String, (int, int)>{};
  for (final FileSystemEntity entity in vault.listSync(recursive: true)) {
    if (entity is File) {
      final FileStat stat = entity.statSync();
      stats[p.split(p.relative(entity.path, from: vault.path)).join('/')] = (
        stat.size,
        stat.modified.millisecondsSinceEpoch,
      );
    }
  }
  out['statAllFilesMs'] = _ms(watch);

  // Reading, decoding, and hashing every note: the cost of a full rebuild
  // before any index work.
  watch.reset();
  final Map<String, String> texts = <String, String>{};
  final Map<String, String> hashes = <String, String>{};
  for (final String path in stats.keys) {
    final List<int> raw = File(
      p.joinAll(<String>[vault.path, ...path.split('/')]),
    ).readAsBytesSync();
    texts[path] = utf8.decode(raw);
    hashes[path] = sha256.convert(raw).toString();
  }
  out['readHashAllFilesMs'] = _ms(watch);

  // Candidate A.
  final File dbFile = File(p.join(work.path, 'bench.sqlite'));
  SqliteIndex.deleteFiles(dbFile);
  watch.reset();
  SqliteIndex index = SqliteIndex.open(dbFile);
  index.transaction(() {
    for (final String path in texts.keys) {
      index.upsert(
        path,
        texts[path]!,
        size: stats[path]!.$1,
        mtime: stats[path]!.$2,
        hash: hashes[path]!,
      );
    }
  });
  out['sqliteBuildMs'] = _ms(watch);
  index.db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
  index.close();
  out['sqliteFileBytes'] = dbFile.lengthSync();

  watch.reset();
  index = SqliteIndex.open(dbFile);
  final int known = index.fileStates().length;
  out['sqliteReopenAndLoadStatesMs'] = _ms(watch);
  _expect(known == count, 'reopen saw $known notes');

  final List<String> paths = texts.keys.toList();
  int n = 0;
  out['sqliteUpdateOneNoteMs'] = _average(20, () {
    final String path = paths[(n++ * 97) % paths.length];
    final String text = '${texts[path]!}\nOne more line $n.\n';
    index.transaction(
      () => index.upsert(path, text, size: text.length, mtime: n, hash: 'h$n'),
    );
  });
  out['sqliteQueries'] = <String, Object?>{
    for (final String query in _benchmarkQueries)
      query: <String, Object?>{
        'hits': index.search(query, limit: 100000).length,
        'ms': _average(10, () => index.search(query)),
      },
  };
  out['sqliteSnippetQueryMs'] = _average(
    10,
    () => index.searchWithSnippets('project meeting'),
  );
  out['sqliteSampleSnippet'] = index
      .searchWithSnippets('ёжик заметка', limit: 1)
      .firstOrNull
      ?.$2;
  final String title = CorpusNote(paths[10], '').title;
  out['sqliteBacklinksMs'] = _average(20, () => index.backlinks(title));
  watch.reset();
  final String? integrity = index.integrityProblem();
  out['sqliteIntegrityCheckMs'] = _ms(watch);
  _expect(integrity == null, 'integrity: $integrity');
  index.close();

  // Candidate B.
  watch.reset();
  MemoryIndex memory = MemoryIndex();
  for (final String path in texts.keys) {
    memory.upsert(
      path,
      texts[path]!,
      size: stats[path]!.$1,
      mtime: stats[path]!.$2,
      hash: hashes[path]!,
    );
  }
  memory.prepare();
  out['memoryBuildMs'] = _ms(watch);
  final File snapshot = File(p.join(work.path, 'bench.json'));
  watch.reset();
  memory.save(snapshot);
  out['memorySaveMs'] = _ms(watch);
  out['memorySnapshotBytes'] = snapshot.lengthSync();
  watch.reset();
  memory = MemoryIndex.load(snapshot)..prepare();
  out['memoryLoadAndPrepareMs'] = _ms(watch);
  out['memoryUpdateOneNoteMs'] = _average(5, () {
    final String path = paths[(n++ * 97) % paths.length];
    memory
      ..upsert(path, '${texts[path]!} more', size: 1, mtime: n, hash: 'h$n')
      ..prepare();
  });
  out['memoryQueries'] = <String, Object?>{
    for (final String query in _benchmarkQueries)
      query: <String, Object?>{
        'hits': memory.search(query, limit: 100000).length,
        'ms': _average(10, () => memory.search(query)),
      },
  };
  out['memoryBacklinksMs'] = _average(20, () => memory.backlinks(title));
  return out;
}
