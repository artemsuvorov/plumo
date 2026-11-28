import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/index/application/index_store.dart';
import 'package:plumo/features/index/application/vault_indexer.dart';
import 'package:plumo/features/index/data/sqlite_index_store.dart';
import 'package:plumo/features/index/domain/indexed_note.dart';
import 'package:plumo/features/index/domain/search_hit.dart';
import 'package:plumo/features/index/domain/tag_summary.dart';
import 'package:plumo/features/notes/application/note_service.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../support/vault_fakes.dart';

VaultPath _p(String path) => VaultPath.parse(path);

/// The indexer's view of the files. A test can pause it at one note's
/// read: before the bytes are read (it then sees what the file holds when
/// released) or after (it then holds the bytes as they were when paused).
class _GatedReads implements VaultStorage {
  _GatedReads(this._disk);

  final FakeVaultStorage _disk;
  VaultPath? _gated;
  bool _afterRead = false;
  Completer<void>? _reached;
  Completer<void>? _release;

  /// Pauses the next read of [path]; [reached] completes when it starts.
  Future<void> pauseAt(VaultPath path, {required bool afterRead}) {
    _gated = path;
    _afterRead = afterRead;
    _reached = Completer<void>();
    _release = Completer<void>();
    return _reached!.future;
  }

  void release() => _release!.complete();

  @override
  Future<Uint8List> readBytes(VaultPath file) async {
    if (file != _gated) {
      return _disk.readBytes(file);
    }
    _gated = null;
    if (!_afterRead) {
      _reached!.complete();
      await _release!.future;
      return _disk.readBytes(file);
    }
    final Uint8List bytes = await _disk.readBytes(file);
    _reached!.complete();
    await _release!.future;
    return bytes;
  }

  @override
  Future<List<VaultEntry>> list(VaultPath directory) => _disk.list(directory);

  @override
  Future<VaultEntry?> stat(VaultPath path) => _disk.stat(path);

  @override
  Future<void> checkAccess() => _disk.checkAccess();

  @override
  Future<String> readText(VaultPath file) => _disk.readText(file);

  @override
  Future<void> writeBytes(VaultPath f, List<int> b, {bool overwrite = true}) =>
      throw UnsupportedError('the indexer never writes notes');

  @override
  Future<void> writeText(VaultPath f, String t, {bool overwrite = true}) =>
      throw UnsupportedError('the indexer never writes notes');

  @override
  Future<void> createDirectory(VaultPath d) =>
      throw UnsupportedError('the indexer never writes notes');

  @override
  Future<void> move(VaultPath from, VaultPath to) =>
      throw UnsupportedError('the indexer never writes notes');

  @override
  Future<void> delete(VaultPath path, {bool recursive = false}) =>
      throw UnsupportedError('the indexer never writes notes');
}

/// Wraps a real store and fails on purpose while [failWith] is set.
class _FailingStore implements IndexStore {
  _FailingStore(this.inner);

  @override
  void replaceConflictCopies(Set<VaultPath> copies) =>
      _guard(() => inner.replaceConflictCopies(copies));

  @override
  Set<VaultPath> conflictCopies() => _guard(inner.conflictCopies);

  final IndexStore inner;
  Object? failWith;

  T _guard<T>(T Function() body) {
    final Object? failure = failWith;
    if (failure != null) {
      throw failure;
    }
    return body();
  }

  @override
  bool get complete => inner.complete;
  @override
  void clear() => _guard(inner.clear);
  @override
  void markComplete() => _guard(inner.markComplete);
  @override
  void putAll(Iterable<IndexedNote> notes) => _guard(() => inner.putAll(notes));
  @override
  void remove(VaultPath path) => _guard(() => inner.remove(path));
  @override
  void removeWithin(VaultPath path) => _guard(() => inner.removeWithin(path));
  @override
  void touch(VaultPath path, {required int size, required int modified}) =>
      _guard(() => inner.touch(path, size: size, modified: modified));
  @override
  Map<VaultPath, StoredFileState> fileStates() => inner.fileStates();
  @override
  List<VaultPath> notes() => inner.notes();
  @override
  List<VaultPath> candidates(String target) => inner.candidates(target);
  @override
  List<StoredLink> linksThatMayName(VaultPath note) =>
      inner.linksThatMayName(note);
  @override
  List<SearchHit> search(String query, {int limit = 100}) =>
      inner.search(query, limit: limit);
  @override
  List<TagSummary> tags() => inner.tags();
  @override
  List<VaultPath> notesWithTag(String key) => inner.notesWithTag(key);
  @override
  String dump() => inner.dump();
  @override
  String? integrityProblem() => inner.integrityProblem();
  @override
  void close() => inner.close();
}

