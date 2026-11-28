import 'dart:async';

import '../../../core/serial_task_queue.dart';
import '../../sync/application/conflict_state.dart';
import '../../vaults/domain/name_key.dart';
import '../../vaults/domain/vault_change.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../../vaults/domain/visible_entries.dart';
import '../domain/backlink.dart';
import '../domain/indexed_note.dart';
import '../domain/search_hit.dart';
import '../domain/tag_summary.dart';
import 'derive_indexed_note.dart';
import 'index_store.dart';

/// A persistent "the index may be stale" marker that survives a crash, so
/// the next open reconciles fully (ADR-012). Best effort: [set] and [clear]
/// never throw.
abstract interface class IndexDirtyFlag {
  bool get isSet;
  void set();
  void clear();
}

/// A dirty flag in memory only, for tests.
final class MemoryDirtyFlag implements IndexDirtyFlag {
  @override
  bool isSet = false;

  @override
  void set() => isSet = true;

  @override
  void clear() => isSet = false;
}

/// How long the index's own operations took, each measured on its own
/// (ADR-012, "Timings reported separately"). Null until it has run.
final class IndexTimings {
  /// Opening the database and reading every note's file state.
  Duration? reopen;

  /// Listing and stat-ing every note and indexing what differs.
  Duration? quickReconcile;

  /// Reading and hashing every note.
  Duration? fullReconcile;

  /// SQLite's `quick_check` plus the full-text check.
  Duration? integrityCheck;

  /// Emptying the index and indexing every note.
  Duration? rebuild;

  /// Notes in the index after the last of these.
  int notes = 0;

  /// Times the index was found damaged or outdated and rebuilt.
  int recoveries = 0;

  /// Index updates that failed and marked the index dirty.
  int failures = 0;

  Map<String, Object?> toJson() => <String, Object?>{
    'reopenMs': _ms(reopen),
    'quickReconcileMs': _ms(quickReconcile),
    'fullReconcileMs': _ms(fullReconcile),
    'integrityCheckMs': _ms(integrityCheck),
    'rebuildMs': _ms(rebuild),
    'notes': notes,
    'recoveries': recoveries,
    'failures': failures,
  };

  @override
  String toString() => toJson().toString();
}

double? _ms(Duration? d) => d == null ? null : d.inMicroseconds / 1000;

/// Keeps one vault's index in step with its notes (ADR-012). Pure Dart: it
/// runs in the index isolate in the app and directly in tests.
///
/// Every operation that changes the index (opening, applying a change
/// event, reconciling, rebuilding, checking integrity) runs through one
/// serial queue, so they never interleave. A change event is applied by
/// reading the affected files as they are now, never by trusting what
/// changed: applying one is idempotent, and an event that arrives during a
/// rebuild is applied after it and corrects whatever the rebuild read
/// before the change. Queries do not wait in the queue.
///
/// Nothing here can fail a note write: events are delivered after the
/// write, and any failure marks the index dirty for a full reconciliation
/// instead of being passed on.
final class VaultIndexer {
  VaultIndexer({
    required this._storage,
    required this._openStore,
    required this._deleteStore,
    bool Function(Object error)? isCorruption,
    IndexDirtyFlag? dirtyFlag,
    this.retryDelay = const Duration(seconds: 2),
    this.batchSize = 100,
  }) : _isCorruption = isCorruption ?? _never,
       _dirty = dirtyFlag ?? MemoryDirtyFlag();

  final VaultStorage _storage;
  final IndexStore Function() _openStore;
  final void Function() _deleteStore;

  /// Whether a store failure means the stored index is damaged (it is
  /// then rebuilt) rather than a passing problem (it is then dirty).
  final bool Function(Object error) _isCorruption;
  final IndexDirtyFlag _dirty;

  static bool _never(Object error) => false;

  /// How long to wait before reconciling after a failed update.
  final Duration retryDelay;

  /// Notes written to the store in one transaction during a rebuild or a
  /// reconciliation.
  final int batchSize;

  final SerialTaskQueue _queue = SerialTaskQueue();
  final StreamController<bool> _busy = StreamController<bool>.broadcast();
  IndexStore? _store;
  int _pending = 0;
  Timer? _retry;
  bool _closed = false;

  /// Opened and brought up to date at least once.
  bool _ready = false;

  /// Emptied and being filled again: its answers would be partial.
  bool _rebuilding = false;

  final IndexTimings timings = IndexTimings();

  /// Whether the index may be stale until the next reconciliation.
  bool get dirty => _dirty.isSet;

