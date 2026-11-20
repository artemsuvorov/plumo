import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/core/atomic_file.dart';
import 'package:plumo/features/links/application/link_update_journals.dart';
import 'package:plumo/features/links/application/link_update_plan.dart';
import 'package:plumo/features/links/application/link_updater.dart';
import 'package:plumo/features/links/data/file_link_update_journals.dart';
import 'package:plumo/features/links/domain/link_update.dart';
import 'package:plumo/features/markdown/domain/wiki_link_locator.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';
import 'package:plumo/features/vaults/domain/vault_storage.dart';

import '../../../support/vault_fakes.dart';

/// Thrown by a checkpoint to stop the work exactly there, as a crash or a
/// kill would. Nothing in the updater catches it.
final class SimulatedCrash implements Exception {
  const SimulatedCrash(this.step);
  final String step;
  @override
  String toString() => 'SimulatedCrash at $step';
}

/// The notes of the test vault: their text before and after renaming Plan
/// to Roadmap. b.md has a byte-order mark and CRLF line endings.
final Map<String, (String, String)> _notes = <String, (String, String)>{
  'a.md': ('[[Plan]] first\n', '[[Roadmap]] first\n'),
  'b.md': (
    '\uFEFFsee [[Plan|the plan]]  \r\nand [[Plan#Goals]]\r\n',
    '\uFEFFsee [[Roadmap|the plan]]  \r\nand [[Roadmap#Goals]]\r\n',
  ),
  'Sub/c.md': ('`[[Plan]]` [[Plan.md]]', '`[[Plan]]` [[Roadmap.md]]'),
};

String? _rename(VaultPath note, LocatedWikiLink link) =>
    switch (link.parts.target) {
      'Plan' => 'Roadmap',
      'Plan.md' => 'Roadmap.md',
      _ => null,
    };

/// A vault in memory whose writes can fail per note.
final class _Disk extends FakeVaultStorage {
  final Set<VaultPath> failWrites = <VaultPath>{};

  @override
  Future<void> writeBytes(
    VaultPath file,
    List<int> bytes, {
    bool overwrite = true,
  }) {
    if (failWrites.contains(file)) {
      throw StorageIoFailure(file, 'Disk full');
    }
    return super.writeBytes(file, bytes, overwrite: overwrite);
  }
}

/// Journals on real files, whose writes can be made to fail.
final class _Journals implements LinkUpdateJournals {
  _Journals(this.root)
    : _files = FileLinkUpdateJournals(
        root,
        write: (File target, List<int> bytes) => writeFileAtomically(
          target,
          bytes,
          flush: (RandomAccessFile file) async {
            if (failFlushes) {
              throw const FileSystemException(
                'flush failed',
                '',
                OSError('I/O error', 5),
              );
            }
            await file.flush();
          },
        ),
        syncDirectory: (Directory d) async {
          if (failSyncs) {
            throw FileSystemException(
              'fsync failed',
              d.path,
              const OSError('I/O error', 5),
            );
          }
        },
        deleteFile: (File f) async {
          if (failRemovals) {
            throw FileSystemException('in use', f.path);
          }
          await f.delete();
        },
      );

  final Directory root;
  final FileLinkUpdateJournals _files;
  bool failSaves = false;

  /// Makes the real store's flush fail, as a full or failing disk would.
  static bool failFlushes = false;

  /// Makes the real store's directory sync fail (Android).
  static bool failSyncs = false;

  /// Makes removing a quarantined record's original fail.
  static bool failRemovals = false;

  @override
  Future<List<StoredJournal>> list(String vault) => _files.list(vault);

  @override
  Future<void> save(LinkUpdateJournal journal) {
    if (failSaves) {
      throw const JournalWriteFailed('Disk full.');
    }
    return _files.save(journal);
  }

  @override
  Future<void> delete(String vault, String id) => _files.delete(vault, id);

  @override
  Future<String> quarantine(String vault, String id) =>
      _files.quarantine(vault, id);
}

final class _OpenNotes implements OpenNotes {
  final Map<VaultPath, String> refuse = <VaultPath, String>{};
  final List<VaultPath> writtenNotes = <VaultPath>[];

  @override
  Future<String?> settle(VaultPath note) async => refuse[note];

  @override
  Future<void> written(VaultPath note) async => writtenNotes.add(note);
}

