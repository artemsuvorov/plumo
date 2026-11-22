// M5 slice 5: divergence and conflict inputs from both candidates, on two
// independent device repositories.
//
// Each scenario: a local bare remote and two device clones, A and B. The
// changes on each device are made by command-line Git in its own process,
// in its own repository. A pushes to `main`; B's diverged work is pushed to
// a side branch so A can fetch it too. Then each device reads the
// divergence from its own point of view through each candidate's
// HistoryReader:
//   - the cases per note must be the expected ones (B's view is A's with
//     local and remote swapped);
//   - the conflict IDs must be the same on both devices;
//   - each side's changes must match `git diff --name-status -M` from
//     command-line Git;
//   - base, local, and remote bytes must match `git cat-file`.
// No merge is performed; no network or token is used.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:git_backend/history_readers.dart';
import 'package:git_backend/merge_inputs.dart';
import 'package:path/path.dart' as p;

import 'support/sandbox.dart';

const String vaultId = 'v7k2m9q4x1c8d5f3';

/// Long enough for rename detection to see the same note.
const String body =
    '# Title\n\nA paragraph long enough for rename detection to work.\n'
    'Another line, so the similarity score means something.\n'
    'And a third line for good measure.\n';

late Sandbox s;

final class Devices {
  Devices(this.a, this.b);
  final String a;
  final String b;
}

String git(String dir, List<String> args) => s.git(args, cwd: dir);

void commitAll(String dir, String message) {
  git(dir, <String>['add', '-A']);
  git(dir, <String>['commit', '-qm', message]);
}

Devices setUpDevices() {
  final String remote = p.join(s.dir('remote'), 'vault.git');
  s.git(<String>['init', '-q', '--bare', '-b', 'main', remote]);
  final String a = s.dir('deviceA');
  git(a, <String>['clone', '-q', remote, '.']);
  git(a, <String>['config', 'core.autocrlf', 'false']);
  write(a, 'Note.md', 'note\nline two\nline three\n');
  write(a, 'Plan.md', 'plan\n');
  write(a, 'Gone.md', 'gone soon\n');
  write(a, 'Ren.md', body);
  write(a, '.plumo/vault.json', '{"format": 1, "vaultId": "$vaultId"}\n');
  commitAll(a, 'base');
  git(a, <String>['push', '-q', 'origin', 'HEAD:main']);
  final String b = s.dir('deviceB');
  git(b, <String>['clone', '-q', remote, '.']);
  git(b, <String>['config', 'core.autocrlf', 'false']);
  return Devices(a, b);
}

void rm(String dir, String path) => git(dir, <String>['rm', '-q', path]);
void mv(String dir, String from, String to) {
  Directory(p.dirname(p.join(dir, to))).createSync(recursive: true);
  git(dir, <String>['mv', from, to]);
}

/// Applies the two sides, pushes A to main and B to a side branch, and
/// fetches on both devices.
void diverge(
  Devices d,
  void Function(String dir) onA,
  void Function(String dir) onB,
) {
  onA(d.a);
  commitAll(d.a, 'A');
  onB(d.b);
  commitAll(d.b, 'B');
  git(d.a, <String>['push', '-q', 'origin', 'HEAD:main']);
  // B's push to main would be refused as non-fast-forward: B's work goes to
  // a side branch, so that A can see it.
  git(d.b, <String>['push', '-q', 'origin', 'HEAD:refs/heads/b-side']);
  git(d.a, <String>['fetch', '-q', 'origin']);
  git(d.b, <String>['fetch', '-q', 'origin']);
}

typedef Reader = HistoryReader Function(String dir);

final Map<String, Reader> readers = <String, Reader>{
  'git2dart': Git2dartHistory.new,
  'git_dart': GitDartHistory.new,
};

void close(HistoryReader r) => switch (r) {
  Git2dartHistory() => r.close(),
  GitDartHistory() => r.close(),
  _ => null,
};

/// Both devices' views through one candidate.
({MergeInput a, MergeInput b}) views(Devices d, Reader make) {
  MergeInput view(String dir, String remoteRef) {
    final HistoryReader r = make(dir);
    try {
      return buildMergeInput(
        reader: r,
        vaultId: vaultId,
        local: r.revision('HEAD')!,
        remote: r.revision(remoteRef)!,
      );
    } finally {
      close(r);
    }
  }

  return (
    a: view(d.a, 'refs/remotes/origin/b-side'),
    b: view(d.b, 'refs/remotes/origin/main'),
  );
}

String keyOf(FileInput f) =>
    f.basePath ?? 'new:${f.local.path ?? f.remote.path}';

MergeCase swapped(MergeCase k) => switch (k) {
  MergeCase.localOnly => MergeCase.remoteOnly,
  MergeCase.remoteOnly => MergeCase.localOnly,
  _ => k,
};