  /// Whether work is queued or running; [busyChanges] reports changes.
  bool get busy => _pending > 0;
  Stream<bool> get busyChanges => _busy.stream;

  /// Opens the index and brings it up to date: a rebuild for a new,
  /// damaged, outdated, or interrupted index; a full reconciliation for a
  /// dirty one; otherwise a quick reconciliation now, and a full one and an
  /// integrity check queued after it. Completes when the index is usable.
  Future<void> open() => _run(_open);

  /// Applies [change], made by the app, when its turn comes. Never throws.
  void notify(VaultChange change) {
    unawaited(_run(() => _apply(change)));
  }

  /// Compares the index with the files: by size and time only, or with
  /// [full] by reading and hashing every note.
  Future<void> reconcile({required bool full}) =>
      _run(() => _reconcile(full: full));

  /// Empties the index and indexes every note again.
  Future<void> rebuild() => _run(_rebuild);

  /// Completes when everything queued so far has run.
  Future<void> idle() => _queue.run(() async {});

  // --- Queries (not queued) ---------------------------------------------------

  /// Whether answers can be trusted: the index was brought up to date and
  /// is not being rebuilt or dirty. Otherwise queries return null and the
  /// app walks the folders instead; a partial list would make existing
  /// notes look missing.
  bool get trustworthy => _ready && !_rebuilding && !_dirty.isSet;

  /// The indexed notes, or null when the index cannot answer now.
  List<VaultPath>? notes() => _query((IndexStore s) => s.notes());

  List<VaultPath>? candidates(String target) =>
      _query((IndexStore s) => s.candidates(target));

  /// The links that lead to [note], by source path and position, or null
  /// when the index cannot answer now. A link that may mean several notes
  /// is included, marked with the others (ADR-011, section 7). Links to
  /// a heading of the same note (`[[#Heading]]`) are navigation within a
  /// note and are not backlinks.
  List<Backlink>? backlinks(VaultPath note) => _query((IndexStore store) {
    final Map<String, List<VaultPath>> named = <String, List<VaultPath>>{};
    return <Backlink>[
      for (final StoredLink link in store.linksThatMayName(note))
        if ((named[link.target] ??= store.candidates(link.target))
            case final List<VaultPath> candidates
            when candidates.contains(note))
          Backlink(
            source: link.source,
            position: link.position,
            heading: link.heading,
            label: link.label,
            start: link.start,
            end: link.end,
            context: link.context,
            contextStart: link.contextStart,
            contextEnd: link.contextEnd,
            alsoMeans: <VaultPath>[
              for (final VaultPath c in candidates)
                if (c != note) c,
            ],
          ),
    ];
  });

  /// Full-text search (see `SqliteIndexStore.search`), or null when the
  /// index cannot answer now. Never answered by scanning the files.
  List<SearchHit>? search(String query) =>
      _query((IndexStore s) => s.search(query));

  /// The vault's tags (ADR-019, section 10), or null when the index cannot
  /// answer now.
  List<TagSummary>? tags() => _query((IndexStore s) => s.tags());

  /// The notes with [tag] or a tag nested below it, matched by `nameKey`,
  /// or null when the index cannot answer now.
  List<VaultPath>? notesWithTag(String tag) =>
      _query((IndexStore s) => s.notesWithTag(nameKey(tag)));

  /// For tests: the stored index in canonical form, whatever its state.
  String? dump() => _store?.dump();

  T? _query<T>(T Function(IndexStore store) query) {
    final IndexStore? store = _store;
    if (store == null || !trustworthy) {
      return null;
    }
    try {
      return query(store);
    } catch (error) {
      _failed(error);
      return null;
    }
  }

  Future<void> close() async {
    _closed = true;
    _retry?.cancel();
    await idle();
    _store?.close();
    _store = null;
    await _busy.close();
  }

  // --- Running ----------------------------------------------------------------

  /// Runs [operation] in the queue. A failure is never passed on: it marks
  /// the index dirty (or rebuilds a damaged one) instead.
  Future<void> _run(Future<void> Function() operation) {
    _setPending(_pending + 1);
    return _queue.run(() async {
      try {
        if (!_closed) {
          await operation();
        }
      } catch (error) {
        await _recoverFrom(error);
      } finally {
        _setPending(_pending - 1);
      }
    });
  }

  void _setPending(int value) {
    final bool was = busy;
    _pending = value;
    if (was != busy && !_busy.isClosed) {
      _busy.add(busy);
    }
  }

  /// Called with a failure outside the queue (a query): handled in it.
  void _failed(Object error) {
    unawaited(_run(() => _recoverFrom(error)));
  }