/// One test vault with its journals; [updater] makes a fresh instance, as
/// the app would after a restart.
final class _World {
  _World(Directory temp)
    : journals = _Journals(Directory(p.join(temp.path, 'j'))) {
    _notes.forEach((String path, (String, String) text) {
      disk.addFile(path);
      disk.files[VaultPath.parse(path)] = _bytes(text.$1);
    });
    disk.addFile('Plan.md', '# Plan\n');
  }

  final _Disk disk = _Disk();
  late final SerializedVaultStorage storage = SerializedVaultStorage(disk);
  final _Journals journals;
  final _OpenNotes open = _OpenNotes();
  int _ids = 0;

  LinkUpdater updater({LinkUpdateCheckpoint? checkpoint}) => LinkUpdater(
    storage: storage,
    journals: journals,
    vault: 'v1',
    openNotes: open,
    checkpoint: checkpoint,
    now: () => DateTime.utc(2026, 11, 20),
    newId: () => 'update-${++_ids}',
  );

  Future<LinkUpdatePlan> plan() => updater().plan(
    description: 'Rename Plan to Roadmap',
    notes: <VaultPath>[for (final String n in _notes.keys) VaultPath.parse(n)],
    newTargetOf: _rename,
  );

  String textOf(String path) => utf8.decode(disk.files[VaultPath.parse(path)]!);

  /// 'original', 'updated', or the text itself.
  String stateOf(String path) {
    // Bytes, not decoded text: utf8.decode drops a byte-order mark.
    final Uint8List bytes = disk.files[VaultPath.parse(path)]!;
    if (_same(bytes, _bytes(_notes[path]!.$1))) {
      return 'original';
    }
    if (_same(bytes, _bytes(_notes[path]!.$2))) {
      return 'updated';
    }
    return textOf(path);
  }

  static bool _same(List<int> a, List<int> b) =>
      a.length == b.length &&
      Iterable<int>.generate(a.length).every((int i) => a[i] == b[i]);

  Map<String, String> get states => <String, String>{
    for (final String n in _notes.keys) n: stateOf(n),
  };

  List<String> get journalFiles => journals.root.existsSync()
      ? <String>[
          for (final FileSystemEntity e in journals.root.listSync(
            recursive: true,
          ))
            if (e is File) p.relative(e.path, from: journals.root.path),
        ]
      : const <String>[];
}

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

Map<String, String> _all(String state) => <String, String>{
  for (final String n in _notes.keys) n: state,
};

