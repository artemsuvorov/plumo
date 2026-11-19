import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import '../../notes/domain/entry_name.dart';
import '../../vaults/domain/name_key.dart';
import '../../vaults/domain/vault_path.dart';
import '../domain/indexed_note.dart';

/// The stored index cannot be used as it is: damaged, written by another
/// schema or derivation version, or not a database at all. Its files are
/// deleted and it is rebuilt from the notes (ADR-012, "Recovery").
final class IndexUnusable implements Exception {
  const IndexUnusable(this.reason);

  final String reason;

  @override
  String toString() => 'IndexUnusable: $reason';
}

/// Whether [error] means the database file itself is damaged, as opposed
/// to a passing problem such as a full disk or a busy lock.
bool isCorruption(Object error) =>
    error is SqliteException &&
    (error.resultCode == _sqliteCorrupt || error.resultCode == _sqliteNotADb);

const int _sqliteCorrupt = 11;
const int _sqliteNotADb = 26;

/// What reconciliation compares with the files: size, time, and hash.
typedef StoredFileState = ({int size, int modified, String hash});

/// One vault's index in a SQLite database (ADR-012). Synchronous: it is
/// used only by the indexer, in the index isolate, which owns the one
/// connection.
///
/// Every key column comes from [nameKey] and nothing else.
final class SqliteIndexStore {
  SqliteIndexStore._(this._db);

  static const int schemaVersion = 1;

  final Database _db;

  /// Opens or creates the index at [file]. Throws [IndexUnusable] when the
  /// file cannot serve as this version's index; the caller deletes it with
  /// [deleteFiles] and opens again.
  static SqliteIndexStore open(File file) {
    final Database db;
    try {
      db = sqlite3.open(file.path);
    } on SqliteException catch (error) {
      throw IndexUnusable('cannot open: ${error.message}');
    }
    try {
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA synchronous = NORMAL');
      db.execute('PRAGMA foreign_keys = ON');
      db.execute('PRAGMA busy_timeout = 2000');
      final int version =
          db.select('PRAGMA user_version').first.columnAt(0) as int;
      if (version == 0) {
        _create(db);
      } else if (version != schemaVersion) {
        throw IndexUnusable('schema version $version');
      }
      final String? derivation = _meta(db, 'derivation');
      if (derivation != '$indexDerivationVersion') {
        throw IndexUnusable('derivation version $derivation');
      }
    } on SqliteException catch (error) {
      db.close();
      throw IndexUnusable(error.message);
    } on IndexUnusable {
      db.close();
      rethrow;
    }
    return SqliteIndexStore._(db);
  }

  static void _create(Database db) {
    db.execute('''
      BEGIN;
      CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
      CREATE TABLE notes(
        id INTEGER PRIMARY KEY,
        path TEXT NOT NULL UNIQUE,
        path_key TEXT NOT NULL,
        title TEXT NOT NULL,
        title_key TEXT NOT NULL,
        size INTEGER NOT NULL,
        modified INTEGER NOT NULL,
        hash TEXT NOT NULL,
        readable INTEGER NOT NULL
      );
      CREATE INDEX notes_title_key ON notes(title_key);
      CREATE INDEX notes_path_key ON notes(path_key);
      CREATE TABLE headings(
        note INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        level INTEGER NOT NULL,
        text TEXT NOT NULL,
        key TEXT NOT NULL
      );
      CREATE INDEX headings_note ON headings(note);
      CREATE TABLE links(
        note INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        target TEXT NOT NULL,
        heading TEXT,
        label TEXT,
        target_key TEXT NOT NULL,
        start INTEGER,
        end INTEGER
      );
      CREATE INDEX links_note ON links(note);
      CREATE INDEX links_target_key ON links(target_key);
      CREATE VIRTUAL TABLE notes_fts USING fts5(
        title, body, tokenize = 'unicode61 remove_diacritics 2'
      );
      INSERT INTO meta VALUES ('derivation', '$indexDerivationVersion');
      INSERT INTO meta VALUES ('state', 'complete');
      PRAGMA user_version = $schemaVersion;
      COMMIT;
    ''');
  }

  static String? _meta(Database db, String key) {
    final ResultSet rows = db.select(
      'SELECT value FROM meta WHERE key = ?',
      <Object>[key],
    );
    return rows.isEmpty ? null : rows.first.columnAt(0) as String;
  }

  /// Deletes the index at [file] with SQLite's journal files.
  static void deleteFiles(File file) {
    for (final String suffix in <String>['', '-wal', '-shm', '-journal']) {
      final File part = File('${file.path}$suffix');
      if (part.existsSync()) {
        part.deleteSync();
      }
    }
  }

  void close() => _db.close();

  /// False while a rebuild has not finished, also after a crash in one.
  bool get complete => _meta(_db, 'state') == 'complete';

