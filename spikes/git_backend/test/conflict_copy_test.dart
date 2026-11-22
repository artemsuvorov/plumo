// M5 slice 5: the conflict-copy prototype on independent device
// repositories.
//
//   1. Devices A and B edit one note differently. Each, on its own, reads
//      the conflict and resolves it as a copy (lib/conflict_copy.dart).
//   2. Their resolutions merge with command-line Git without a conflict:
//      the same record, the same copy, the same note. One logical copy.
//   3. A third device clones the result: the copy and its record arrive in
//      the same commit, and the copy is recognized by its record.
//   4. With Plumo's own NoteLinkResolver and wiki-link locator, the copy is
//      left out of link resolution and backlinks once copies are excluded;
//      without the exclusion it would be a link target and a backlink.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git_backend/conflict_copy.dart';
import 'package:git_backend/history_readers.dart';
import 'package:git_backend/layout2a.dart';
import 'package:git_backend/merge_inputs.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/index/domain/indexed_note.dart';
import 'package:plumo/features/links/domain/link_resolution.dart';
import 'package:plumo/features/markdown/domain/wiki_link_locator.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import 'support/sandbox.dart';

const String vaultId = 'v7k2m9q4x1c8d5f3';
late Sandbox s;

String git(String dir, List<String> args) => s.git(args, cwd: dir);

void commitAll(String dir, String message) {
  git(dir, <String>['add', '-A']);
  git(dir, <String>['commit', '-qm', message]);
}