/// A checkpoint that throws at step [at] (counting from 0) and records the
/// steps it saw.
LinkUpdateCheckpoint _crashAt(int at, List<String> seen) {
  return (String step) async {
    seen.add(step);
    if (seen.length - 1 == at) {
      throw SimulatedCrash(step);
    }
  };
}

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('plumo_link_update');
  });

  tearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  _World world() => _World(Directory(p.join(temp.path, '${++_worlds}')));

  group('applying', () {
    test('updates every note, reports each, and keeps the journal', () async {
      final _World w = world();
      final LinkUpdatePlan plan = await w.plan();
      expect(plan.notes, hasLength(3));
      expect(plan.linkCount, 4);
      expect(w.disk.writeCount, 0, reason: 'planning writes nothing');

      final LinkUpdateReport report = await w.updater().apply(plan);

      expect(w.states, _all('updated'));
      expect(report.journal.status, JournalStatus.applied);
      expect(
        report.journal.entries.map((JournalEntry e) => e.outcome),
        everyElement(NoteOutcome.updated),
      );
      expect(report.failed, isEmpty);
      expect(report.problem, isNull);
      expect(w.journalFiles, <String>[p.join('v1', 'update-1.json')]);
      expect(w.open.writtenNotes.map((VaultPath v) => '$v'), <String>[
        'Sub/c.md',
        'a.md',
        'b.md',
      ]);
      expect(w.textOf('Plan.md'), '# Plan\n', reason: 'not a candidate');
    });

    test('can be undone, and dismissing deletes the journal', () async {
      final _World w = world();
      await w.updater().apply(await w.plan());

      final LinkUpdateReport undone = await w.updater().undo('update-1');
      expect(w.states, _all('original'));
      expect(undone.journal.status, JournalStatus.undone);
      expect(
        undone.journal.entries.map((JournalEntry e) => e.outcome),
        everyElement(NoteOutcome.restored),
      );
      // The original bytes are back exactly, byte-order mark and all.
      expect(w.disk.files[VaultPath.parse('b.md')], _bytes(_notes['b.md']!.$1));

      await w.updater().dismiss('update-1');
      expect(w.journalFiles, isEmpty);
    });

    test('nothing to write keeps no journal', () async {
      final _World w = world();
      final LinkUpdateReport report = await w.updater().apply(
        await w.updater().plan(
          description: 'x',
          notes: <VaultPath>[VaultPath.parse('a.md')],
          newTargetOf: (VaultPath n, LocatedWikiLink l) => null,
        ),
      );
      expect(report.recorded, isFalse);
      expect(w.journalFiles, isEmpty);
      expect(w.disk.writeCount, 0);
    });
  });

  group('a crash at every step', () {
    /// The steps of an apply without crashes.
    Future<List<String>> stepsOfApply() async {
      final _World w = world();
      final List<String> seen = <String>[];
      await w.updater(checkpoint: _crashAt(-1, seen)).apply(await w.plan());
      return seen;
    }

    test('the steps are the ones ADR-013 names', () async {
      expect(await stepsOfApply(), <String>[
        'apply',
        'journal:applying',
        'journal:applying:saved',
        'note:Sub/c.md',
        'note:Sub/c.md:done',
        'note:a.md',
        'note:a.md:done',
        'note:b.md',
        'note:b.md:done',
        'journal:applied',
        'journal:applied:saved',
      ]);
    });

    /// Crashes an apply at [at]. Checks what any crash may leave: every
    /// note complete, and nothing written without a journal.
    Future<_World> crashedApply(int at) async {
      final _World w = world();
      final LinkUpdatePlan plan = await w.plan();
      await expectLater(
        w.updater(checkpoint: _crashAt(at, <String>[])).apply(plan),
        throwsA(isA<SimulatedCrash>()),
      );
      for (final String state in w.states.values) {
        expect(state, anyOf('original', 'updated'));
      }
      if (w.journalFiles.isEmpty) {
        expect(w.states, _all('original'), reason: 'no journal, no writes');
      }
      return w;
    }

    test('after an interrupted apply the update is found on review', () async {
      final List<String> steps = await stepsOfApply();
      for (int at = 0; at < steps.length; at++) {
        final _World w = await crashedApply(at);
        final List<PendingLinkUpdate> pending = await w.updater().review();
        final bool journalWritten =
            at >= steps.indexOf('journal:applying:saved');
        expect(pending, hasLength(journalWritten ? 1 : 0), reason: steps[at]);
        if (journalWritten) {
          final bool interrupted = at < steps.indexOf('journal:applied:saved');
          expect(pending.single.awaitsDecision, interrupted, reason: steps[at]);
          expect(
            pending.single.states.values,
            everyElement(anyOf(NoteState.original, NoteState.updated)),
          );
        }
      }
    });

    for (final (String action, String goal) in <(String, String)>[
      ('finish', 'updated'),
      ('undo', 'original'),
    ]) {
      test('then $action, itself crashed at every step and run again, '
          'ends with every note $goal', () async {
        final List<String> applySteps = await stepsOfApply();
        // From the step where the journal exists.
        final int first = applySteps.indexOf('journal:applying:saved');
        int scenarios = 0;
        for (int at = first; at < applySteps.length; at++) {
          // How many steps the recovery has, measured once per crash point.
          final _World probe = await crashedApply(at);
          final List<String> recoverySteps = <String>[];
          final LinkUpdater counting = probe.updater(
            checkpoint: _crashAt(-1, recoverySteps),
          );
          await (action == 'finish'
              ? counting.finish('update-1')
              : counting.undo('update-1'));
          expect(probe.states, _all(goal));

          for (int r = 0; r <= recoverySteps.length; r++) {
            final _World w = await crashedApply(at);
            Future<LinkUpdateReport> recover(LinkUpdater u) =>
                action == 'finish' ? u.finish('update-1') : u.undo('update-1');
            if (r < recoverySteps.length) {
              final bool before =
                  (await w.updater().review()).single.awaitsDecision;
              await expectLater(
                recover(w.updater(checkpoint: _crashAt(r, <String>[]))),
                throwsA(isA<SimulatedCrash>()),
              );
              for (final String state in w.states.values) {
                expect(state, anyOf('original', 'updated'));
              }
              final PendingLinkUpdate again =
                  (await w.updater().review()).single;
              // Crashed before its first record, the status is as it was;
              // after it, interrupted until the last record is saved.
              expect(
                again.awaitsDecision,
                r == 0 ? before : r < recoverySteps.length - 1,
                reason: '${applySteps[at]} / ${recoverySteps[r]}',
              );
            }
            final LinkUpdateReport report = await recover(w.updater());
            expect(w.states, _all(goal), reason: '${applySteps[at]} / $r');
            expect(report.failed, isEmpty);
            expect(
              report.journal.status,
              action == 'finish' ? JournalStatus.applied : JournalStatus.undone,
            );
            // And once more: nothing left to do, nothing written.
            final int writes = w.disk.writeCount;
            await recover(w.updater());
            expect(w.disk.writeCount, writes);
            expect(w.states, _all(goal));
            scenarios++;
          }
        }
        expect(scenarios, greaterThan(50));
      });
    }

    test('recovery crashed at its first step, then its second, and so on, '
        'still finishes', () async {
      final _World w = await crashedApply(5); // after Sub/c.md was written
      for (int r = 0; ; r++) {
        try {
          await w.updater(checkpoint: _crashAt(r, <String>[])).undo('update-1');
          break;
        } on SimulatedCrash {
          for (final String state in w.states.values) {
            expect(state, anyOf('original', 'updated'));
          }
        }
      }
      expect(w.states, _all('original'));
    });

    test('an undo crashed at every step, then finished or undone', () async {
      final _World base = world();
      await base.updater().apply(await base.plan());
      final List<String> undoSteps = <String>[];
      await base.updater(checkpoint: _crashAt(-1, undoSteps)).undo('update-1');

      for (int at = 0; at < undoSteps.length; at++) {
        for (final (String action, String goal) in <(String, String)>[
          ('finish', 'updated'),
          ('undo', 'original'),
        ]) {
          final _World w = world();
          await w.updater().apply(await w.plan());
          await expectLater(
            w.updater(checkpoint: _crashAt(at, <String>[])).undo('update-1'),
            throwsA(isA<SimulatedCrash>()),
          );
          final LinkUpdater u = w.updater();
          await (action == 'finish'
              ? u.finish('update-1')
              : u.undo('update-1'));
          expect(w.states, _all(goal), reason: '${undoSteps[at]} then $action');
        }
      }
    });

    test('a dismissal crashed before deleting keeps the journal', () async {
      final _World w = world();
      await w.updater().apply(await w.plan());
      await expectLater(
        w.updater(checkpoint: _crashAt(0, <String>[])).dismiss('update-1'),
        throwsA(isA<SimulatedCrash>()),
      );
      expect(w.journalFiles, hasLength(1));
      await w.updater().dismiss('update-1');
      await w.updater().dismiss('update-1'); // again: nothing to delete
      expect(w.journalFiles, isEmpty);
    });
  });

  group('external changes are never overwritten', () {
    test('a note changed after the preview is left out', () async {
      final _World w = world();
      final LinkUpdatePlan plan = await w.plan();
      w.disk.files[VaultPath.parse('a.md')] = _bytes('[[Plan]] edited\n');

      final LinkUpdateReport report = await w.updater().apply(plan);

      expect(w.textOf('a.md'), '[[Plan]] edited\n');
      expect(w.stateOf('b.md'), 'updated');
      expect(
        report.journal.excluded.map(
          (ExcludedNote x) => '${x.path}: ${x.reason}',
        ),
        <String>['a.md: It changed after the preview.'],
      );
    });

    test('a note changed while the update runs is left alone', () async {
      final _World w = world();
      final LinkUpdateReport report = await w
          .updater(
            checkpoint: (String step) async {
              if (step == 'note:b.md') {
                w.disk.files[VaultPath.parse('b.md')] = _bytes('mine\n');
              }
            },
          )
          .apply(await w.plan());

      expect(w.textOf('b.md'), 'mine\n');
      final JournalEntry b = report.journal.entries.firstWhere(
        (JournalEntry e) => '${e.path}' == 'b.md',
      );
      expect(b.outcome, NoteOutcome.changedElsewhere);
      expect(report.failed.map((JournalEntry e) => '${e.path}'), <String>[
        'b.md',
      ]);

      // Undo leaves it alone too, and still has its original.
      final LinkUpdateReport undone = await w.updater().undo('update-1');
      expect(w.textOf('b.md'), 'mine\n');
      expect(w.stateOf('a.md'), 'original');
      expect(
        undone.journal.entries
            .firstWhere((JournalEntry e) => '${e.path}' == 'b.md')
            .original,
        _bytes(_notes['b.md']!.$1),
      );
      final PendingLinkUpdate pending = (await w.updater().review()).single;
      expect(pending.dismissDiscardsOriginals, isTrue);
    });

    test('changed or deleted before recovery: reported, untouched', () async {
      final _World w = world();
      final LinkUpdatePlan plan = await w.plan();
      await expectLater(
        w.updater(checkpoint: _crashAt(7, <String>[])).apply(plan),
        throwsA(isA<SimulatedCrash>()),
      ); // Sub/c.md and a.md updated, crash before b.md
      w.disk.files[VaultPath.parse('a.md')] = _bytes('edited elsewhere\n');
      w.disk.files.remove(VaultPath.parse('Sub/c.md'));

      final Map<VaultPath, NoteState> states =
          (await w.updater().review()).single.states;
      expect(states[VaultPath.parse('a.md')], NoteState.changedElsewhere);
      expect(states[VaultPath.parse('Sub/c.md')], NoteState.missing);
      expect(states[VaultPath.parse('b.md')], NoteState.original);

      final LinkUpdateReport report = await w.updater().finish('update-1');
      expect(w.textOf('a.md'), 'edited elsewhere\n');
      expect(w.disk.files.containsKey(VaultPath.parse('Sub/c.md')), isFalse);
      expect(w.stateOf('b.md'), 'updated');
      expect(
        <String, NoteOutcome?>{
          for (final JournalEntry e in report.journal.entries)
            '${e.path}': e.outcome,
        },
        <String, NoteOutcome?>{
          'Sub/c.md': NoteOutcome.missing,
          'a.md': NoteOutcome.changedElsewhere,
          'b.md': NoteOutcome.updated,
        },
      );
    });
  });

  group('failures', () {
    test('a note that cannot be written is reported; the rest go on, '
        'and finishing later completes it', () async {
      final _World w = world();
      w.disk.failWrites.add(VaultPath.parse('a.md'));

      final LinkUpdateReport report = await w.updater().apply(await w.plan());

      expect(w.stateOf('a.md'), 'original');
      expect(w.stateOf('b.md'), 'updated');
      final JournalEntry a = report.failed.single;
      expect('${a.path}', 'a.md');
      expect(a.outcome, NoteOutcome.writeFailed);
      expect(a.detail, contains('Disk full'));

      w.disk.failWrites.clear();
      final LinkUpdateReport finished = await w.updater().finish('update-1');
      expect(w.states, _all('updated'));
      expect(finished.failed, isEmpty);
    });

    test(
      'a journal that cannot be saved stops the update before any note',
      () async {
        final _World w = world();
        w.journals.failSaves = true;
        await expectLater(
          w.updater().apply(await w.plan()),
          throwsA(
            isA<LinkUpdateRefused>().having(
              (LinkUpdateRefused r) => r.message,
              'message',
              contains('No note was changed'),
            ),
          ),
        );
        expect(w.states, _all('original'));
        expect(w.disk.writeCount, 0);
      },
    );

    test('a result that cannot be recorded shows as interrupted, and '
        'finishing writes nothing more', () async {
      final _World w = world();
      final LinkUpdateReport report = await w
          .updater(
            checkpoint: (String step) async {
              if (step == 'journal:applied') {
                w.journals.failSaves = true;
              }
            },
          )
          .apply(await w.plan());
      expect(report.problem, 'Disk full.');
      expect(w.states, _all('updated'));

      w.journals.failSaves = false;
      expect((await w.updater().review()).single.awaitsDecision, isTrue);
      final int writes = w.disk.writeCount;
      final LinkUpdateReport finished = await w.updater().finish('update-1');
      expect(w.disk.writeCount, writes);
      expect(
        finished.journal.entries.map((JournalEntry e) => e.outcome),
        everyElement(NoteOutcome.alreadyUpdated),
      );
    });

    test('an entry whose record does not add up is never written', () async {
      final _World w = world();
      final JournalEntry wrong = JournalEntry(
        path: VaultPath.parse('a.md'),
        original: w.disk.files[VaultPath.parse('a.md')]!,
        edits: const <TargetEdit>[
          TargetEdit(start: 2, end: 6, oldTarget: 'Plan', newTarget: 'Roadmap'),
        ],
        updatedHash: hashOf(_bytes('something else')),
      );
      await w.journals.save(
        LinkUpdateJournal(
          id: 'update-9',
          vault: 'v1',
          created: DateTime.utc(2026),
          description: 'x',
          status: JournalStatus.applying,
          entries: <JournalEntry>[wrong],
        ),
      );
      final LinkUpdateReport report = await w.updater().finish('update-9');
      expect(report.journal.entries.single.outcome, NoteOutcome.damaged);
      expect(w.stateOf('a.md'), 'original');
    });
  });

  group('a directory sync that fails', () {
    tearDown(() => _Journals.failSyncs = false);

    test('stops an update before any note is written', () async {
      final _World w = world();
      final LinkUpdatePlan plan = await w.plan();
      _Journals.failSyncs = true;

      await expectLater(
        w.updater().apply(plan),
        throwsA(
          isA<LinkUpdateRefused>().having(
            (LinkUpdateRefused r) => r.message,
            'message',
            // The first sync to fail is the new folder's, in a new vault.
            contains('No note was changed'),
          ),
        ),
      );
      expect(w.disk.writeCount, 0);
      expect(w.states, _all('original'));
      expect(await w.updater().review(), isEmpty, reason: 'not left active');
    });

    for (final String action in <String>['finish', 'undo']) {
      test('stops $action before any note is written', () async {
        final _World w = world();
        await expectLater(
          w.updater(checkpoint: _crashAt(7, <String>[])).apply(await w.plan()),
          throwsA(isA<SimulatedCrash>()),
        );
        final Map<String, String> before = w.states;
        final int writes = w.disk.writeCount;
        _Journals.failSyncs = true;

        final LinkUpdater u = w.updater();
        await expectLater(
          action == 'finish' ? u.finish('update-1') : u.undo('update-1'),
          throwsA(isA<LinkUpdateRefused>()),
        );
        expect(w.disk.writeCount, writes);
        expect(w.states, before);
        expect((await w.updater().review()).single.awaitsDecision, isTrue);

        _Journals.failSyncs = false;
        await (action == 'finish' ? u.finish('update-1') : u.undo('update-1'));
        expect(w.states, _all(action == 'finish' ? 'updated' : 'original'));
      });
    }
  });

  group('a journal flush that fails', () {
    tearDown(() => _Journals.failFlushes = false);

    test('stops an update before any note is written', () async {
      final _World w = world();
      final LinkUpdatePlan plan = await w.plan();
      _Journals.failFlushes = true;

      await expectLater(
        w.updater().apply(plan),
        throwsA(
          isA<LinkUpdateRefused>().having(
            (LinkUpdateRefused r) => r.message,
            'message',
            allOf(
              contains('could not be saved'),
              contains('No note was changed'),
            ),
          ),
        ),
      );
      expect(w.disk.writeCount, 0);
      expect(w.states, _all('original'));
      expect(w.journalFiles, isEmpty, reason: 'nothing published, no temp');
      expect(await w.updater().review(), isEmpty);
    });

    for (final String action in <String>['finish', 'undo']) {
      test('stops $action before any note is written', () async {
        final _World w = world();
        final LinkUpdatePlan plan = await w.plan();
        // Interrupted after Sub/c.md and a.md were updated.
        await expectLater(
          w.updater(checkpoint: _crashAt(7, <String>[])).apply(plan),
          throwsA(isA<SimulatedCrash>()),
        );
        final Map<String, String> before = w.states;
        final int writes = w.disk.writeCount;
        final List<String> stored = w.journalFiles;
        final String journalBefore = File(
          p.join(w.journals.root.path, stored.single),
        ).readAsStringSync();
        _Journals.failFlushes = true;

        final LinkUpdater u = w.updater();
        await expectLater(
          action == 'finish' ? u.finish('update-1') : u.undo('update-1'),
          throwsA(isA<LinkUpdateRefused>()),
        );
        expect(w.disk.writeCount, writes);
        expect(w.states, before);
        expect(w.journalFiles, stored);
        expect(
          File(p.join(w.journals.root.path, stored.single)).readAsStringSync(),
          journalBefore,
          reason: 'the earlier record is intact',
        );

        _Journals.failFlushes = false;
        await (action == 'finish' ? u.finish('update-1') : u.undo('update-1'));
        expect(w.states, _all(action == 'finish' ? 'updated' : 'original'));
      });
    }

    test('after the notes, it is reported and the update shows as '
        'interrupted', () async {
      final _World w = world();
      final LinkUpdateReport report = await w
          .updater(
            checkpoint: (String step) async {
              if (step == 'journal:applied') {
                _Journals.failFlushes = true;
              }
            },
          )
          .apply(await w.plan());
      expect(report.problem, contains('could not be saved'));
      expect(w.states, _all('updated'));
      _Journals.failFlushes = false;
      expect((await w.updater().review()).single.awaitsDecision, isTrue);
    });
  });

  group('interrupted and unreadable journals', () {
    test('an interrupted update blocks a new one until decided', () async {
      final _World w = world();
      final LinkUpdatePlan plan = await w.plan();
      await expectLater(
        w.updater(checkpoint: _crashAt(4, <String>[])).apply(plan),
        throwsA(isA<SimulatedCrash>()),
      );
      await expectLater(
        w.updater().apply(await w.plan()),
        throwsA(isA<LinkUpdateRefused>()),
      );
      await w.updater().finish('update-1');
      // An applied update does not block a new one.
      final LinkUpdateReport next = await w.updater().apply(
        await w.updater().plan(
          description: 'Rename Roadmap to Plan',
          notes: <VaultPath>[VaultPath.parse('a.md')],
          newTargetOf: (VaultPath n, LocatedWikiLink l) =>
              l.parts.target == 'Roadmap' ? 'Plan' : null,
        ),
      );
      expect(next.recorded, isTrue);
      expect(w.stateOf('a.md'), 'original');
    });

    test('an unreadable journal is listed, never acted on, and can be '
        'dismissed', () async {
      final _World w = world();
      final File damaged = File(p.join(w.journals.root.path, 'v1', 'x.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{"format":1,"checksum":"0","body":"{}"}');

      final PendingLinkUpdate pending = (await w.updater().review()).single;
      expect(pending.stored, isA<UnreadableJournal>());
      expect(pending.awaitsDecision, isTrue);
      expect(pending.dismissDiscardsOriginals, isTrue);
      await expectLater(
        w.updater().finish('x'),
        throwsA(isA<LinkUpdateRefused>()),
      );
      await expectLater(
        w.updater().apply(await w.plan()),
        throwsA(isA<LinkUpdateRefused>()),
      );
      expect(w.disk.writeCount, 0);

      final String? keptAt = await w.updater().dismiss('x');
      expect(damaged.existsSync(), isFalse);
      expect(
        File(keptAt!).readAsStringSync(),
        '{"format":1,"checksum":"0","body":"{}"}',
        reason: 'moved aside unchanged, not deleted',
      );
      expect(await w.updater().review(), isEmpty);
    });

    test('a record that cannot be moved aside stays active and keeps '
        'blocking', () async {
      final _World w = world();
      final File damaged = File(p.join(w.journals.root.path, 'v1', 'x.json'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[0xFF, 0x00]);
      _Journals.failRemovals = true;
      addTearDown(() => _Journals.failRemovals = false);

      await expectLater(
        w.updater().dismiss('x'),
        throwsA(isA<JournalWriteFailed>()),
      );

      expect(damaged.readAsBytesSync(), <int>[0xFF, 0x00]);
      expect((await w.updater().review()).single.awaitsDecision, isTrue);
      await expectLater(
        w.updater().apply(await w.plan()),
        throwsA(isA<LinkUpdateRefused>()),
      );
      expect(w.disk.writeCount, 0);
    });

    test('a temporary file left by an interrupted journal write is ignored '
        'and removed', () async {
      final _World w = world();
      final File leftover =
          File(
              p.join(
                w.journals.root.path,
                'v1',
                'update-1.json.1a2b.plumo-tmp',
              ),
            )
            ..createSync(recursive: true)
            ..writeAsStringSync('{"partial');

      expect(await w.updater().review(), isEmpty);
      expect(leftover.existsSync(), isFalse);
    });
  });

  test('open notes that cannot be saved are left out and reported', () async {
    final _World w = world();
    w.open.refuse[VaultPath.parse('b.md')] =
        'It has unsaved changes that could not be saved.';

    final LinkUpdateReport report = await w.updater().apply(await w.plan());

    expect(w.stateOf('b.md'), 'original');
    expect(w.stateOf('a.md'), 'updated');
    expect(report.journal.excluded.single.path, VaultPath.parse('b.md'));
    expect(w.open.writtenNotes, isNot(contains(VaultPath.parse('b.md'))));
  });
}

int _worlds = 0;