/// The checks shared by every scenario.
void verify(Devices d, String candidate, Map<String, MergeCase> expectedFromA) {
  final ({MergeInput a, MergeInput b}) v = views(d, readers[candidate]!);
  expect(v.a.diverged, isTrue);
  expect(v.b.diverged, isTrue);
  expect(v.a.base!.id, v.b.base!.id);

  final Map<String, FileInput> fa = <String, FileInput>{
    for (final FileInput f in v.a.files) keyOf(f): f,
  };
  final Map<String, FileInput> fb = <String, FileInput>{
    for (final FileInput f in v.b.files) keyOf(f): f,
  };
  expect(
    fa.map((String k, FileInput f) => MapEntry<String, MergeCase>(k, f.kind)),
    expectedFromA,
    reason: 'A: ${v.a.files}',
  );
  expect(
    fb.map((String k, FileInput f) => MapEntry<String, MergeCase>(k, f.kind)),
    expectedFromA.map(
      (String k, MergeCase c) => MapEntry<String, MergeCase>(k, swapped(c)),
    ),
    reason: 'B: ${v.b.files}',
  );
  // Symmetric conflict IDs, and the roles swapped.
  for (final String k in fa.keys) {
    expect(fa[k]!.conflictId, fb[k]!.conflictId, reason: k);
    expect('${fa[k]!.local}', '${fb[k]!.remote}', reason: k);
    expect('${fa[k]!.remote}', '${fb[k]!.local}', reason: k);
    expect(fa[k]!.conflictId != null, fa[k]!.needsResolution, reason: k);
  }

  // Each side's changes as command-line Git sees them.
  final HistoryReader r = readers[candidate]!(d.a);
  try {
    for (final ({String ref, String label}) side
        in <({String ref, String label})>[
          (ref: 'HEAD', label: 'local'),
          (ref: 'refs/remotes/origin/b-side', label: 'remote'),
        ]) {
      final List<String> cli = lines(
        git(d.a, <String>[
          'diff',
          '--name-status',
          '-M',
          v.a.base!.id,
          side.ref,
        ]),
      ).map(_cliToNameStatus).toList()..sort();
      final List<String> lib =
          r
              .diff(v.a.base!, r.revision(side.ref)!)
              .map((TreeChange c) => c.nameStatus)
              .toList()
            ..sort();
      expect(lib, cli, reason: '$candidate ${side.label} changes');
    }
    // Bytes of every version, against command-line Git.
    for (final FileInput f in v.a.files) {
      for (final String? id in <String?>[
        f.baseBlob,
        f.local.blob,
        f.remote.blob,
      ]) {
        if (id == null) {
          continue;
        }
        final ProcessResult cat = Process.runSync(
          'git',
          <String>['cat-file', 'blob', id],
          workingDirectory: d.a,
          stdoutEncoding: null,
        );
        expect(r.blob(id), Uint8List.fromList(cat.stdout as List<int>));
      }
    }
  } finally {
    close(r);
  }
}

/// `R100\told\tnew` or `M\tpath` as TreeChange.nameStatus prints it.
String _cliToNameStatus(String line) {
  final List<String> f = line.split('\t');
  final String code = f[0].substring(0, 1);
  return code == 'R' ? 'R ${f[1]} -> ${f[2]}' : '$code ${f[1]}';
}

