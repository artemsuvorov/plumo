import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import '../../notes/domain/entry_name.dart';
import '../../vaults/domain/name_key.dart';
import '../../vaults/domain/vault_path.dart';
import '../application/index_store.dart';
import '../domain/indexed_note.dart';
import '../domain/search_hit.dart';
import '../domain/tag_summary.dart';

/// Whether [error] means the database file itself is damaged, as opposed
/// to a passing problem such as a full disk or a busy lock.
bool isCorruption(Object error) =>
    error is SqliteException &&
    (error.resultCode == _sqliteCorrupt || error.resultCode == _sqliteNotADb);

const int _sqliteCorrupt = 11;
const int _sqliteNotADb = 26;

/// One vault's index in a SQLite database (ADR-012). Synchronous: it is
/// used only by the indexer, in the index isolate, which owns the one
/// connection.
///
/// Every key column comes from [nameKey] and nothing else.
final class SqliteIndexStore implements IndexStore {
  SqliteIndexStore._(this._db);

  /// 3: tags (ADR-019).
  static const int schemaVersion = 4;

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
        stem_key TEXT NOT NULL,
        title TEXT NOT NULL,
        title_key TEXT NOT NULL,
        size INTEGER NOT NULL,
        modified INTEGER NOT NULL,
        hash TEXT NOT NULL,
        readable INTEGER NOT NULL
      );
      CREATE INDEX notes_title_key ON notes(title_key);
      CREATE INDEX notes_path_key ON notes(path_key);
      CREATE INDEX notes_stem_key ON notes(stem_key);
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
        target_kind TEXT NOT NULL,
        target_key TEXT NOT NULL,
        start INTEGER,
        end INTEGER,
        context TEXT NOT NULL,
        context_start INTEGER NOT NULL,
        context_end INTEGER NOT NULL
      );
      CREATE INDEX links_note ON links(note);
      CREATE INDEX links_target ON links(target_kind, target_key);
      CREATE TABLE tags(
        note INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        name TEXT NOT NULL,
        key TEXT NOT NULL,
        inline INTEGER NOT NULL,
        start INTEGER,
        end INTEGER
      );
      CREATE INDEX tags_note ON tags(note);
      CREATE INDEX tags_key ON tags(key);
      CREATE TABLE conflict_copies(path TEXT PRIMARY KEY);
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

  /// Closes the database as one complete file: the write-ahead log is
  /// checkpointed into it and truncated first, so a copy of the folder,
  /// as a data-root move makes, holds the whole index (ADR-016).
  @override
  void close() {
    try {
      _db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    } on SqliteException {
      // Closing still checkpoints what it can; the index is rebuildable.
    }
    _db.close();
  }

  /// False while a rebuild has not finished, also after a crash in one.
  @override
  bool get complete => _meta(_db, 'state') == 'complete';

  /// Empties the index for a rebuild; [complete] stays false until
  /// [markComplete].
  @override
  void clear() {
    _transaction(() {
      _db.execute("UPDATE meta SET value = 'rebuilding' WHERE key = 'state'");
      _db.execute('DELETE FROM notes_fts');
      _db.execute('DELETE FROM links');
      _db.execute('DELETE FROM headings');
      _db.execute('DELETE FROM notes');
      _db.execute('DELETE FROM conflict_copies');
    });
  }

  @override
  void markComplete() =>
      _db.execute("UPDATE meta SET value = 'complete' WHERE key = 'state'");

  /// Stores [notes], replacing what was stored at their paths, in one
  /// transaction.
  @override
  void putAll(Iterable<IndexedNote> notes) {
    _transaction(() {
      for (final IndexedNote note in notes) {
        _remove(note.path);
        _insert(note);
      }
    });
  }

  /// Removes the note at [path], if stored.
  @override
  void remove(VaultPath path) => _transaction(() => _remove(path));

  /// Removes every note at or below [path] (a folder or a note).
  @override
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
  @override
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
      'INSERT INTO notes(path, path_key, stem_key, title, title_key, size, '
      'modified, hash, readable) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      <Object>[
        note.path.toString(),
        note.pathKeys.join('/'),
        note.stemKey,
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
      // In NFC, as queries are: the tokenizer splits words at combining
      // marks, so a decomposed letter would otherwise not match (and й
      // written as и plus a breve would read as и).
      <Object>[id, canonicalText(note.title), canonicalText(note.text)],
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
        'INSERT INTO links VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        <Object?>[
          id,
          i,
          l.target,
          l.heading,
          l.label,
          l.targetKind.name,
          l.targetKey,
          l.start,
          l.end,
          l.context,
          l.contextStart,
          l.contextEnd,
        ],
      );
    }
    _insertTags(id, note);
  }

  void _insertTags(int id, IndexedNote note) {
    for (final (int i, IndexedTag t) in note.tags.indexed) {
      _db.execute('INSERT INTO tags VALUES (?, ?, ?, ?, ?, ?, ?)', <Object?>[
        id,
        i,
        t.name,
        t.key,
        if (t.inline) 1 else 0,
        t.start,
        t.end,
      ]);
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
  @override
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
  @override
  List<VaultPath> notes() => <VaultPath>[
    for (final Row row in _db.select(
      'SELECT path FROM notes WHERE $_notACopy ORDER BY path',
    ))
      VaultPath.parse(row.columnAt(0) as String),
  ];

  /// Conflict copies are left out of every list a link or a suggestion
  /// draws from (ADR-018, section 6).
  static const String _notACopy =
      'path NOT IN (SELECT path FROM conflict_copies)';

  @override
  void replaceConflictCopies(Set<VaultPath> copies) {
    _db.execute('BEGIN');
    try {
      _db.execute('DELETE FROM conflict_copies');
      final PreparedStatement insert = _db.prepare(
        'INSERT INTO conflict_copies(path) VALUES (?)',
      );
      try {
        for (final VaultPath p in copies) {
          insert.execute(<Object>['$p']);
        }
      } finally {
        insert.close();
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  @override
  Set<VaultPath> conflictCopies() => <VaultPath>{
    for (final Row row in _db.select('SELECT path FROM conflict_copies'))
      VaultPath.parse(row.columnAt(0) as String),
  };

  /// The notes a wiki-link [target] can name, by ADR-011 section 4,
  /// through the stored keys: a path's whole key, else a unique suffix at
  /// segment boundaries; a bare target by title key. Empty for a target
  /// that names no note or is not a plain title or path. The result must
  /// equal `NoteLinkResolver`'s candidates; a test holds the two together.
  @override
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
        _db.select(
          'SELECT path FROM notes WHERE title_key = ? AND $_notACopy',
          <Object>[nameKey(_withoutExtension(t))],
        ),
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
      _db.select(
        'SELECT path FROM notes WHERE path_key = ? AND $_notACopy',
        <Object>[key],
      ),
    );
    if (exact.isNotEmpty) {
      return exact;
    }
    final String suffix = '/$key';
    return paths(
      _db.select(
        'SELECT path FROM notes WHERE length(path_key) > ? '
        'AND substr(path_key, -?) = ? AND $_notACopy',
        <Object>[suffix.length, suffix.length, suffix],
      ),
    );
  }

  @override
  List<StoredLink> linksThatMayName(VaultPath note) => <StoredLink>[
    for (final Row r in _db.select(
      // By key only: which of these really lead to the note is decided by
      // the full lookup rules (candidates), as for any link.
      'SELECT s.path, l.position, l.target, l.heading, l.label, l.start, '
      'l.end, l.context, l.context_start, l.context_end '
      'FROM notes t JOIN links l JOIN notes s ON s.id = l.note '
      'WHERE t.path = ? AND ('
      "(l.target_kind = 'title' AND l.target_key = t.title_key) OR "
      "(l.target_kind = 'path' AND (l.target_key = t.stem_key OR "
      '(length(t.stem_key) > length(l.target_key) AND '
      "substr(t.stem_key, -length(l.target_key) - 1) = '/' || l.target_key)))"
      ') AND s.path NOT IN (SELECT path FROM conflict_copies) '
      'ORDER BY s.path, l.position',
      <Object>[note.toString()],
    ))
      (
        source: VaultPath.parse(r.columnAt(0) as String),
        position: r.columnAt(1) as int,
        target: r.columnAt(2) as String,
        heading: r.columnAt(3) as String?,
        label: r.columnAt(4) as String?,
        start: r.columnAt(5) as int?,
        end: r.columnAt(6) as int?,
        context: r.columnAt(7) as String,
        contextStart: r.columnAt(8) as int,
        contextEnd: r.columnAt(9) as int,
      ),
  ];

  /// Notes that contain every word of [query] as a word or the start of
  /// one, in the title or the text, ignoring case and Unicode form (ADR-012,
  /// "Search semantics"). Notes whose title alone contains every word come
  /// first; within each group, by relevance (title hits weigh ten times
  /// text hits), then by path, so equal indexes give equal results.
  @override
  List<SearchHit> search(String query, {int limit = 100}) {
    final List<String> words = searchTerms(query);
    if (words.isEmpty) {
      return const <SearchHit>[];
    }
    // Every word quoted, so nothing typed is read as search syntax.
    final String terms = words
        .map((String w) => '"${w.replaceAll('"', '""')}"*')
        .join(' ');
    return <SearchHit>[
      for (final Row row in _db.select(
        'SELECT n.path, '
        '  f.rowid IN (SELECT rowid FROM notes_fts WHERE notes_fts MATCH ?) '
        '    AS in_title, '
        "  snippet(notes_fts, 1, char(2), char(3), '…', 10), "
        '  n.path IN (SELECT path FROM conflict_copies) AS is_copy '
        'FROM notes_fts f JOIN notes n ON n.id = f.rowid '
        'WHERE notes_fts MATCH ? '
        // Copies are found, marked, and grouped after the other notes
        // (ADR-018, section 6).
        'ORDER BY is_copy, in_title DESC, bm25(notes_fts, 10.0, 1.0), '
        'n.path '
        'LIMIT ?',
        <Object>['title : ($terms)', terms, limit],
      ))
        _hit(
          VaultPath.parse(row.columnAt(0) as String),
          inTitle: row.columnAt(1) == 1,
          marked: row.columnAt(2) as String? ?? '',
          conflictCopy: row.columnAt(3) == 1,
        ),
    ];
  }

  /// A hit with its snippet on one line and the marked matches as ranges.
  static SearchHit _hit(
    VaultPath note, {
    required bool inTitle,
    required String marked,
    bool conflictCopy = false,
  }) {
    final StringBuffer text = StringBuffer();
    final List<(int, int)> matched = <(int, int)>[];
    int? start;
    bool space = false;
    for (final int unit in marked.codeUnits) {
      if (unit == 2) {
        // A space before a match belongs before it, not inside it.
        if (space) {
          text.write(' ');
          space = false;
        }
        start = text.length;
      } else if (unit == 3) {
        if (start != null) {
          matched.add((start, text.length));
        }
        start = null;
      } else if (unit == 0x0A || unit == 0x0D || unit == 0x09 || unit == 0x20) {
        space = text.isNotEmpty;
      } else {
        if (space) {
          text.write(' ');
          space = false;
        }
        text.writeCharCode(unit);
      }
    }
    return SearchHit(
      note: note,
      inTitle: inTitle,
      snippet: text.toString(),
      matched: matched,
      conflictCopy: conflictCopy,
    );
  }

  /// Every tag of the vault by key, labeled with the spelling of its first
  /// occurrence (notes by path, then source order), with how many notes
  /// [notesWithTag] gives for it (ADR-019, sections 7 and 10).
  @override
  List<TagSummary> tags() => <TagSummary>[
    for (final Row row in _db.select(
      'WITH firsts AS ('
      '  SELECT t.key, t.name, row_number() OVER ('
      '    PARTITION BY t.key ORDER BY n.path, t.position) AS rank '
      '  FROM tags t JOIN notes n ON n.id = t.note) '
      'SELECT f.key, f.name, ('
      '  SELECT count(DISTINCT t.note) FROM tags t '
      "  WHERE t.key = f.key OR substr(t.key, 1, length(f.key) + 1) = f.key || '/'"
      ') FROM firsts f WHERE f.rank = 1 ORDER BY f.key',
    ))
      TagSummary(
        key: row.columnAt(0) as String,
        label: row.columnAt(1) as String,
        noteCount: row.columnAt(2) as int,
      ),
  ];

  /// The notes with the tag [key] or a tag nested below it, by path.
  /// Nesting matches whole levels: `proj` does not find `project`.
  @override
  List<VaultPath> notesWithTag(String key) => <VaultPath>[
    // SQLite's length() counts characters, not UTF-16 units, so the
    // prefix length is computed there, from the same value.
    for (final Row row in _db.select(
      'SELECT DISTINCT n.path FROM tags t JOIN notes n ON n.id = t.note '
      "WHERE t.key = ?1 OR substr(t.key, 1, length(?1) + 1) = ?1 || '/' "
      'ORDER BY n.path',
      <Object>[key],
    ))
      VaultPath.parse(row.columnAt(0) as String),
  ];

  /// Every stored fact in a canonical order, without row ids: two indexes
  /// of the same notes give the same text, however they were built.
  @override
  String dump() {
    final StringBuffer out = StringBuffer();
    for (final Row r in _db.select(
      'SELECT n.path, n.path_key, n.stem_key, n.title, n.title_key, n.size, '
      'n.modified, n.hash, n.readable, f.title, f.body FROM notes n '
      'JOIN notes_fts f ON f.rowid = n.id ORDER BY n.path',
    )) {
      out.writeln(<Object?>[for (int i = 0; i < 11; i++) r.columnAt(i)]);
    }
    for (final Row r in _db.select(
      'SELECT n.path, h.position, h.level, h.text, h.key FROM headings h '
      'JOIN notes n ON n.id = h.note ORDER BY n.path, h.position',
    )) {
      out.writeln(<Object?>['h', for (int i = 0; i < 5; i++) r.columnAt(i)]);
    }
    for (final Row r in _db.select(
      'SELECT n.path, l.position, l.target, l.heading, l.label, '
      'l.target_kind, l.target_key, l.start, l.end, l.context, '
      'l.context_start, l.context_end FROM links l '
      'JOIN notes n ON n.id = l.note ORDER BY n.path, l.position',
    )) {
      out.writeln(<Object?>['l', for (int i = 0; i < 12; i++) r.columnAt(i)]);
    }
    for (final Row r in _db.select(
      'SELECT n.path, t.position, t.name, t.key, t.inline, t.start, t.end '
      'FROM tags t JOIN notes n ON n.id = t.note ORDER BY n.path, t.position',
    )) {
      out.writeln(<Object?>['t', for (int i = 0; i < 7; i++) r.columnAt(i)]);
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
  @override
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