void main() {
  late Directory dir;
  late FakeVaultStorage disk;
  late SerializedVaultStorage app;
  late NoteService notes;
  late _GatedReads reads;
  late File dbFile;
  late MemoryDirtyFlag dirty;
  late _FailingStore? failing;
  late VaultIndexer indexer;

  VaultIndexer indexerOver(
    VaultStorage storage,
    File file, {
    bool failable = false,
    MemoryDirtyFlag? flag,
  }) => VaultIndexer(
    storage: storage,
    openStore: () {
      final IndexStore store = SqliteIndexStore.open(file);
      if (!failable) {
        return store;
      }
      return failing = _FailingStore(store);
    },
    deleteStore: () => SqliteIndexStore.deleteFiles(file),
    isCorruption: isCorruption,
    dirtyFlag: flag,
    retryDelay: Duration.zero,
    batchSize: 3,
  );

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('plumo_indexer_');
    disk = FakeVaultStorage()
      ..addFile('a.md', '# A\n\n[[b]] and [[Work/c]]')
      ..addFile('b.md', '# B')
      ..addFile('Work/c.md', '# C\n\n[[a#A]]')
      ..addFile('Work/d.md', 'dee')
      ..addFile('m.md', 'middle')
      ..addFile('z.md', 'last')
      ..addFile('.hidden/h.md', 'hidden')
      ..addFile('notes.txt', 'not a note');
    app = SerializedVaultStorage(disk);
    notes = NoteService(app);
    reads = _GatedReads(disk);
    dbFile = File(p.join(dir.path, 'index.sqlite'));
    dirty = MemoryDirtyFlag();
    failing = null;
    indexer = indexerOver(reads, dbFile, failable: true, flag: dirty);
    app.changes.listen(indexer.notify);
  });

  tearDown(() async {
    await indexer.close();
    dir.deleteSync(recursive: true);
  });

  /// The dump of an index rebuilt from scratch over the files as they are.
  Future<String> freshDump() async {
    final VaultIndexer fresh = indexerOver(
      disk,
      File(
        p.join(
          dir.path,
          'fresh-${DateTime.now().microsecondsSinceEpoch}.sqlite',
        ),
      ),
    );
    await fresh.open();
    final String dump = fresh.dump()!;
    await fresh.close();
    return dump;
  }

  Future<void> expectSameAsRebuild() async {
    await indexer.idle();
    expect(indexer.dump(), await freshDump());
    expect(indexer.dirty, isFalse);
  }

  test('a new index is built from the visible notes', () async {
    await indexer.open();

    expect(indexer.notes(), <VaultPath>[
      _p('Work/c.md'),
      _p('Work/d.md'),
      _p('a.md'),
      _p('b.md'),
      _p('m.md'),
      _p('z.md'),
    ]);
    expect(indexer.timings.rebuild, isNotNull);
    expect(indexer.timings.reopen, isNotNull);
    expect(indexer.timings.quickReconcile, isNull, reason: 'new: rebuilt');
  });

  test('incremental updates through the app equal a full rebuild', () async {
    await indexer.open();

    await notes.createNote(VaultPath.root, 'New');
    await app.writeText(_p('New.md'), '# New\n\n[[a]] [[Missing]]');
    await app.writeText(_p('a.md'), '# A changed\n\n[[New]]');
    await notes.rename(_p('b.md'), 'Bee');
    await notes.createFolder(VaultPath.root, 'Archive');
    await notes.move(_p('Work'), _p('Archive'));
    await notes.move(_p('m.md'), _p('Archive/Work'));
    await notes.delete(_p('z.md'));
    await notes.createNote(_p('Archive'), 'Later');
    await notes.delete(_p('Archive/Work'));
    await app.writeText(_p('.hidden/again.md'), 'still hidden');
    await notes.rename(_p('notes.txt'), 'notes'); // becomes a note

    await expectSameAsRebuild();
    expect(indexer.notes(), contains(_p('notes.md')));
    expect(indexer.notes(), isNot(contains(_p('.hidden/again.md'))));
  });

  group('changes during a full rebuild are never lost', () {
    // The rebuild reads notes in the order the walk finds them; it is
    // paused at one note while the app changes the files. Every case ends
    // equal to a fresh rebuild of the final files.
    Future<void> duringRebuild({
      required String pausedAt,
      required bool afterRead,
      required Future<void> Function() change,
    }) async {
      await indexer.open();
      final Future<void> paused = reads.pauseAt(
        _p(pausedAt),
        afterRead: afterRead,
      );
      final Future<void> rebuild = indexer.rebuild();
      await paused;

      // The app's write completes while the rebuild waits: indexing never
      // holds up a save.
      await change().timeout(const Duration(seconds: 5));

      reads.release();
      await rebuild;
      await expectSameAsRebuild();
    }

    for (final bool afterRead in <bool>[false, true]) {
      final String when = afterRead
          ? 'paused after reading'
          : 'paused before reading';

      test('an edit of the note being read ($when)', () async {
        await duringRebuild(
          pausedAt: 'm.md',
          afterRead: afterRead,
          change: () => app.writeText(_p('m.md'), 'middle, edited [[a]]'),
        );
        expect(_found(indexer, 'edited'), <VaultPath>[_p('m.md')]);
      });

      test('an edit of a note read before ($when)', () async {
        await duringRebuild(
          pausedAt: 'm.md',
          afterRead: afterRead,
          change: () => app.writeText(_p('Work/c.md'), '# C again'),
        );
      });

      test('an edit of a note not read yet ($when)', () async {
        await duringRebuild(
          pausedAt: 'm.md',
          afterRead: afterRead,
          change: () => app.writeText(_p('z.md'), 'last, edited'),
        );
      });

      test('a note created, renamed, and deleted ($when)', () async {
        await duringRebuild(
          pausedAt: 'm.md',
          afterRead: afterRead,
          change: () async {
            await notes.createNote(VaultPath.root, 'Fresh');
            await notes.rename(_p('z.md'), 'Zed');
            await notes.delete(_p('b.md'));
          },
        );
      });

      test('the note being read is deleted ($when)', () async {
        await duringRebuild(
          pausedAt: 'm.md',
          afterRead: afterRead,
          change: () => notes.delete(_p('m.md')),
        );
        expect(indexer.notes(), isNot(contains(_p('m.md'))));
      });

      test('a folder of read and unread notes moves ($when)', () async {
        await duringRebuild(
          pausedAt: 'Work/d.md',
          afterRead: afterRead,
          change: () async {
            await notes.createFolder(VaultPath.root, 'Old');
            await notes.move(_p('Work'), _p('Old'));
          },
        );
        expect(indexer.notes(), contains(_p('Old/Work/d.md')));
        expect(indexer.notes(), isNot(contains(_p('Work/d.md'))));
      });
    }
  });

  group('failures never fail a save and are repaired', () {
    test('a failed update marks the index dirty; it is reconciled', () async {
      await indexer.open();
      failing!.failWith = SqliteException(
        extendedResultCode: 13,
        message: 'database or disk is full',
      );

      await app.writeText(_p('a.md'), 'saved while the index fails');
      await pumpEventQueue();
      expect(disk.textOf('a.md'), 'saved while the index fails');
      expect(indexer.dirty, isTrue);
      expect(indexer.timings.failures, greaterThan(0));

      failing!.failWith = null;
      await indexer.reconcile(full: true);
      await expectSameAsRebuild();
    });

    test('a damaged database found during use is rebuilt', () async {
      await indexer.open();
      failing!.failWith = SqliteException(
        extendedResultCode: 11,
        message: 'database disk image is malformed',
      );

      await app.writeText(_p('b.md'), 'after the damage');
      await indexer.idle();

      expect(indexer.timings.recoveries, 1);
      await expectSameAsRebuild();
      expect(_found(indexer, 'damage'), <VaultPath>[_p('b.md')]);
    });

    test('a dirty index left by a crash is reconciled fully on open', () async {
      await indexer.open();
      await indexer.close();
      dirty.set();
      disk.files[_p('a.md')] = Uint8List.fromList('xx'.codeUnits);

      indexer = indexerOver(reads, dbFile, flag: dirty);
      await indexer.open();

      expect(indexer.timings.fullReconcile, isNotNull);
      expect(indexer.timings.rebuild, isNull);
      await expectSameAsRebuild();
    });
  });

  group('recovery when opening', () {
    test('a file that is not a database', () async {
      await indexer.open();
      await indexer.close();
      SqliteIndexStore.deleteFiles(dbFile);
      dbFile.writeAsBytesSync(List<int>.filled(8192, 0x41));
      indexer = indexerOver(reads, dbFile, flag: dirty);
      await indexer.open();

      expect(indexer.timings.recoveries, 1);
      await expectSameAsRebuild();
    });

    test('another derivation version', () async {
      await indexer.open();
      await indexer.close();
      sqlite3.open(dbFile.path)
        ..execute("UPDATE meta SET value = '0' WHERE key = 'derivation'")
        ..close();
      indexer = indexerOver(reads, dbFile, flag: dirty);
      await indexer.open();

      expect(indexer.timings.recoveries, 1);
      await expectSameAsRebuild();
    });

    test('a rebuild interrupted by a crash', () async {
      await indexer.open();
      final Future<void> paused = reads.pauseAt(_p('m.md'), afterRead: false);
      unawaited(indexer.rebuild());
      await paused;
      // Half filled and marked as rebuilding: what a crash here leaves.
      // The app is not given the partial list meanwhile.
      expect(indexer.notes(), isNull);
      final String crashed = '${dbFile.path}.crashed';
      sqlite3.open(dbFile.path)
        ..execute("VACUUM INTO '$crashed'")
        ..close();
      reads.release();
      await indexer.close();
      SqliteIndexStore.deleteFiles(dbFile);
      File(crashed).renameSync(dbFile.path);

      indexer = indexerOver(reads, dbFile, flag: dirty);
      await indexer.open();

      expect(indexer.timings.rebuild, isNotNull);
      await expectSameAsRebuild();
    });
  });

  group('reconciliation finds changes made by other programs', () {
    test('quick by size and time; full by content', () async {
      await indexer.open();
      await indexer.idle();
      // Another program changes a note without the app knowing.
      disk.files[_p('b.md')] = Uint8List.fromList('# B, longer now'.codeUnits);
      disk.addFile('Outside.md', 'from elsewhere');
      disk.files.remove(_p('z.md'));
      await indexer.reconcile(full: false);
      await expectSameAsRebuild();

      // Same size and time, different bytes: only the full pass sees it.
      final DateTime time = disk.modifiedTimes[_p('m.md')]!;
      disk.files[_p('m.md')] = Uint8List.fromList('zebras'.codeUnits);
      disk.modifiedTimes[_p('m.md')] = time;
      await indexer.reconcile(full: false);
      expect(_found(indexer, 'zebras'), isEmpty, reason: 'a hint missed it');
      await indexer.reconcile(full: true);
      await expectSameAsRebuild();
    });
  });

  test('timings of each step are reported separately', () async {
    await indexer.open();
    await indexer.close();
    indexer = indexerOver(reads, dbFile, flag: dirty);
    await indexer.open();
    await indexer.idle();

    final IndexTimings t = indexer.timings;
    expect(t.reopen, isNotNull);
    expect(t.quickReconcile, isNotNull);
    expect(t.fullReconcile, isNotNull);
    expect(t.integrityCheck, isNotNull);
    expect(t.rebuild, isNull, reason: 'an intact index is not rebuilt');
    expect(t.notes, 6);
    expect(
      t.toJson().keys,
      containsAll(<String>[
        'reopenMs',
        'quickReconcileMs',
        'fullReconcileMs',
        'integrityCheckMs',
        'rebuildMs',
      ]),
    );
  });
}

/// The notes [index] finds for [query], in order.
List<VaultPath>? _found(Object index, String query) {
  final List<SearchHit>? hits = switch (index) {
    final SqliteIndexStore store => store.search(query),
    final VaultIndexer indexer => indexer.search(query),
    _ => throw ArgumentError(index),
  };
  return hits?.map((SearchHit h) => h.note).toList();
}
