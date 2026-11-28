import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/domain/merge/three_way_merge.dart';

Uint8List _b(String s) => Uint8List.fromList(utf8.encode(s));

MergeResult _merge(String? base, String local, String remote) => threeWayMerge(
  MergeInput(
    path: 'n.md',
    base: base == null ? null : _b(base),
    local: _b(local),
    remote: _b(remote),
  ),
);

String _text(MergeResult r) => utf8.decode((r as CleanMerge).bytes);

void main() {
  group('the tiers', () {
    test('identical, one-sided, and no base', () {
      expect((_merge('a\n', 'b\n', 'b\n') as CleanMerge).rule, 'identical');
      expect(_text(_merge('a\n', 'a\n', 'b\n')), 'b\n');
      expect(_text(_merge('a\n', 'b\n', 'a\n')), 'b\n');
      expect(
        (_merge(null, 'a\n', 'b\n') as NeedsResolution).reason,
        MergeConflictReason.noBase,
      );
      expect(_merge(null, 'a\n', 'a\n'), isA<CleanMerge>());
    });

    test('changes separated by an unchanged line merge', () {
      expect(
        _text(_merge('1\n2\n3\n', 'one\n2\n3\n', '1\n2\nthree\n')),
        'one\n2\nthree\n',
      );
    });

    test('identical changes to the same lines are taken once', () {
      expect(
        _text(_merge('1\n2\n3\n', '1\nTWO\n3\n', '1\nTWO\n3\n')),
        '1\nTWO\n3\n',
      );
      expect(
        _text(
          _merge('1\n2\n3\n4\n5\n', 'one\n2\nX\n4\n5\n', '1\n2\nX\n4\nfive\n'),
        ),
        'one\n2\nX\n4\nfive\n',
      );
    });

    test('an identical change with more beside it on one side conflicts', () {
      // Remote's lines 2 and 3 form one hunk, which overlaps local's
      // change of line 2 with other lines: the owner's rule, conservative.
      expect(
        _merge('1\n2\n3\n4\n', 'one\n2\nX\n4\n', '1\n2\nX\nfour\n'),
        isA<NeedsResolution>(),
      );
    });
  });

  group('conflicts (owner, 2026-11-28)', () {
    test('overlapping changes conflict', () {
      final MergeResult r = _merge('1\n2\n3\n', '1\nA\n3\n', '1\nB\n3\n');
      expect(
        (r as NeedsResolution).reason,
        MergeConflictReason.overlappingChanges,
      );
      expect(r.regions, <ConflictRegion>[(baseStart: 1, baseEnd: 2)]);
    });

    test('changes that touch, with no unchanged line between, conflict', () {
      expect(
        _merge('1\n2\n3\n', 'A\n2\n3\n', '1\nB\n3\n'),
        isA<NeedsResolution>(),
      );
    });

    test('two additions at the same place conflict, in either order', () {
      expect(
        _merge('1\n2\n', '1\nA\n2\n', '1\nB\n2\n'),
        isA<NeedsResolution>(),
      );
      // Appends at the end of the file too (the strict append rule is M8).
      expect(_merge('1\n', '1\nA\n', '1\nB\n'), isA<NeedsResolution>());
    });

    test('an addition next to a change conflicts', () {
      expect(
        _merge('1\n2\n3\n', '1\nX\n2\n3\n', '1\nB\n3\n'),
        isA<NeedsResolution>(),
      );
    });

    test('a deleted line against an edited one conflicts', () {
      expect(
        _merge('1\n2\n3\n', '1\n3\n', '1\nB\n3\n'),
        isA<NeedsResolution>(),
      );
    });
  });

  group('bytes are exact', () {
    test('CRLF, LF, a missing final newline, and a BOM survive', () {
      final Uint8List base = Uint8List.fromList(<int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('title\r\nkeep\nlast'),
      ]);
      final Uint8List local = Uint8List.fromList(<int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('title\r\nkeep\nlast, local'),
      ]);
      final Uint8List remote = Uint8List.fromList(<int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('TITLE\r\nkeep\nlast'),
      ]);

      final MergeResult r = threeWayMerge(
        MergeInput(path: 'n.md', base: base, local: local, remote: remote),
      );

      expect((r as CleanMerge).bytes, <int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('TITLE\r\nkeep\nlast, local'),
      ]);
    });

    test('a line-ending change is a change of every line it touches', () {
      expect(
        _merge('a\nb\nc\n', 'a\r\nb\r\nc\r\n', 'a\nb\nC\n'),
        isA<NeedsResolution>(),
      );
    });

    test('Cyrillic and emoji are lines like any other', () {
      expect(
        _text(_merge('Тема\n—\n🙂\n', 'Тема!\n—\n🙂\n', 'Тема\n—\n🙂🙂\n')),
        'Тема!\n—\n🙂🙂\n',
      );
    });
  });

  test('front matter the merge broke is refused, never re-serialized', () {
    final MergeResult r = threeWayMerge(
      MergeInput(
        path: 'n.md',
        base: _b('---\na: 1\n---\nbody\n'),
        local: _b('---\na: 1\nstatus: x\n---\nbody\n'),
        remote: _b('---\nstatus: y\na: 1\n---\nbody\n'),
      ),
      frontMatter: (Uint8List merged, Uint8List l, Uint8List r) => false,
    );
    expect((r as NeedsResolution).reason, MergeConflictReason.frontMatter);
  });

  group('properties', () {
    final Random random = Random(20261128);

    List<String> randomLines(int n) => <String>[
      for (int i = 0; i < n; i++) 'line ${random.nextInt(1 << 20)}\n',
    ];

    /// Edits [lines] at the indexes in [at]: a change, a deletion, or an
    /// insertion after the line.
    List<String> edit(List<String> lines, Set<int> at, String tag) {
      final List<String> out = <String>[];
      for (int i = 0; i < lines.length; i++) {
        if (!at.contains(i)) {
          out.add(lines[i]);
          continue;
        }
        switch (random.nextInt(3)) {
          case 0:
            out.add('$tag changed $i\n');
          case 1:
            break;
          default:
            out
              ..add(lines[i])
              ..add('$tag added after $i\n');
        }
      }
      return out;
    }

    test('edits on both sides separated by unchanged lines always merge, '
        'and the result is the same whichever side is local', () {
      for (int round = 0; round < 300; round++) {
        final List<String> base = randomLines(6 + random.nextInt(30));
        // Edits only on every third line: at least one untouched line,
        // with no insertion after it, between any two edits.
        final Set<int> mine = <int>{};
        final Set<int> theirs = <int>{};
        for (int i = 0; i < base.length; i += 3) {
          if (random.nextBool()) {
            (random.nextBool() ? mine : theirs).add(i);
          }
        }
        final String b = base.join();
        final String l = edit(base, mine, 'L').join();
        final String r = edit(base, theirs, 'R').join();

        final MergeResult lr = _merge(b, l, r);
        final MergeResult rl = _merge(b, r, l);

        expect(lr, isA<CleanMerge>(), reason: 'round $round');
        expect(_text(lr), _text(rl), reason: 'round $round');
      }
    });

    test('any two edits give the same result or the same conflict in '
        'either order', () {
      for (int round = 0; round < 300; round++) {
        final List<String> base = randomLines(4 + random.nextInt(12));
        final Set<int> mine = <int>{
          for (int i = 0; i < 3; i++) random.nextInt(base.length),
        };
        final Set<int> theirs = <int>{
          for (int i = 0; i < 3; i++) random.nextInt(base.length),
        };
        final String b = base.join();
        final String l = edit(base, mine, 'L').join();
        final String r = edit(base, theirs, 'R').join();

        final MergeResult lr = _merge(b, l, r);
        final MergeResult rl = _merge(b, r, l);
        expect(lr.runtimeType, rl.runtimeType, reason: 'round $round');
        if (lr is CleanMerge) {
          expect(_text(lr), _text(rl), reason: 'round $round');
        } else {
          expect(
            (lr as NeedsResolution).regions,
            (rl as NeedsResolution).regions,
            reason: 'round $round',
          );
        }
      }
    });

    test('a long rewrite on both sides is bounded, and conflicts', () {
      final List<String> base = randomLines(6000);
      final String l = randomLines(6000).join();
      final String r = randomLines(6000).join();
      final Stopwatch watch = Stopwatch()..start();

      expect(_merge(base.join(), l, r), isA<NeedsResolution>());
      expect(watch.elapsed, lessThan(const Duration(seconds: 30)));
    });
  });

  group('git merge-file as a reference (host only)', () {
    bool hasGit() {
      try {
        return Process.runSync('git', <String>['--version']).exitCode == 0;
      } on ProcessException {
        return false;
      }
    }

    test('clean merges match git merge-file byte for byte', () {
      final Directory dir = Directory.systemTemp.createTempSync('plumo_m3_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final Random random = Random(7);
      int compared = 0;
      for (int round = 0; round < 200; round++) {
        final List<String> base = <String>[
          for (int i = 0; i < 12; i++) 'line $i ${random.nextInt(99)}\n',
        ];
        List<String> side(String tag, int from) => <String>[
          for (int i = 0; i < base.length; i++)
            (i % 4 == from && random.nextBool()) ? '$tag $i\n' : base[i],
        ];
        final String b = base.join();
        final String l = side('L', 0).join();
        final String r = side('R', 2).join();
        final MergeResult ours = _merge(b, l, r);
        File(p.join(dir.path, 'l')).writeAsStringSync(l);
        File(p.join(dir.path, 'b')).writeAsStringSync(b);
        File(p.join(dir.path, 'r')).writeAsStringSync(r);
        final ProcessResult git = Process.runSync('git', <String>[
          'merge-file',
          '-p',
          p.join(dir.path, 'l'),
          p.join(dir.path, 'b'),
          p.join(dir.path, 'r'),
        ]);
        // Where only one of the two merges, doc 16 and M6's rules decide:
        // git merges hunks that touch, which M6 refuses (owner,
        // 2026-11-28).
        if (git.exitCode == 0 && ours is CleanMerge) {
          expect(_text(ours), git.stdout, reason: 'round $round');
          compared++;
        }
      }
      expect(compared, greaterThan(50));
    }, skip: hasGit() ? false : 'command-line Git is not installed');
  });
}
