// M5 slice 6: working-tree ownership, on two independent device
// repositories.
//
// Device B (command-line Git) makes one-sided changes: an edit, a
// deletion, a rename into a new folder, and a new note with a byte-order
// mark and CRLF. Device A has a local commit of its own. On A:
//   - the merge input is read through a candidate;
//   - B's changes are applied through Plumo's SerializedVaultStorage in one
//     exclusive step (every expectation checked first, atomic writes,
//     changes reported for the index);
//   - the merge commit is built from the bytes Plumo wrote, with both
//     parents and no checkout.
// The resulting tree must equal `git merge-tree --write-tree` (command-line
// Git's merge of the same two commits, computed without a working tree),
// the working tree must be clean, and files sync did not touch must not
// have been rewritten.
//
// Open notes, with Plumo's NoteDocument: a note without unsaved edits
// reloads after the apply; a save made after the merge input was read
// stops the apply before anything is written; unsaved edits survive the
// apply and the document reports the file changed on disk.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:git_backend/history_readers.dart';
import 'package:git_backend/merge_committers.dart';
import 'package:git_backend/merge_inputs.dart';
import 'package:git_backend/sync_apply.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/notes/application/note_document.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/data/local_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault_change.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import 'support/sandbox.dart';

const String vaultId = 'v7k2m9q4x1c8d5f3';
const String body =
    '# Title\n\nA paragraph long enough for rename detection to work.\n'
    'Another line, so the similarity score means something.\n'
    'And a third line for good measure.\n';
final Uint8List bomCrlf = Uint8List.fromList(<int>[
  0xEF,
  0xBB,
  0xBF,
  ...utf8.encode('# New\r\nfrom B\r\n'),
]);

late Sandbox s;

String git(String dir, List<String> args) => s.git(args, cwd: dir);

void commitAll(String dir, String message) {
  git(dir, <String>['add', '-A']);
  git(dir, <String>['commit', '-qm', message]);
}

/// A: the vault Plumo owns. B: the other device. B's changes are on
/// origin/main; A has one local commit of its own.
({String a, String b}) setUpDivergence() {
  final String remote = p.join(s.dir('remote'), 'vault.git');
  s.git(<String>['init', '-q', '--bare', '-b', 'main', remote]);
  final String a = s.dir('deviceA');
  git(a, <String>['clone', '-q', remote, '.']);
  git(a, <String>['config', 'core.autocrlf', 'false']);
  write(a, 'Note.md', 'note\n');
  write(a, 'Plan.md', 'plan\n');
  write(a, 'Gone.md', 'gone soon\n');
  write(a, 'Ren.md', body);
  write(a, 'Untouched.md', 'untouched\n');
  commitAll(a, 'base');
  git(a, <String>['push', '-q', 'origin', 'HEAD:main']);
  final String b = s.dir('deviceB');
  git(b, <String>['clone', '-q', remote, '.']);
  git(b, <String>['config', 'core.autocrlf', 'false']);
  write(b, 'Plan.md', 'plan\nedited on B\n');
  git(b, <String>['rm', '-q', 'Gone.md']);
  Directory(p.join(b, 'Moved')).createSync();
  git(b, <String>['mv', 'Ren.md', 'Moved/Ren.md']);
  File(p.join(b, 'New.md')).writeAsBytesSync(bomCrlf);
  commitAll(b, 'B');
  git(b, <String>['push', '-q', 'origin', 'HEAD:main']);
  write(a, 'Note.md', 'note\nedited on A\n');
  commitAll(a, 'A');
  git(a, <String>['fetch', '-q', 'origin']);
  return (a: a, b: b);
}

HistoryReader readerFor(String candidate, String dir) =>
    candidate == 'git2dart' ? Git2dartHistory(dir) : GitDartHistory(dir);
MergeCommitter committerFor(String candidate, String dir) =>
    candidate == 'git2dart' ? Git2dartCommitter(dir) : GitDartCommitter(dir);
void closeReader(HistoryReader r) => switch (r) {
  Git2dartHistory() => r.close(),
  GitDartHistory() => r.close(),
  _ => null,
};

/// The merge input and the plan to apply B's side, read through [candidate].
({MergeInput input, ApplyPlan plan}) prepare(String candidate, String a) {
  final HistoryReader r = readerFor(candidate, a);
  try {
    final MergeInput input = buildMergeInput(
      reader: r,
      vaultId: vaultId,
      local: r.revision('HEAD')!,
      remote: r.revision('refs/remotes/origin/main')!,
    );
    return (input: input, plan: planApply(input, r));
  } finally {
    closeReader(r);
  }
}

DateTime mtime(String root, String path) =>
    File(p.join(root, path)).lastModifiedSync();

