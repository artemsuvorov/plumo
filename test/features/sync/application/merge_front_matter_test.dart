import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/sync/application/editor_merge.dart';
import 'package:plumo/features/sync/application/merge_front_matter.dart';

Uint8List _b(String s) => Uint8List.fromList(utf8.encode(s));

bool _accepted(String merged, String local, String remote) =>
    mergedFrontMatterAccepted(_b(merged), _b(local), _b(remote));

void main() {
  group('the front-matter rule (doc 16)', () {
    test('a note without front matter is always accepted', () {
      expect(_accepted('body\n', 'a\n', 'b\n'), isTrue);
    });

    test('a valid merged block is accepted', () {
      expect(
        _accepted(
          '---\na: 1\nb: 2\n---\n',
          '---\na: 1\n---\n',
          '---\nb: 2\n---\n',
        ),
        isTrue,
      );
    });

    test('a duplicate key the merge produced is refused', () {
      expect(
        _accepted(
          '---\nstatus: A\nx: 1\nstatus: B\n---\n',
          '---\nstatus: A\nx: 1\n---\n',
          '---\nx: 1\nstatus: B\n---\n',
        ),
        isFalse,
      );
    });

    test('a block exactly as one side wrote it is that side\'s, and kept', () {
      const String broken = '---\n: : :\n---\n';
      expect(
        _accepted(
          '${broken}merged body\n',
          '${broken}body\n',
          '---\n---\nbody\n',
        ),
        isTrue,
      );
    });

    test('an unclosed block where an input had one is refused', () {
      expect(
        _accepted(
          '---\na: 1\nbody\n',
          '---\na: 1\n---\nbody\n',
          '---\na: 1\n---\n',
        ),
        isFalse,
      );
    });

    test('bytes that are not UTF-8 have no front matter to break', () {
      expect(
        mergedFrontMatterAccepted(
          Uint8List.fromList(<int>[0xFF, 0xFE]),
          _b('a'),
          _b('b'),
        ),
        isTrue,
      );
    });
  });

  group('the merge for open notes', () {
    test('merges unsaved edits with what sync wrote', () {
      expect(
        utf8.decode(
          mergeUnsavedWithSync(
            _b('1\n2\n3\n'),
            _b('one\n2\n3\n'),
            _b('1\n2\nthree\n'),
          )!,
        ),
        'one\n2\nthree\n',
      );
    });

    test('gives no result when the user must choose', () {
      expect(
        mergeUnsavedWithSync(_b('1\n'), _b('mine\n'), _b('sync\n')),
        isNull,
      );
    });
  });
}