void main() {
  setUp(() => s = Sandbox());
  tearDown(() => s.dispose());

  for (final String candidate in readers.keys) {
    group(candidate, () {
      test('disjoint edits', () {
        final Devices d = setUpDevices();
        diverge(
          d,
          (String a) => write(a, 'Note.md', 'note\nline two\nline three\nA\n'),
          (String b) => write(b, 'Plan.md', 'plan\nB\n'),
        );
        verify(d, candidate, <String, MergeCase>{
          'Note.md': MergeCase.localOnly,
          'Plan.md': MergeCase.remoteOnly,
        });
      });

      test('overlapping edits of one note', () {
        final Devices d = setUpDevices();
        diverge(
          d,
          (String a) => write(a, 'Note.md', 'note\nline two: A\nline three\n'),
          (String b) => write(b, 'Note.md', 'note\nline two: B\nline three\n'),
        );
        verify(d, candidate, <String, MergeCase>{
          'Note.md': MergeCase.bothModified,
        });
      });

      test('the same edit on both devices', () {
        final Devices d = setUpDevices();
        void same(String dir) => write(dir, 'Note.md', 'note\nsame\n');
        diverge(d, same, same);
        verify(d, candidate, <String, MergeCase>{
          'Note.md': MergeCase.identical,
        });
      });

      test('delete here, edit there', () {
        final Devices d = setUpDevices();
        diverge(
          d,
          (String a) => rm(a, 'Gone.md'),
          (String b) => write(b, 'Gone.md', 'gone soon\nbut edited\n'),
        );
        verify(d, candidate, <String, MergeCase>{
          'Gone.md': MergeCase.deleteVsEdit,
        });
      });

      test('edit here, delete there', () {
        final Devices d = setUpDevices();
        diverge(
          d,
          (String a) => write(a, 'Gone.md', 'gone soon\nbut edited\n'),
          (String b) => rm(b, 'Gone.md'),
        );
        verify(d, candidate, <String, MergeCase>{
          'Gone.md': MergeCase.deleteVsEdit,
        });
      });

      test('deleted on both devices', () {
        final Devices d = setUpDevices();
        diverge(
          d,
          (String a) => rm(a, 'Gone.md'),
          (String b) => rm(b, 'Gone.md'),
        );
        verify(d, candidate, <String, MergeCase>{
          'Gone.md': MergeCase.identical,
        });
      });

      test('rename here, edit there', () {
        final Devices d = setUpDevices();
        diverge(
          d,
          (String a) => mv(a, 'Ren.md', 'Moved/Ren.md'),
          (String b) => write(b, 'Ren.md', '$body\nEdited on B.\n'),
        );
        verify(d, candidate, <String, MergeCase>{
          'Ren.md': MergeCase.renameVsEdit,
        });
      });

      test('renamed differently on each device', () {
        final Devices d = setUpDevices();
        diverge(
          d,
          (String a) => mv(a, 'Ren.md', 'From A.md'),
          (String b) => mv(b, 'Ren.md', 'From B.md'),
        );
        verify(d, candidate, <String, MergeCase>{
          'Ren.md': MergeCase.renameVsRename,
        });
      });

      test('added at one path on both devices', () {
        final Devices d = setUpDevices();
        diverge(
          d,
          (String a) => write(a, 'New.md', 'from A\n'),
          (String b) => write(b, 'New.md', 'from B\n'),
        );
        verify(d, candidate, <String, MergeCase>{
          'new:New.md': MergeCase.addVsAdd,
        });
      });

      test('several conflicts beside clean changes', () {
        final Devices d = setUpDevices();
        diverge(
          d,
          (String a) {
            write(a, 'Note.md', 'note\nline two: A\nline three\n');
            rm(a, 'Gone.md');
            write(a, 'Added on A.md', 'a\n');
          },
          (String b) {
            write(b, 'Note.md', 'note\nline two: B\nline three\n');
            write(b, 'Gone.md', 'gone soon\nbut edited\n');
            write(b, 'Plan.md', 'plan\nB\n');
          },
        );
        verify(d, candidate, <String, MergeCase>{
          'Gone.md': MergeCase.deleteVsEdit,
          'Note.md': MergeCase.bothModified,
          'Plan.md': MergeCase.remoteOnly,
          'new:Added on A.md': MergeCase.localOnly,
        });
      });

      test('no common history: nothing is mergeable', () {
        final Devices d = setUpDevices();
        // B starts an unrelated history (a reinitialized repository).
        final String fresh = s.dir('fresh');
        git(fresh, <String>['init', '-q', '-b', 'main']);
        write(fresh, 'Note.md', 'unrelated\n');
        commitAll(fresh, 'unrelated');
        git(fresh, <String>[
          'push',
          '-q',
          p.join(s.root.path, 'remote', 'vault.git'),
          'HEAD:refs/heads/b-side',
        ]);
        git(d.a, <String>['fetch', '-q', 'origin']);
        final HistoryReader r = readers[candidate]!(d.a);
        try {
          final MergeInput m = buildMergeInput(
            reader: r,
            vaultId: vaultId,
            local: r.revision('HEAD')!,
            remote: r.revision('refs/remotes/origin/b-side')!,
          );
          expect(m.base, isNull);
          expect(m.diverged, isFalse);
          expect(
            m.files.every((FileInput f) => f.kind == MergeCase.noBase),
            isTrue,
          );
          expect(m.files, isNotEmpty);
        } finally {
          close(r);
        }
      });
    });
  }

  test('conflict IDs differ between different conflicts', () {
    // Sanity check of the descriptor: two conflicts on one note with
    // different content must not share an ID.
    final Devices d1 = setUpDevices();
    diverge(
      d1,
      (String a) => write(a, 'Note.md', 'x\n'),
      (String b) => write(b, 'Note.md', 'y\n'),
    );
    final String id1 = views(
      d1,
      readers['git2dart']!,
    ).a.files.single.conflictId!;
    s.dispose();
    s = Sandbox();
    final Devices d2 = setUpDevices();
    diverge(
      d2,
      (String a) => write(a, 'Note.md', 'x\n'),
      (String b) => write(b, 'Note.md', 'z\n'),
    );
    final String id2 = views(
      d2,
      readers['git2dart']!,
    ).a.files.single.conflictId!;
    expect(id1, isNot(id2));
    expect(utf8.encode(id1).length, 64);
  });
}