  /// Empties the index for a rebuild; [complete] stays false until
  /// [markComplete].
  void clear() {
    _transaction(() {
      _db.execute("UPDATE meta SET value = 'rebuilding' WHERE key = 'state'");
      _db.execute('DELETE FROM notes_fts');
      _db.execute('DELETE FROM links');
      _db.execute('DELETE FROM headings');
      _db.execute('DELETE FROM notes');
    });
  }

  void markComplete() =>
      _db.execute("UPDATE meta SET value = 'complete' WHERE key = 'state'");

  /// Stores [notes], replacing what was stored at their paths, in one
  /// transaction.
  void putAll(Iterable<IndexedNote> notes) {
    _transaction(() {
      for (final IndexedNote note in notes) {
        _remove(note.path);
        _insert(note);
      }
    });
  }

  /// Removes the note at [path], if stored.
  void remove(VaultPath path) => _transaction(() => _remove(path));

  /// Removes every note at or below [path] (a folder or a note).
  void removeWithin(VaultPath path) {
    _transaction(() {
      final String prefix = '$path/';
      final List<int> ids = <int>[
        for (final Row row in _db.select(
          'SELECT id FROM notes WHERE path = ? OR substr(path, 1, ?) = ?',
          <Object>[path.toString(), prefix.length, prefix],
        ))
          row.columnAt(0) as int,
      ];
      for (final int id in ids) {
        _removeId(id);
      }
    });
  }

  /// Records that the note at [path] has [size] and [modified] while its
  /// content is unchanged (the hash matched).
  void touch(VaultPath path, {required int size, required int modified}) {
    _db.execute(
      'UPDATE notes SET size = ?, modified = ? WHERE path = ?',
      <Object>[size, modified, path.toString()],
    );
  }

  void _remove(VaultPath path) {
    final ResultSet rows = _db.select(
      'SELECT id FROM notes WHERE path = ?',
      <Object>[path.toString()],
    );
    if (rows.isNotEmpty) {
      _removeId(rows.first.columnAt(0) as int);
    }
  }

  void _removeId(int id) {
    _db.execute('DELETE FROM notes_fts WHERE rowid = ?', <Object>[id]);
    _db.execute('DELETE FROM notes WHERE id = ?', <Object>[id]);
  }