void main() {
  setUp(() => s = Sandbox());
  tearDown(() => s.dispose());

  for (final String candidate in <String>['git2dart', 'git_dart']) {
    group(candidate, () {
      test(
        'apply through Plumo storage, commit from the written bytes',
        () async {
          final ({String a, String b}) d = setUpDivergence();
          final ({MergeInput input, ApplyPlan plan}) prep = prepare(
            candidate,
            d.a,
          );
          expect(prep.input.diverged, isTrue);
          expect(prep.plan.deferred, isEmpty);
          expect(
            prep.plan.actions.map((FileAction x) => '$x').toList()..sort(),
            <String>[
              'delete Gone.md',
              'move Ren.md -> Moved/Ren.md',
              'write New.md',
              'write Plan.md',
            ],
          );

          final DateTime untouchedBefore = mtime(d.a, 'Untouched.md');
          final DateTime noteBefore = mtime(d.a, 'Note.md');
          await Future<void>.delayed(const Duration(milliseconds: 1100));

          final SerializedVaultStorage storage = SerializedVaultStorage(
            LocalVaultStorage(d.a),
          );
          final List<String> events = <String>[];
          final StreamSubscription<VaultChange> sub = storage.changes.listen(
            (VaultChange c) => events.add('$c'),
          );
          final ApplyOutcome out = await applyThroughPlumo(storage, prep.plan);
          await pumpEventQueue();
          await sub.cancel();
          expect(out, isA<Applied>());
          // ignore: avoid_print
          print('PLUMO_M5_APPLY $candidate changes: $events');
          expect(events.length, greaterThanOrEqualTo(4));

          final MergeCommitter c = committerFor(candidate, d.a);
          final String tree;
          try {
            tree = c.commitMerge(
              touched: prep.plan.touched,
              local: prep.input.local,
              remote: prep.input.remote,
              message: 'sync',
            );
          } finally {
            c.close();
          }
          final String gitsTree = git(d.a, <String>[
            'merge-tree',
            '--write-tree',
            prep.input.local.id,
            prep.input.remote.id,
          ]).trim().split('\n').first;
          expect(tree, gitsTree, reason: 'tree equals command-line Git merge');
          expect(git(d.a, <String>['rev-parse', 'HEAD^{tree}']).trim(), tree);
          expect(
            git(d.a, <String>[
              'rev-list',
              '--parents',
              '-n',
              '1',
              'HEAD',
            ]).trim().split(' ').skip(1),
            <String>[prep.input.local.id, prep.input.remote.id],
          );
          expect(lines(git(d.a, <String>['status', '--porcelain'])), isEmpty);
          final ProcessResult blob = Process.runSync(
            'git',
            <String>['cat-file', 'blob', 'HEAD:New.md'],
            workingDirectory: d.a,
            stdoutEncoding: null,
          );
          expect(Uint8List.fromList(blob.stdout as List<int>), bomCrlf);
          // Nothing sync did not need to touch was rewritten: no checkout.
          expect(mtime(d.a, 'Untouched.md'), untouchedBefore);
          expect(mtime(d.a, 'Note.md'), noteBefore);
        },
      );
    });
  }

  group('open notes (NoteDocument)', () {
    test('a note without unsaved edits reloads the applied content', () async {
      final ({String a, String b}) d = setUpDivergence();
      final SerializedVaultStorage storage = SerializedVaultStorage(
        LocalVaultStorage(d.a),
      );
      final NoteDocument plan = await NoteDocument.load(
        storage,
        VaultPath.parse('Plan.md'),
      );
      final ({MergeInput input, ApplyPlan plan}) prep = prepare(
        'git2dart',
        d.a,
      );
      expect(await applyThroughPlumo(storage, prep.plan), isA<Applied>());
      await plan.checkDisk();
      expect(plan.text, 'plan\nedited on B\n');
      expect(plan.state, isNot(SaveState.changedOnDisk));
      plan.dispose();
    });

    test('a save after the merge input was read stops the apply, nothing '
        'written', () async {
      final ({String a, String b}) d = setUpDivergence();
      final SerializedVaultStorage storage = SerializedVaultStorage(
        LocalVaultStorage(d.a),
      );
      final NoteDocument plan = await NoteDocument.load(
        storage,
        VaultPath.parse('Plan.md'),
        saveDelay: const Duration(hours: 1),
      );
      final ({MergeInput input, ApplyPlan plan}) prep = prepare(
        'git2dart',
        d.a,
      );
      // The user types and the note is saved before the apply step runs.
      plan.edit('plan\nedited on A while syncing\n');
      expect(await plan.flush(), isTrue);
      final ApplyOutcome out = await applyThroughPlumo(storage, prep.plan);
      // ignore: avoid_print
      print('PLUMO_M5_APPLY concurrent save: $out');
      expect(out, isA<NotApplied>());
      expect((out as NotApplied).path, 'Plan.md');
      // All or nothing: no other change was written either.
      expect(exists(d.a, 'Gone.md'), isTrue);
      expect(exists(d.a, 'New.md'), isFalse);
      expect(exists(d.a, 'Ren.md'), isTrue);
      expect(read(d.a, 'Plan.md'), 'plan\nedited on A while syncing\n');
      plan.dispose();
    });

    test(
      'unsaved edits survive the apply; the document reports the change',
      () async {
        final ({String a, String b}) d = setUpDivergence();
        final SerializedVaultStorage storage = SerializedVaultStorage(
          LocalVaultStorage(d.a),
        );
        final NoteDocument plan = await NoteDocument.load(
          storage,
          VaultPath.parse('Plan.md'),
          saveDelay: const Duration(hours: 1),
        );
        plan.edit('plan\nunsaved edit\n');
        final ({MergeInput input, ApplyPlan plan}) prep = prepare(
          'git2dart',
          d.a,
        );
        expect(await applyThroughPlumo(storage, prep.plan), isA<Applied>());
        await plan.checkDisk();
        expect(plan.state, SaveState.changedOnDisk);
        expect(plan.text, 'plan\nunsaved edit\n');
        expect(read(d.a, 'Plan.md'), 'plan\nedited on B\n');
        plan.dispose();
      },
    );
  });
}
