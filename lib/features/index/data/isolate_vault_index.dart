import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../../search/application/note_catalog.dart';
import '../../vaults/data/local_vault_storage.dart';
import '../../vaults/domain/vault_change.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../application/vault_index.dart';
import '../application/vault_indexer.dart';
import '../domain/backlink.dart';
import '../domain/search_hit.dart';
import '../domain/tag_summary.dart';
import 'sqlite_index_store.dart';

/// A dirty marker as a file beside the index, so a crash leaves it behind.
/// Best effort: if the file cannot be written, the in-memory state still
/// leads to a full reconciliation in this session.
final class FileDirtyFlag implements IndexDirtyFlag {
  FileDirtyFlag(this._file) : _set = _file.existsSync();

  final File _file;
  bool _set;

  @override
  bool get isSet => _set;

  @override
  void set() {
    _set = true;
    try {
      _file.writeAsStringSync('The index may be stale.');
    } on FileSystemException {
      // Kept in memory; the next open does a full pass anyway on a crash
      // only if the file was written.
    }
  }

  @override
  void clear() {
    _set = false;
    try {
      if (_file.existsSync()) {
        _file.deleteSync();
      }
    } on FileSystemException {
      // A stale marker only costs one extra full reconciliation.
    }
  }
}

/// A vault's index whose [VaultIndexer] runs in a background isolate that
/// owns the only database connection (ADR-012). The vault's files are read
/// there through their own storage adapter; nothing in the UI isolate
/// waits for indexing.
final class IsolateVaultIndex implements VaultIndex {
  IsolateVaultIndex._(this._fallback);

  final NoteCatalog _fallback;
  late final SendPort _commands;
  final ReceivePort _replies = ReceivePort();
  final Map<int, Completer<Object?>> _waiting = <int, Completer<Object?>>{};
  final StreamController<bool> _busyChanges =
      StreamController<bool>.broadcast();
  int _nextId = 0;
  bool _busy = true;
  bool _closed = false;
  Isolate? _isolate;

  /// Starts the index of the vault at [rootPath], stored in [folder]
  /// (`index.sqlite` and a dirty marker). [fallback] answers while the
  /// index cannot.
  static Future<IsolateVaultIndex> start({
    required String rootPath,
    required Directory folder,
    required NoteCatalog fallback,
  }) async {
    folder.createSync(recursive: true);
    final IsolateVaultIndex index = IsolateVaultIndex._(fallback);
    final Completer<SendPort> ready = Completer<SendPort>();
    index._replies.listen((Object? message) {
      switch (message) {
        case final SendPort port:
          ready.complete(port);
        case ('busy', final bool busy):
          index._busy = busy;
          if (!index._busyChanges.isClosed) {
            index._busyChanges.add(busy);
          }
        case (final int id, final Object? result):
          index._waiting.remove(id)?.complete(result);
      }
    });
    index._isolate = await Isolate.spawn(_worker, (
      index._replies.sendPort,
      rootPath,
      folder.path,
    ), debugName: 'vault index');
    index._commands = await ready.future;
    return index;
  }

  Future<Object?> _ask(String command, [Object? argument]) {
    if (_closed) {
      return Future<Object?>.value();
    }
    final int id = _nextId++;
    final Completer<Object?> reply = Completer<Object?>();
    _waiting[id] = reply;
    _commands.send((id, command, argument));
    return reply.future;
  }

  @override
  void notify(VaultChange change) {
    if (!_closed) {
      _commands.send((-1, 'notify', change));
    }
  }

  @override
  Future<List<VaultPath>> notes() async {
    final Object? answer = await _ask('notes');
    if (answer is List<VaultPath>) {
      return answer;
    }
    return _fallback.notes();
  }

  @override
  Future<List<Backlink>?> backlinks(VaultPath note) async {
    final Object? answer = await _ask('backlinks', note);
    return answer is List<Backlink> ? answer : null;
  }

  @override
  Future<List<SearchHit>?> search(String query) async {
    final Object? answer = await _ask('search', query);
    return answer is List<SearchHit> ? answer : null;
  }

  @override
  Future<List<TagSummary>?> tags() async {
    final Object? answer = await _ask('tags');
    return answer is List<TagSummary> ? answer : null;
  }

  @override
  Future<List<VaultPath>?> notesWithTag(String tag) async {
    final Object? answer = await _ask('notesWithTag', tag);
    return answer is List<VaultPath> ? answer : null;
  }

  @override
  bool get busy => _busy;

  @override
  Stream<bool> get busyChanges => _busyChanges.stream;

  @override
  Future<void> reconcile({required bool full}) => _ask('reconcile', full);

  @override
  Future<void> rebuild() => _ask('rebuild');

  @override
  Future<void> idle() => _ask('idle');

  @override
  Future<IndexTimings> timings() async {
    final Object? answer = await _ask('timings');
    return answer is IndexTimings ? answer : IndexTimings();
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    await _ask('close');
    _closed = true;
    _replies.close();
    _isolate?.kill();
    await _busyChanges.close();
  }
}

/// The index isolate: owns the store and the indexer; answers commands.
Future<void> _worker((SendPort, String, String) setup) async {
  final (SendPort replies, String rootPath, String folderPath) = setup;
  final ReceivePort commands = ReceivePort();
  replies.send(commands.sendPort);

  final File database = File(
    '$folderPath${Platform.pathSeparator}index.sqlite',
  );
  // This isolate only reads the vault, so blocking reads cost nothing
  // here and are far faster on Android.
  final VaultStorage storage = LocalVaultStorage(rootPath, blocking: true);
  final VaultIndexer indexer = VaultIndexer(
    storage: storage,
    openStore: () => SqliteIndexStore.open(database),
    deleteStore: () => SqliteIndexStore.deleteFiles(database),
    isCorruption: isCorruption,
    dirtyFlag: FileDirtyFlag(File('$folderPath${Platform.pathSeparator}dirty')),
  );
  indexer.busyChanges.listen((bool busy) => replies.send(('busy', busy)));
  final Future<void> opened = indexer.open().then((_) async {
    if (kDebugMode) {
      await indexer.idle();
      debugPrint('Plumo index ${indexer.timings}');
    }
  });

  // Long operations reply when done but never hold up the loop, so a
  // question is answered while a rebuild runs.
  void answerWhenDone(int id, Future<void> work) {
    unawaited(work.then((_) => replies.send((id, null))));
  }

  commands.listen((Object? message) {
    if (message is! (int, String, Object?)) {
      return;
    }
    final (int id, String command, Object? argument) = message;
    switch (command) {
      case 'notify':
        indexer.notify(argument! as VaultChange);
      case 'notes':
        replies.send((id, indexer.notes()));
      case 'search':
        replies.send((id, indexer.search(argument! as String)));
      case 'backlinks':
        replies.send((id, indexer.backlinks(argument! as VaultPath)));
      case 'tags':
        replies.send((id, indexer.tags()));
      case 'notesWithTag':
        replies.send((id, indexer.notesWithTag(argument! as String)));
      case 'reconcile':
        answerWhenDone(id, indexer.reconcile(full: argument! as bool));
      case 'rebuild':
        answerWhenDone(id, indexer.rebuild());
      case 'idle':
        answerWhenDone(id, opened.then((_) => indexer.idle()));
      case 'timings':
        replies.send((id, indexer.timings));
      case 'close':
        answerWhenDone(
          id,
          opened.then((_) => indexer.close()).then((_) => commands.close()),
        );
    }
  });
}