  void _insert(IndexedNote note) {
    _db.execute(
      'INSERT INTO notes(path, path_key, title, title_key, size, modified, '
      'hash, readable) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      <Object>[
        note.path.toString(),
        note.pathKeys.join('/'),
        note.title,
        note.titleKey,
        note.size,
        note.modified,
        note.hash,
        if (note.readable) 1 else 0,
      ],
    );
    final int id = _db.lastInsertRowId;
    _db.execute(
      'INSERT INTO notes_fts(rowid, title, body) VALUES (?, ?, ?)',
      <Object>[id, note.title, note.text],
    );
    for (final (int i, IndexedHeading h) in note.headings.indexed) {
      _db.execute('INSERT INTO headings VALUES (?, ?, ?, ?, ?)', <Object>[
        id,
        i,
        h.level,
        h.text,
        h.key,
      ]);
    }
    for (final (int i, IndexedLink l) in note.links.indexed) {
      _db.execute(
        'INSERT INTO links VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        <Object?>[
          id,
          i,
          l.target,
          l.heading,
          l.label,
          l.targetKey,
          l.start,
          l.end,
        ],
      );
    }
  }

  void _transaction(void Function() body) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      body();
      _db.execute('COMMIT');
    } catch (_) {
      if (!_db.autocommit) {
        _db.execute('ROLLBACK');
      }
      rethrow;
    }
  }

  // --- Queries ---------------------------------------------------------------

  /// Every note's file state, for reconciliation.
  Map<VaultPath, StoredFileState> fileStates() => <VaultPath, StoredFileState>{
    for (final Row row in _db.select(
      'SELECT path, size, modified, hash FROM notes',
    ))
      VaultPath.parse(row.columnAt(0) as String): (
        size: row.columnAt(1) as int,
        modified: row.columnAt(2) as int,
        hash: row.columnAt(3) as String,
      ),
  };

  /// Every indexed note, ordered by path.
  List<VaultPath> notes() => <VaultPath>[
    for (final Row row in _db.select('SELECT path FROM notes ORDER BY path'))
      VaultPath.parse(row.columnAt(0) as String),
  ];

  /// The notes a wiki-link [target] can name, by ADR-011 section 4,
  /// through the stored keys: a path's whole key, else a unique suffix at
  /// segment boundaries; a bare target by title key. Empty for a target
  /// that names no note or is not a plain title or path. The result must
  /// equal `NoteLinkResolver`'s candidates; a test holds the two together.
  List<VaultPath> candidates(String target) {
    final String t = target.trim();
    if (t.isEmpty || t.contains(r'\')) {
      return const <VaultPath>[];
    }
    List<VaultPath> paths(ResultSet rows) => <VaultPath>[
      for (final Row row in rows) VaultPath.parse(row.columnAt(0) as String),
    ]..sort((VaultPath a, VaultPath b) => '$a'.compareTo('$b'));
    if (!t.contains('/')) {
      return paths(
        _db.select('SELECT path FROM notes WHERE title_key = ?', <Object>[
          nameKey(_withoutExtension(t)),
        ]),
      );
    }
    final List<String> segments = (t.startsWith('/') ? t.substring(1) : t)
        .split('/')
        .map((String s) => s.trim())
        .toList();
    final String stem = _withoutExtension(segments.last).trim();
    if (stem.isEmpty ||
        segments.any((String s) => s.isEmpty || s == '.' || s == '..')) {
      return const <VaultPath>[];
    }
    final String key = <String>[
      for (final String s in segments.take(segments.length - 1)) nameKey(s),
      nameKey('$stem$noteExtension'),
    ].join('/');
    final List<VaultPath> exact = paths(
      _db.select('SELECT path FROM notes WHERE path_key = ?', <Object>[key]),
    );
    if (exact.isNotEmpty) {
      return exact;
    }
    final String suffix = '/$key';
    return paths(
      _db.select(
        'SELECT path FROM notes WHERE length(path_key) > ? '
        'AND substr(path_key, -?) = ?',
        <Object>[suffix.length, suffix.length, suffix],
      ),
    );
  }

  /// Notes matching every word of [query] as a prefix, best first: title
  /// hits weigh ten times body hits, ties by path. Deliberately basic
  /// until M4 slice 5.
  List<VaultPath> search(String query, {int limit = 50}) {
    final List<String> words = query
        .split(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true))
        .where((String w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) {
      return const <VaultPath>[];
    }
    final String match = words
        .map((String w) => '"${w.replaceAll('"', '""')}"*')
        .join(' ');
    return <VaultPath>[
      for (final Row row in _db.select(
        'SELECT n.path FROM notes_fts f JOIN notes n ON n.id = f.rowid '
        'WHERE notes_fts MATCH ? '
        'ORDER BY bm25(notes_fts, 10.0, 1.0), n.path LIMIT ?',
        <Object>[match, limit],
      ))
        VaultPath.parse(row.columnAt(0) as String),
    ];
  }

  /// Every stored fact in a canonical order, without row ids: two indexes
  /// of the same notes give the same text, however they were built.
  String dump() {
    final StringBuffer out = StringBuffer();
    for (final Row r in _db.select(
      'SELECT n.path, n.path_key, n.title, n.title_key, n.size, n.modified, '
      'n.hash, n.readable, f.title, f.body FROM notes n '
      'JOIN notes_fts f ON f.rowid = n.id ORDER BY n.path',
    )) {
      out.writeln(<Object?>[for (int i = 0; i < 10; i++) r.columnAt(i)]);
    }
    for (final Row r in _db.select(
      'SELECT n.path, h.position, h.level, h.text, h.key FROM headings h '
      'JOIN notes n ON n.id = h.note ORDER BY n.path, h.position',
    )) {
      out.writeln(<Object?>['h', for (int i = 0; i < 5; i++) r.columnAt(i)]);
    }
    for (final Row r in _db.select(
      'SELECT n.path, l.position, l.target, l.heading, l.label, l.target_key, '
      'l.start, l.end FROM links l JOIN notes n ON n.id = l.note '
      'ORDER BY n.path, l.position',
    )) {
      out.writeln(<Object?>['l', for (int i = 0; i < 8; i++) r.columnAt(i)]);
    }
    final int orphans =
        _db
                .select(
                  'SELECT count(*) FROM notes_fts '
                  'WHERE rowid NOT IN (SELECT id FROM notes)',
                )
                .first
                .columnAt(0)
            as int;
    out.writeln('orphan text rows: $orphans');
    return out.toString();
  }

  /// SQLite's own checks of the database and the full-text table. Returns
  /// what they found, or null when both pass.
  String? integrityProblem() {
    final String quick =
        _db.select('PRAGMA quick_check').first.columnAt(0) as String;
    if (quick != 'ok') {
      return 'quick_check: $quick';
    }
    try {
      _db.execute(
        "INSERT INTO notes_fts(notes_fts) VALUES ('integrity-check')",
      );
    } on SqliteException catch (error) {
      return 'full-text check: ${error.message}';
    }
    return null;
  }

  static String _withoutExtension(String name) =>
      nameKey(name).endsWith(noteExtension)
      ? name.substring(0, name.length - noteExtension.length)
      : name;
}
