import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'corpus.dart';

/// Candidate A: a per-vault SQLite database with an FTS5 table.
///
/// Notes, link targets, and the full-text table live in one file. The
/// schema version is `PRAGMA user_version`; any other version is rebuilt.
final class SqliteIndex {
  SqliteIndex._(this.file, this.db);

  static const int schemaVersion = 1;

  final File file;
  final Database db;

  /// Opens or creates the index at [file]. Throws [SqliteException] when the
  /// file is not a usable database, and [StateError] when its schema
  /// version is not [schemaVersion]; callers delete and rebuild.
  static SqliteIndex open(File file) {
    final Database db = sqlite3.open(file.path);
    try {
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA synchronous = NORMAL');
      db.execute('PRAGMA foreign_keys = ON');
      final int version =
          db.select('PRAGMA user_version').first.columnAt(0) as int;
      if (version == 0) {
        _create(db);
      } else if (version != schemaVersion) {
        throw StateError('Index schema $version, expected $schemaVersion');
      }
    } catch (_) {
      db.close();
      rethrow;
    }
    return SqliteIndex._(file, db);
  }

  static void _create(Database db) {
    db.execute('''
      BEGIN;
      CREATE TABLE notes(
        id INTEGER PRIMARY KEY,
        path TEXT NOT NULL UNIQUE,
        title TEXT NOT NULL,
        title_key TEXT NOT NULL,
        size INTEGER NOT NULL,
        mtime INTEGER NOT NULL,
        hash TEXT NOT NULL
      );
      CREATE INDEX notes_title_key ON notes(title_key);
      CREATE TABLE links(
        source INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
        target_key TEXT NOT NULL
      );
      CREATE INDEX links_target_key ON links(target_key);
      CREATE INDEX links_source ON links(source);
      CREATE VIRTUAL TABLE notes_fts USING fts5(
        title, body, tokenize = 'unicode61 remove_diacritics 2'
      );
      PRAGMA user_version = $schemaVersion;
      COMMIT;
    ''');
  }

  /// Deletes the index files, including SQLite's write-ahead log.
  static void deleteFiles(File file) {
    for (final String suffix in <String>['', '-wal', '-shm', '-journal']) {
      final File f = File('${file.path}$suffix');
      if (f.existsSync()) {
        f.deleteSync();
      }
    }
  }

  void close() => db.close();

  void transaction(void Function() body) {
    db.execute('BEGIN');
    try {
      body();
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// Inserts or replaces the note at [path].
  void upsert(
    String path,
    String text, {
    required int size,
    required int mtime,
    required String hash,
  }) {
    delete(path);
    final String title = CorpusNote(path, '').title;
    db.execute(
      'INSERT INTO notes(path, title, title_key, size, mtime, hash) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      <Object>[path, title, title.toLowerCase(), size, mtime, hash],
    );
    final int id = db.lastInsertRowId;
    db.execute(
      'INSERT INTO notes_fts(rowid, title, body) VALUES (?, ?, ?)',
      <Object>[id, title, text],
    );
    final PreparedStatement link = db.prepare(
      'INSERT INTO links(source, target_key) VALUES (?, ?)',
    );
    for (final String target in linkTargets(text)) {
      link.execute(<Object>[id, target]);
    }
    link.close();
  }

  void delete(String path) {
    final ResultSet row = db.select(
      'SELECT id FROM notes WHERE path = ?',
      <Object>[path],
    );
    if (row.isEmpty) {
      return;
    }
    final int id = row.first.columnAt(0) as int;
    db.execute('DELETE FROM notes_fts WHERE rowid = ?', <Object>[id]);
    db.execute('DELETE FROM notes WHERE id = ?', <Object>[id]);
  }

  /// Paths of notes matching every word of [query] (as a prefix), best
  /// first: title hits weigh ten times body hits.
  List<String> search(String query, {int limit = 50}) {
    final String match = ftsQuery(query);
    if (match.isEmpty) {
      return const <String>[];
    }
    return <String>[
      for (final Row row in db.select(
        'SELECT n.path FROM notes_fts f JOIN notes n ON n.id = f.rowid '
        'WHERE notes_fts MATCH ? ORDER BY bm25(notes_fts, 10.0, 1.0), n.path LIMIT ?',
        <Object>[match, limit],
      ))
        row.columnAt(0) as String,
    ];
  }

  /// Like [search], with a snippet of the body around the first hit.
  List<(String, String)> searchWithSnippets(String query, {int limit = 50}) {
    final String match = ftsQuery(query);
    return <(String, String)>[
      for (final Row row in db.select(
        "SELECT n.path, snippet(notes_fts, 1, '[', ']', '…', 12) "
        'FROM notes_fts f JOIN notes n ON n.id = f.rowid '
        'WHERE notes_fts MATCH ? ORDER BY bm25(notes_fts, 10.0, 1.0), n.path LIMIT ?',
        <Object>[match, limit],
      ))
        (row.columnAt(0) as String, row.columnAt(1) as String),
    ];
  }

  /// Paths of notes linking to a note titled [title] (ignoring case).
  List<String> backlinks(String title) => <String>[
    for (final Row row in db.select(
      'SELECT DISTINCT n.path FROM links l JOIN notes n ON n.id = l.source '
      'WHERE l.target_key = ? ORDER BY n.path',
      <Object>[title.toLowerCase()],
    ))
      row.columnAt(0) as String,
  ];

  /// What reconciliation compares against the files: path → (size, mtime,
  /// hash).
  Map<String, (int, int, String)> fileStates() => <String, (int, int, String)>{
    for (final Row row in db.select(
      'SELECT path, size, mtime, hash FROM notes',
    ))
      row.columnAt(0) as String: (
        row.columnAt(1) as int,
        row.columnAt(2) as int,
        row.columnAt(3) as String,
      ),
  };

  /// A canonical dump of the derived data, for comparing two indexes.
  String dump() {
    final StringBuffer out = StringBuffer();
    for (final Row row in db.select(
      'SELECT n.path, n.title, n.hash, f.body FROM notes n '
      'JOIN notes_fts f ON f.rowid = n.id ORDER BY n.path',
    )) {
      out.writeln(
        '${row.columnAt(0)}|${row.columnAt(1)}|${row.columnAt(2)}|${(row.columnAt(3) as String).length}',
      );
    }
    for (final Row row in db.select(
      'SELECT n.path, l.target_key FROM links l JOIN notes n ON n.id = l.source '
      'ORDER BY n.path, l.target_key',
    )) {
      out.writeln('${row.columnAt(0)}->${row.columnAt(1)}');
    }
    return out.toString();
  }

  /// SQLite's own checks: the database structure and the FTS5 index.
  /// Returns null when both are fine, otherwise what they reported.
  String? integrityProblem() {
    final String quick =
        db.select('PRAGMA quick_check').first.columnAt(0) as String;
    if (quick != 'ok') {
      return 'quick_check: $quick';
    }
    db.execute("INSERT INTO notes_fts(notes_fts) VALUES ('integrity-check')");
    return null;
  }
}

/// Turns user input into an FTS5 query: every word must match as a prefix.
/// Words are quoted, so FTS5 operators typed by the user are plain text.
String ftsQuery(String input) {
  final List<String> words = input
      .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))
      .where((String w) => w.isNotEmpty)
      .toList();
  return words.map((String w) => '"${w.replaceAll('"', '""')}"*').join(' ');
}