/// Every note Plumo's index would hold, from a working tree.
List<VaultPath> notesIn(String root) =>
    <VaultPath>[
      for (final FileSystemEntity e in Directory(
        root,
      ).listSync(recursive: true))
        if (e is File)
          VaultPath.parse(p.relative(e.path, from: root).replaceAll(r'\', '/')),
    ].where(isIndexedNotePath).toList()..sort(
      (VaultPath a, VaultPath b) => '$a'.compareTo('$b'),
    );

/// Notes whose wiki links resolve to [target].
List<String> backlinksOf(String root, VaultPath target, List<VaultPath> notes) {
  final NoteLinkResolver resolver = NoteLinkResolver(notes);
  return <String>[
    for (final VaultPath n in notes)
      if (locateWikiLinks(
        File(p.joinAll(<String>[root, ...n.segments])).readAsStringSync(),
      ).any(
        (LocatedWikiLink l) =>
            switch (resolver.resolve(l.parts.target, from: n)) {
              ResolvedLink(:final VaultPath note) => note == target,
              _ => false,
            },
      ))
        '$n',
  ];
}

void main() {
  setUp(() => s = Sandbox());
  tearDown(() => s.dispose());

  for (final String candidate in <String>['git2dart', 'git_dart']) {
    test(
      '$candidate: one logical copy from two devices, excluded from links',
      () {
        HistoryReader open(String dir) => candidate == 'git2dart'
            ? Git2dartHistory(dir)
            : GitDartHistory(dir);
        void close(HistoryReader r) => switch (r) {
          Git2dartHistory() => r.close(),
          GitDartHistory() => r.close(),
          _ => null,
        };

        final String remote = p.join(s.dir('remote'), 'vault.git');
        s.git(<String>['init', '-q', '--bare', '-b', 'main', remote]);
        final String a = s.dir('deviceA');
        git(a, <String>['clone', '-q', remote, '.']);
        write(a, 'Note.md', 'note\nshared line\n');
        write(a, 'Plan.md', '# Plan\n');
        VaultIdentity(vaultId).write(a);
        commitAll(a, 'base');
        git(a, <String>['push', '-q', 'origin', 'HEAD:main']);
        final String b = s.dir('deviceB');
        git(b, <String>['clone', '-q', remote, '.']);

        // 1. Diverging edits; both versions link to Plan.
        write(a, 'Note.md', 'note\nshared line, edited on A. See [[Plan]].\n');
        commitAll(a, 'A');
        write(b, 'Note.md', 'note\nshared line, edited on B. See [[Plan]].\n');
        commitAll(b, 'B');
        git(a, <String>['push', '-q', 'origin', 'HEAD:main']);
        git(b, <String>['push', '-q', 'origin', 'HEAD:refs/heads/b-side']);
        git(a, <String>['fetch', '-q', 'origin']);
        git(b, <String>['fetch', '-q', 'origin']);

        ConflictCopy resolveOn(String dir, String remoteRef) {
          final HistoryReader r = open(dir);
          try {
            final MergeInput m = buildMergeInput(
              reader: r,
              vaultId: vaultId,
              local: r.revision('HEAD')!,
              remote: r.revision(remoteRef)!,
            );
            final FileInput f = m.files.single;
            expect(f.kind, MergeCase.bothModified);
            return writeConflictCopy(vaultRoot: dir, conflict: f, reader: r);
          } finally {
            close(r);
          }
        }

        final ConflictCopy onA = resolveOn(a, 'refs/remotes/origin/b-side');
        final ConflictCopy onB = resolveOn(b, 'refs/remotes/origin/main');
        expect(onA.conflictId, onB.conflictId);
        expect(onA.copy, onB.copy);
        expect(onA.recordBytes, onB.recordBytes);
        commitAll(a, 'A keeps both');
        commitAll(b, 'B keeps both');
        git(b, <String>[
          'push',
          '-q',
          'origin',
          'HEAD:refs/heads/b-side',
          '--force',
        ]);
        git(a, <String>['fetch', '-q', 'origin']);

        // 2. The two devices' resolutions merge cleanly: identical changes.
        final String merge = s.git(
          <String>['merge', '--no-edit', 'origin/b-side'],
          cwd: a,
          allowFail: true,
        );
        expect(merge, isNot(startsWith('ERROR')), reason: merge);
        expect(lines(git(a, <String>['status', '--porcelain'])), isEmpty);
        expect(
          lines(git(a, <String>['ls-files']))
              .where((String f) => f.contains('(conflict ')),
          <String>[onA.copy],
        );
        git(a, <String>['push', '-q', 'origin', 'HEAD:main']);

        // 3. A third device receives the copy and its record in one commit,
        // and recognizes the copy by the record.
        final String c = s.dir('deviceC');
        git(c, <String>['clone', '-q', remote, '.']);
        final String introducing = git(c, <String>[
          'log',
          '--format=%H',
          '--diff-filter=A',
          '--',
          onA.copy,
        ]).trim().split('\n').last;
        expect(
          lines(
            git(c, <String>['show', '--name-only', '--format=', introducing]),
          ),
          containsAll(<String>[
            ConflictCopy.recordPath(onA.conflictId),
            onA.copy,
          ]),
        );
        final Set<String> recorded = recordedConflictIds(c);
        final Set<String> shortIds = <String>{
          for (final String id in recorded) id.substring(0, 12),
        };
        expect(
          classifyCopy(
            path: onA.copy,
            recordedIds: shortIds,
            applyInProgress: false,
          ),
          CopyClass.conflictCopy,
        );
        expect(
          classifyCopy(
            path: 'Note.md',
            recordedIds: shortIds,
            applyInProgress: false,
          ),
          CopyClass.ordinary,
        );

        // 4. Links and backlinks, with Plumo's resolver and locator.
        final List<VaultPath> all = notesIn(c);
        final List<VaultPath> withoutCopies = all
            .where(
              (VaultPath n) =>
                  classifyCopy(
                    path: '$n',
                    recordedIds: shortIds,
                    applyInProgress: false,
                  ) !=
                  CopyClass.conflictCopy,
            )
            .toList();
        expect(all.map((VaultPath n) => '$n'), contains(onA.copy));
        expect(
          withoutCopies.map((VaultPath n) => '$n'),
          isNot(contains(onA.copy)),
        );

        final String copyTitle = p.posix.basenameWithoutExtension(onA.copy);
        final VaultPath from = VaultPath.parse('Plan.md');
        expect(
          NoteLinkResolver(all).resolve(copyTitle, from: from),
          isA<ResolvedLink>(),
        );
        expect(
          NoteLinkResolver(withoutCopies).resolve(copyTitle, from: from),
          isA<UnresolvedLink>(),
        );
        expect(
          NoteLinkResolver(withoutCopies).resolve('Note', from: from),
          isA<ResolvedLink>(),
        );
        final VaultPath plan = VaultPath.parse('Plan.md');
        expect(
          backlinksOf(c, plan, all),
          <String>[onA.copy, 'Note.md']..sort(),
        );
        expect(backlinksOf(c, plan, withoutCopies), <String>['Note.md']);
      },
    );
  }
}
