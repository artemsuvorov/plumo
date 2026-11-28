import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/sync/domain/conflict_data.dart';

Uint8List _b(String s) => Uint8List.fromList(utf8.encode(s));

const String _vault = '0f8e2c1a-6b9d-4e3f-a1c2-7d5e9b3a4c10';

void main() {
  group('the conflict ID', () {
    test('is the same whichever side is local', () {
      final String x = conflictIdOf(
        vaultId: _vault,
        base: (path: 'Plan.md', hash: 'aa'),
        a: (op: SideOp.modified, path: 'Plan.md', hash: 'bb'),
        b: (op: SideOp.modified, path: 'Plan.md', hash: 'cc'),
      );
      final String y = conflictIdOf(
        vaultId: _vault,
        base: (path: 'Plan.md', hash: 'aa'),
        a: (op: SideOp.modified, path: 'Plan.md', hash: 'cc'),
        b: (op: SideOp.modified, path: 'Plan.md', hash: 'bb'),
      );
      expect(x, y);
      expect(x, matches(RegExp(r'^[0-9a-f]{64}$')));
    });

    test('differs for different conflicts, vaults, and rename results', () {
      String id({String vault = _vault, String hash = 'cc', String? to}) =>
          conflictIdOf(
            vaultId: vault,
            base: (path: 'Plan.md', hash: 'aa'),
            a: (op: SideOp.modified, path: 'Plan.md', hash: 'bb'),
            b: (
              op: to == null ? SideOp.modified : SideOp.renamed,
              path: to ?? 'Plan.md',
              hash: hash,
            ),
          );
      expect(id(), isNot(id(hash: 'dd')));
      expect(id(), isNot(id(vault: 'other')));
      expect(id(to: 'A.md'), isNot(id(to: 'B.md')));
    });
  });

  group('copy names', () {
    const String id =
        '3fa1c2b4d5e6f708192a3b4c5d6e7f80112233445566778899aabbccddeeff00';

    test('sit beside the note, with the fixed word and 12 hex', () {
      expect(
        copyPathOf('Ideas/Plan.md', id),
        'Ideas/Plan (conflict 3fa1c2b4d5e6).md',
      );
      expect(copyPathOf('Plan.md', id), 'Plan (conflict 3fa1c2b4d5e6).md');
      expect(looksLikeCopy('Ideas/Plan (conflict 3fa1c2b4d5e6).md'), isTrue);
      expect(looksLikeCopy('Ideas/Plan (conflicted).md'), isFalse);
    });

    test('a long name is cut at a code point and loses trailing dots and '
        'spaces', () {
      final String stem = '${'Ж' * 118}. ${'я' * 5}';
      final String copy = copyPathOf('$stem.md', id);

      expect(utf8.encode(copy).length, lessThanOrEqualTo(maxNameBytes));
      expect(copy.endsWith(' (conflict 3fa1c2b4d5e6).md'), isTrue);
      final String cut = copy.substring(0, copy.indexOf(' (conflict'));
      expect(cut.endsWith('.') || cut.endsWith(' '), isFalse);
      expect(stem.startsWith(cut), isTrue);
    });
  });

  group('placement and the record', () {
    ConflictWrites both(Version a, Version b) => conflictWritesOf(
      vaultId: _vault,
      kind: ConflictKind.bothModified,
      basePath: 'Plan.md',
      baseBytes: _b('base\n'),
      a: a,
      b: b,
    );

    final Version mine = (
      op: SideOp.modified,
      path: 'Plan.md',
      bytes: _b('mine\n'),
    );
    final Version theirs = (
      op: SideOp.modified,
      path: 'Plan.md',
      bytes: _b('theirs\n'),
    );

    test('two devices write the same files, byte for byte', () {
      final ConflictWrites x = both(mine, theirs);
      final ConflictWrites y = both(theirs, mine);

      expect(x.record.encode(), y.record.encode());
      expect(x.placedBytes, y.placedBytes);
      expect(x.copyBytes, y.copyBytes);
      expect(x.record.copy!.path, y.record.copy!.path);
      expect(x.objects.keys.toSet(), y.objects.keys.toSet());
      expect(x.objects, hasLength(3), reason: 'base and both versions');
    });

    test('the lower content hash is placed; the other is the copy', () {
      final ConflictWrites w = both(mine, theirs);
      final String hMine = contentHash(_b('mine\n'));
      final String hTheirs = contentHash(_b('theirs\n'));
      final String lower = hMine.compareTo(hTheirs) < 0 ? hMine : hTheirs;

      expect(w.record.placed, (path: 'Plan.md', hash: lower));
      expect(w.record.copy!.path, copyPathOf('Plan.md', w.record.conflictId));
    });

    test('the record has fixed bytes and reads back', () {
      final ConflictRecord r = both(mine, theirs).record;
      final Uint8List bytes = r.encode();

      expect(utf8.decode(bytes).endsWith('}\n'), isTrue);
      // Compact JSON: no space between tokens (values may hold spaces).
      expect(utf8.decode(bytes), isNot(contains('": ')));
      expect(utf8.decode(bytes), isNot(contains(', "')));
      final ConflictRecord back = ConflictRecord.decode(bytes);
      expect(back.encode(), bytes);
      expect(back.kind, ConflictKind.bothModified);
    });

    test('delete vs. edit keeps the edit at its path, with no copy', () {
      final ConflictWrites w = conflictWritesOf(
        vaultId: _vault,
        kind: ConflictKind.deleteVsEdit,
        basePath: 'Plan.md',
        baseBytes: _b('base\n'),
        a: (op: SideOp.deleted, path: null, bytes: null),
        b: (op: SideOp.modified, path: 'Plan.md', bytes: _b('edited\n')),
      );

      expect(w.record.copy, isNull);
      expect(w.copyBytes, isNull);
      expect(utf8.decode(w.placedBytes), 'edited\n');
      expect(w.record.placed.path, 'Plan.md');
      expect(w.objects, hasLength(2), reason: 'no object for the deletion');
    });

    test('rename vs. edit: the edit at the base path, the renamed version '
        'as a copy named after its destination', () {
      final ConflictWrites w = conflictWritesOf(
        vaultId: _vault,
        kind: ConflictKind.renameVsEdit,
        basePath: 'Plan.md',
        baseBytes: _b('base\n'),
        a: (op: SideOp.renamed, path: 'Roadmap.md', bytes: _b('renamed+\n')),
        b: (op: SideOp.modified, path: 'Plan.md', bytes: _b('edited\n')),
      );

      expect(w.record.placed.path, 'Plan.md');
      expect(
        w.record.copy!.path,
        copyPathOf('Roadmap.md', w.record.conflictId),
      );
      expect(w.deletions, <String>{'Roadmap.md'});
    });

    test('rename vs. rename: the destination that sorts first is placed', () {
      ConflictWrites of(Version a, Version b) => conflictWritesOf(
        vaultId: _vault,
        kind: ConflictKind.renameVsRename,
        basePath: 'Plan.md',
        baseBytes: _b('base\n'),
        a: a,
        b: b,
      );
      final Version toA = (op: SideOp.renamed, path: 'A.md', bytes: _b('a\n'));
      final Version toB = (op: SideOp.renamed, path: 'B.md', bytes: _b('b\n'));

      final ConflictWrites w = of(toB, toA);

      expect(w.record.placed.path, 'A.md');
      expect(w.record.copy!.path, copyPathOf('B.md', w.record.conflictId));
      expect(w.deletions, <String>{'B.md', 'Plan.md'});
      expect(of(toA, toB).record.encode(), w.record.encode());
    });
  });
}
