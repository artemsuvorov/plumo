import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/notes/application/note_document.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

import '../../../support/vault_fakes.dart';

const Duration _delay = NoteDocument.defaultSaveDelay;
const Duration _almost = Duration(milliseconds: 700);

final VaultPath _note = VaultPath.parse('Idea.md');

void main() {
  late FakeVaultStorage disk;
  late SerializedVaultStorage storage;

  // Called inside each test body, not in setUp: the storage's write queue
  // must be created in the zone that drives it (fake time, where used).
  void createStorage() {
    disk = FakeVaultStorage();
    storage = SerializedVaultStorage(disk);
  }

  /// Loads the note inside a fake-async zone. The fake storage completes
  /// through microtasks, so flushing them is enough.
  NoteDocument load(FakeAsync async) {
    late NoteDocument document;
    NoteDocument.load(storage, _note).then((NoteDocument d) => document = d);
    async.flushMicrotasks();
    return document;
  }

  /// Creates `Idea.md` with [content] and loads it.
  NoteDocument open(FakeAsync async, [String content = 'start']) {
    createStorage();
    disk.addFile('Idea.md', content);
    return load(async);
  }

  /// The completed value of [future], after pending microtasks ran.
  T result<T>(FakeAsync async, Future<T> future) {
    late T value;
    future.then((T v) => value = v);
    async.flushMicrotasks();
    return value;
  }

  group('loading', () {
    test('a loaded note is clean and is never written', () {
      fakeAsync((FakeAsync async) {
        final NoteDocument document = open(async, 'hello');

        expect(document.text, 'hello');
        expect(document.state, SaveState.clean);
        expect(document.hasUnsavedChanges, isFalse);

        expect(result(async, document.flush()), isTrue);
        async.elapse(const Duration(minutes: 1));
        document.dispose();
        expect(disk.writeCount, 0);
      });
    });

    test('a file that is not UTF-8 is refused and left untouched', () async {
      createStorage();
      final Uint8List latin1 = Uint8List.fromList(<int>[0x63, 0x61, 0xE9]);
      disk.files[_note] = latin1;

      await expectLater(
        NoteDocument.load(storage, _note),
        throwsA(isA<InvalidTextEncoding>()),
      );
      expect(disk.files[_note], latin1);
      expect(disk.writeCount, 0);
    });

    test('a missing note is reported', () async {
      createStorage();
      await expectLater(
        NoteDocument.load(storage, _note),
        throwsA(isA<EntryNotFound>()),
      );
    });
  });

  group('autosave', () {
    test('saves once the delay after an edit has passed', () {
      fakeAsync((FakeAsync async) {
        final NoteDocument document = open(async);

        document.edit('start more');
        expect(document.state, SaveState.dirty);
        expect(document.hasUnsavedChanges, isTrue);

        async.elapse(_almost);
        expect(disk.textOf('Idea.md'), 'start');

        async.elapse(_delay - _almost);
        expect(disk.textOf('Idea.md'), 'start more');
        expect(document.state, SaveState.saved);
        expect(document.hasUnsavedChanges, isFalse);
      });
    });

    test('typing restarts the delay, so a burst is saved once', () {
      fakeAsync((FakeAsync async) {
        final NoteDocument document = open(async);

        for (int i = 1; i <= 5; i++) {
          document.edit('edit $i');
          async.elapse(_almost);
        }
        expect(disk.writeCount, 0);

        async.elapse(_delay);
        expect(disk.writeCount, 1);
        expect(disk.textOf('Idea.md'), 'edit 5');
      });
    });

    test('only one save runs at a time; later edits follow it', () {
      fakeAsync((FakeAsync async) {
        final NoteDocument document = open(async);
        disk.writeGate = Completer<void>();

        document.edit('first');
        async.elapse(_delay);
        expect(document.state, SaveState.saving);

        document.edit('second');
        async.elapse(_delay * 3);
        expect(document.state, SaveState.saving, reason: 'no second save yet');
        expect(disk.writeCount, 0);

        disk.writeGate!.complete();
        disk.writeGate = null;
        async.flushMicrotasks();
        expect(disk.textOf('Idea.md'), 'first');
        expect(document.state, SaveState.dirty);

        async.elapse(_delay);
        expect(disk.textOf('Idea.md'), 'second');
        expect(document.state, SaveState.saved);
        expect(disk.writeCount, 2);
      });
    });

    test('returning to the saved text cancels the pending save', () {
      fakeAsync((FakeAsync async) {
        final NoteDocument document = open(async);

        document.edit('start!');
        document.edit('start');
        expect(document.state, SaveState.clean);

        async.elapse(_delay * 2);
        expect(disk.writeCount, 0);
      });
    });

    test('announces state changes', () {
      fakeAsync((FakeAsync async) {
        final NoteDocument document = open(async);
        final List<SaveState> seen = <SaveState>[];
        document.changes.listen((_) => seen.add(document.state));

        document.edit('changed');
        async.elapse(_delay);

        expect(seen, <SaveState>[
          SaveState.dirty,
          SaveState.saving,
          SaveState.saved,
        ]);
      });
    });

    test('a disposed document saves nothing more', () {
      fakeAsync((FakeAsync async) {
        final NoteDocument document = open(async);

        document.edit('changed');
        document.dispose();
        async.elapse(_delay * 2);

        expect(disk.textOf('Idea.md'), 'start');
      });
    });
  });

  group('flush', () {
    test('saves immediately and reports success', () {
      fakeAsync((FakeAsync async) {
        final NoteDocument document = open(async);

        document.edit('now');
        expect(result(async, document.flush()), isTrue);

        expect(disk.textOf('Idea.md'), 'now');
        expect(document.state, SaveState.saved);
        async.elapse(_delay * 2);
        expect(disk.writeCount, 1, reason: 'the timer was cancelled');
      });
    });

    test('waits for a running save and then saves the newest text', () {
      fakeAsync((FakeAsync async) {
        final NoteDocument document = open(async);
        disk.writeGate = Completer<void>();
        document.edit('first');
        async.elapse(_delay);
        document.edit('second');

        bool? flushed;
        document.flush().then((bool ok) => flushed = ok);
        async.flushMicrotasks();
        expect(flushed, isNull);

        disk.writeGate!.complete();
        disk.writeGate = null;
        async.flushMicrotasks();

        expect(flushed, isTrue);
        expect(disk.textOf('Idea.md'), 'second');
        expect(document.state, SaveState.saved);
      });
    });
  });

  group('failed saves', () {
    test('keep the text, explain the failure, and report it', () {
      fakeAsync((FakeAsync async) {
        final NoteDocument document = open(async);
        disk.failMutations = const StorageIoFailure(null, 'disk full');

        document.edit('precious');
        async.elapse(_delay);

        expect(document.state, SaveState.failed);
        expect(document.failureMessage, contains('disk full'));
        expect(document.text, 'precious');
        expect(document.hasUnsavedChanges, isTrue);
        expect(disk.textOf('Idea.md'), 'start');

        expect(result(async, document.flush()), isFalse);
        expect(document.state, SaveState.failed);
      });
    });

    test('are retried by the next edit', () {
      fakeAsync((FakeAsync async) {
        final NoteDocument document = open(async);
        disk.failMutations = const StorageIoFailure(null, 'disk full');
        document.edit('one');
        async.elapse(_delay);
        expect(document.state, SaveState.failed);

        disk.failMutations = null;
        document.edit('one two');
        async.elapse(_delay);

        expect(disk.textOf('Idea.md'), 'one two');
        expect(document.state, SaveState.saved);
        expect(document.failureMessage, isNull);
      });
    });

    test('are retried by flush', () {
      fakeAsync((FakeAsync async) {
        final NoteDocument document = open(async);
        disk.failMutations = const StorageIoFailure(null, 'disk full');
        document.edit('one');
        async.elapse(_delay);

        disk.failMutations = null;
        expect(result(async, document.flush()), isTrue);
        expect(disk.textOf('Idea.md'), 'one');
      });
    });
  });

  group('file format', () {
    test('a CRLF file with a byte-order mark keeps both', () {
      fakeAsync((FakeAsync async) {
        createStorage();
        final List<int> original = <int>[
          0xEF, 0xBB, 0xBF, //
          ...utf8.encode('one\r\ntwo\r\n'),
        ];
        disk.files[_note] = Uint8List.fromList(original);
        final NoteDocument document = load(async);
        expect(document.text, 'one\ntwo\n');

        document.edit('one\ntwo\nthree\n');
        async.elapse(_delay);

        expect(disk.files[_note], <int>[
          0xEF, 0xBB, 0xBF, //
          ...utf8.encode('one\r\ntwo\r\nthree\r\n'),
        ]);
      });
    });
  });

  // The same flow against the real adapter and a real timer.
  test('saves to a real file', () async {
    final Directory root = await Directory.systemTemp.createTemp('plumo_doc_');
    addTearDown(() => root.delete(recursive: true));
    final File file = File(p.join(root.path, 'Idea.md'));
    await file.writeAsString('start\n');
    final NoteDocument document = await NoteDocument.load(
      SerializedVaultStorage(LocalVaultStorage(root.path)),
      _note,
      saveDelay: const Duration(milliseconds: 20),
    );

    document.edit('start\nmore\n');
    await document.changes.firstWhere((_) => document.state == SaveState.saved);

    expect(await file.readAsString(), 'start\nmore\n');
    expect(root.listSync(), hasLength(1), reason: 'no temp file left behind');
    document.dispose();
  });
}