  Future<void> _recoverFrom(Object error) async {
    if (error is IndexUnusable || _isCorruption(error)) {
      await _recreate();
      return;
    }
    timings.failures++;
    _dirty.set();
    _retry?.cancel();
    if (!_closed) {
      _retry = Timer(retryDelay, () {
        unawaited(_run(() => _reconcile(full: true)));
      });
    }
  }

  /// Deletes the stored index and builds it again from the notes.
  Future<void> _recreate() async {
    timings.recoveries++;
    try {
      _store?.close();
    } catch (_) {
      // Closing a damaged database may fail; it is deleted next anyway.
    }
    _store = null;
    _deleteStore();
    _store = _openStore();
    await _rebuild();
  }

  // --- Operations -------------------------------------------------------------

  Future<void> _open() async {
    final Stopwatch watch = Stopwatch()..start();
    bool fresh = false;
    try {
      _store = _openStore();
      // Reading every file state is part of what reopening costs.
      _store!.fileStates();
    } catch (error) {
      if (error is! IndexUnusable && !_isCorruption(error)) {
        rethrow;
      }
      timings.recoveries++;
      try {
        _store?.close();
      } catch (_) {}
      _deleteStore();
      _store = _openStore();
      fresh = true;
    }
    timings.reopen = watch.elapsed;
    final IndexStore store = _store!;
    if (fresh || !store.complete || store.notes().isEmpty) {
      await _rebuild();
      _ready = true;
      return;
    }
    if (_dirty.isSet) {
      await _reconcile(full: true);
      _ready = true;
      return;
    }
    await _reconcile(full: false);
    _ready = true;
    // Timestamps are hints, not proof: read and hash every note too, then
    // let SQLite check itself.
    unawaited(_run(() => _reconcile(full: true)));
    unawaited(_run(_checkIntegrity));
  }

  Future<void> _apply(VaultChange change) async {
    final IndexStore store = _store!;
    if (_touchesConflicts(change)) {
      await _refreshConflictCopies();
    }
    switch (change) {
      case FileWritten(:final VaultPath path):
        if (isIndexedNotePath(path)) {
          await _reindex(<VaultPath>[path]);
        }
      case FolderCreated():
        break;
      case EntryMoved(:final VaultPath from, :final VaultPath to):
        store.removeWithin(from);
        await _reindex(await _notesAt(to));
      case EntryDeleted(:final VaultPath path):
        store.removeWithin(path);
    }
  }

  static bool _touchesConflicts(VaultChange change) => switch (change) {
    FileWritten(:final VaultPath path) ||
    FolderCreated(:final VaultPath path) ||
    EntryDeleted(:final VaultPath path) => touchesConflictData(path),
    EntryMoved(:final VaultPath from, :final VaultPath to) =>
      touchesConflictData(from) || touchesConflictData(to),
  };

  /// Reads the vault's identity records and stores which files are
  /// conflict copies (ADR-018, section 5). Records are read before the
  /// copies they name, in every apply (ADR-018, section 6), so a copy is
  /// never offered as an ordinary note once its record is known.
  Future<void> _refreshConflictCopies() async {
    _store!.replaceConflictCopies((await readConflictState(_storage)).copies);
  }

  /// The indexed notes at [path]: the note itself, or every note in the
  /// folder and below. Empty when nothing is there.
  Future<List<VaultPath>> _notesAt(VaultPath path) async {
    final VaultEntry? entry = await _storage.stat(path);
    if (entry == null) {
      return const <VaultPath>[];
    }
    if (!entry.isDirectory) {
      return isIndexedNotePath(path) ? <VaultPath>[path] : const <VaultPath>[];
    }
    if (path.segments.any((String s) => s.startsWith('.'))) {
      return const <VaultPath>[];
    }
    return (await _walk(path)).keys.toList();
  }

  /// Reads [paths] as they are now and stores them; a path that is gone
  /// is removed.
  Future<void> _reindex(List<VaultPath> paths) async {
    final IndexStore store = _store!;
    final List<IndexedNote> batch = <IndexedNote>[];
    for (final VaultPath path in paths) {
      final IndexedNote? note = await _read(path);
      if (note == null) {
        store.remove(path);
      } else {
        batch.add(note);
        if (batch.length >= batchSize) {
          store.putAll(batch);
          batch.clear();
        }
      }
    }
    if (batch.isNotEmpty) {
      store.putAll(batch);
    }
  }

