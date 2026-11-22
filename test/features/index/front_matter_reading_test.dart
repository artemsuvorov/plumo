// How a front-matter block changes the reading of a note (ADR-019,
// section 6), as before/after pairs against the reading until ADR-019,
// when the block was ordinary Markdown: a rule, a setext heading, and
// links that counted.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/index/application/derive_indexed_note.dart';
import 'package:plumo/features/index/domain/indexed_note.dart';
import 'package:plumo/features/links/application/link_update_plan.dart';
import 'package:plumo/features/markdown/data/markdown_package_parser.dart';
import 'package:plumo/features/markdown/domain/wiki_link_locator.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../support/markdown_outline.dart';

final VaultPath _path = VaultPath.parse('A.md');

IndexedNote _derive(String text) =>
    deriveIndexedNote(_path, utf8.encode(text), modified: 0);

List<String> _headings(String text) => <String>[
  for (final IndexedHeading heading in _derive(text).headings) heading.text,
];

/// Each link's text at its stored range, which must be the whole link.
List<String> _links(String text) => <String>[
  for (final IndexedLink link in _derive(text).links)
    text.substring(link.start!, link.end!),
];

String? _renamePlan(VaultPath note, LocatedWikiLink link) =>
    link.parts.target == 'Plan' ? 'Roadmap' : null;

void main() {
  group('the parser', () {
    test('no longer reads the block as a rule and a heading', () {
      // After a blank line the same lines are not front matter, so they
      // read as every --- block did before ADR-019.
      expect(
        outlineOf(parseMarkdown('\n---\ntitle: x\n---\n# H\n')),
        'rule\nh2 title: x\nh1 H',
      );
      expect(outlineOf(parseMarkdown('---\ntitle: x\n---\n# H\n')), 'h1 H');
    });

    test('reads an unclosed block as before', () {
      expect(
        outlineOf(parseMarkdown('---\ntitle: x\n\n# H\n')),
        'rule\np title: x\nh1 H',
      );
    });
  });

  group('headings', () {
    test('the block is no heading source', () {
      // Before: 'title: x' was a setext heading, with an anchor.
      expect(_headings('---\ntitle: x\n---\n# Real\n'), <String>['Real']);
    });

    test('a malformed or empty block is no heading source either', () {
      expect(_headings('---\n: : [\n---\n# Real\n'), <String>['Real']);
      expect(_headings('---\n---\n# Real\n'), <String>['Real']);
    });

    test('heading positions are in the whole text', () {
      const String text = '---\na: \u{1D49C}\u{1F600}\n---\n\n# Real\n## Two\n';
      expect(locateHeadingStarts(text, 2), <int>[
        text.indexOf('# Real'),
        text.indexOf('## Two'),
      ]);
    });
  });

  group('links', () {
    test('links in the block are not links, so not backlinks', () {
      expect(_links('---\nrelated: "[[Plan]]"\n---\nSee [[Plan]].\n'), <String>[
        '[[Plan]]',
      ]);
      final IndexedNote note = _derive('---\nrelated: [[X]]\n---\nBody\n');
      expect(note.links, isEmpty);
    });

    test('body link ranges are exact after non-ASCII front matter', () {
      const String text =
          '---\n\u{41F}\u{440}\u{438}: \u{1D49C}\u{1F600} [[X]]\n'
          'name: cafe\u{301}\n---\n'
          '\u{1F600} [[Plan#\u{1D49C}|\u{41F}]] and [[B]]\n';
      expect(_links(text), <String>['[[Plan#\u{1D49C}|\u{41F}]]', '[[B]]']);
      final IndexedLink first = _derive(text).links.first;
      expect(first.start, text.indexOf('[[Plan'));
    });

    test('an unclosed block still holds links, as before', () {
      expect(_links('---\nrelated: "[[Plan]]"\n'), <String>['[[Plan]]']);
    });
  });

  test('inline tags in the block are not tags', () {
    // A YAML comment line looks like a heading with a tag.
    const String text = '---\n# note #x\ntags: [y]\n---\n#z\n';
    expect(locateTags(text).map((LocatedTag t) => t.tag.name), <String>['z']);
  });

  test('the block stays in the searchable text', () {
    const String text = '---\nstatus: draft\n---\nBody\n';
    expect(_derive(text).text, text);
  });

  group('link updates', () {
    test('rewrite body links and leave the block byte for byte', () {
      const String block = '---\nrelated: "[[Plan]]"  # keep\n---\n';
      const String text = '${block}See [[Plan]].\n';
      final PlannedNote planned =
          planNote(_path, Uint8List.fromList(utf8.encode(text)), _renamePlan)!
              as PlannedNote;
      expect(utf8.decode(planned.entry.updated!), '${block}See [[Roadmap]].\n');
    });

    test('keep a BOM and CRLF file byte for byte outside the target', () {
      final List<int> block = <int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('---\r\nrelated: [[Plan]]\r\n\u{1D49C}: x\r\n---\r\n'),
      ];
      final Uint8List bytes = Uint8List.fromList(<int>[
        ...block,
        ...utf8.encode('\u{1F600} [[Plan]]\r\n'),
      ]);
      final PlannedNote planned =
          planNote(_path, bytes, _renamePlan)! as PlannedNote;
      final Uint8List updated = planned.entry.updated!;
      expect(updated.sublist(0, block.length), block);
      expect(
        updated.sublist(block.length),
        utf8.encode('\u{1F600} [[Roadmap]]\r\n'),
      );
    });

    test('find nothing to change when only the block names the target', () {
      final Object? result = planNote(
        _path,
        Uint8List.fromList(utf8.encode('---\nrelated: [[Plan]]\n---\nBody\n')),
        _renamePlan,
      );
      expect(result, isNull);
    });
  });
}