  /// The note at [path] as it is now, or null when it is gone or is not a
  /// file.
  Future<IndexedNote?> _read(VaultPath path, {VaultEntry? entry}) async {
    final VaultEntry? stat = entry ?? await _storage.stat(path);
    final List<int>? bytes = stat == null ? null : await _bytesOf(path, stat);
    return bytes == null
        ? null
        : deriveIndexedNote(
            path,
            bytes,
            modified: stat!.modified.millisecondsSinceEpoch,
          );
  }

  /// The bytes of the file at [path], or null when it is gone or is not a
  /// file.
  Future<List<int>?> _bytesOf(VaultPath path, VaultEntry stat) async {
    if (stat.isDirectory) {
      return null;
    }
    try {
      return await _storage.readBytes(path);
    } on EntryNotFound {
      return null;
    } on WrongEntryKind {
      return null;
    }
  }

  /// Every visible note at or below [folder] with its metadata, as the
  /// tree shows them.
  Future<Map<VaultPath, VaultEntry>> _walk(VaultPath folder) async {
    final Map<VaultPath, VaultEntry> notes = <VaultPath, VaultEntry>{};
    final List<VaultPath> folders = <VaultPath>[folder];
    while (folders.isNotEmpty) {
      final VaultPath next = folders.removeLast();
      final List<VaultEntry> entries;
      try {
        entries = await _storage.list(next);
      } on EntryNotFound {
        continue; // Gone since it was listed.
      }
      for (final VaultEntry entry in visibleEntries(entries)) {
        if (entry.isDirectory) {
          folders.add(entry.path);
        } else if (isIndexedNotePath(entry.path)) {
          notes[entry.path] = entry;
        }
      }
    }
    return notes;
  }

  Future<void> _reconcile({required bool full}) async {
    final Stopwatch watch = Stopwatch()..start();
    final IndexStore store = _store!;
    final Map<VaultPath, StoredFileState> stored = store.fileStates();
    final Map<VaultPath, VaultEntry> onDisk = await _walk(VaultPath.root);
    for (final VaultPath gone in stored.keys) {
      if (!onDisk.containsKey(gone)) {
        store.remove(gone);
      }
    }
    final List<IndexedNote> batch = <IndexedNote>[];
    for (final MapEntry<VaultPath, VaultEntry> file in onDisk.entries) {
      final StoredFileState? known = stored[file.key];
      final int modified = file.value.modified.millisecondsSinceEpoch;
      final bool sameStat =
          known != null &&
          known.size == file.value.size &&
          known.modified == modified;
      if (sameStat && !full) {
        continue;
      }
      final List<int>? bytes = await _bytesOf(file.key, file.value);
      if (bytes == null) {
        store.remove(file.key);
        continue;
      }
      // Hash first: an unchanged note is not parsed again.
      if (known != null && known.hash == contentHash(bytes)) {
        if (!sameStat) {
          store.touch(file.key, size: bytes.length, modified: modified);
        }
        continue;
      }
      batch.add(deriveIndexedNote(file.key, bytes, modified: modified));
      if (batch.length >= batchSize) {
        store.putAll(batch);
        batch.clear();
      }
    }
    if (batch.isNotEmpty) {
      store.putAll(batch);
    }
    await _refreshConflictCopies();
    if (full) {
      store.markComplete();
      _dirty.clear();
      timings.fullReconcile = watch.elapsed;
    } else {
      timings.quickReconcile = watch.elapsed;
    }
    timings.notes = onDisk.length;
  }

  Future<void> _rebuild() async {
    final Stopwatch watch = Stopwatch()..start();
    final IndexStore store = _store!;
    _rebuilding = true;
    store.clear();
    final Map<VaultPath, VaultEntry> onDisk = await _walk(VaultPath.root);
    final List<IndexedNote> batch = <IndexedNote>[];
    for (final MapEntry<VaultPath, VaultEntry> file in onDisk.entries) {
      final IndexedNote? note = await _read(file.key, entry: file.value);
      if (note != null) {
        batch.add(note);
      }
      if (batch.length >= batchSize) {
        store.putAll(batch);
        batch.clear();
      }
    }
    if (batch.isNotEmpty) {
      store.putAll(batch);
    }
    await _refreshConflictCopies();
    store.markComplete();
    _rebuilding = false;
    _dirty.clear();
    timings.rebuild = watch.elapsed;
    timings.notes = onDisk.length;
  }

  Future<void> _checkIntegrity() async {
    final Stopwatch watch = Stopwatch()..start();
    final String? problem = _store!.integrityProblem();
    timings.integrityCheck = watch.elapsed;
    if (problem != null) {
      throw IndexUnusable(problem);
    }
  }
}
