import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/links/application/link_update_plan.dart';
import 'package:plumo/features/links/domain/link_update.dart';
import 'package:plumo/features/markdown/domain/wiki_link_locator.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

final VaultPath _note = VaultPath.parse('Notes/A.md');

/// Plan, Plan.md and Notes/Plan become Roadmap (as written, plus .md).
String? _renamePlan(VaultPath note, LocatedWikiLink link) =>
    switch (link.parts.target) {
      'Plan' => 'Roadmap',
      'Plan.md' => 'Roadmap.md',
      'Notes/Plan' => 'Notes/Roadmap',
      _ => null,
    };

PlannedNote _planned(String text, [NewTargetOf choose = _renamePlan]) {
  final Object? result = planNote(_note, _bytes(text), choose);
  expect(result, isA<PlannedNote>());
  return result! as PlannedNote;
}

String _after(PlannedNote planned) => utf8.decode(planned.entry.updated!);

void main() {
  test('only the targets change; headings, labels, the rest stay', () {
    final PlannedNote planned = _planned(
      '# Links\n\n'
      '[[Plan]], [[Plan#Goals]], [[Plan|the plan]], [[ Plan ]], '
      '[[Plan.md]], [[Notes/Plan#A#B|x]], [[Other]], [[#Local]].\n',
    );

    expect(
      _after(planned),
      '# Links\n\n'
      '[[Roadmap]], [[Roadmap#Goals]], [[Roadmap|the plan]], [[ Roadmap ]], '
      '[[Roadmap.md]], [[Notes/Roadmap#A#B|x]], [[Other]], [[#Local]].\n',
    );
    expect(planned.entry.edits, hasLength(6));
    expect(
      planned.entry.originalHash,
      hashOf(
        _bytes(
          '# Links\n\n'
          '[[Plan]], [[Plan#Goals]], [[Plan|the plan]], [[ Plan ]], '
          '[[Plan.md]], [[Notes/Plan#A#B|x]], [[Other]], [[#Local]].\n',
        ),
      ),
    );
  });

  test('code, embeds, escapes, and Markdown links are never touched', () {
    const String text =
        '`[[Plan]]` ![[Plan]] \\[[Plan]] [[[Plan]]](x) [a](Plan)\n'
        '\n'
        '```\n'
        '[[Plan]]\n'
        '```\n'
        '\n'
        '    [[Plan]]\n'
        '\n'
        '[[Plan]]\n';
    final PlannedNote planned = _planned(text);
    expect(planned.entry.edits, hasLength(1));
    expect(
      _after(planned),
      '${text.substring(0, text.lastIndexOf('[[Plan]]'))}[[Roadmap]]\n',
    );
  });

  test('a link in a table keeps its escaped separator', () {
    final PlannedNote planned = _planned(
      '| a | b |\n|---|---|\n| [[Plan\\|label]] | x |\n',
    );
    expect(
      _after(planned),
      '| a | b |\n|---|---|\n| [[Roadmap\\|label]] | x |\n',
    );
  });

  test('a byte-order mark, CRLF and trailing spaces are kept', () {
    final Uint8List original = Uint8List.fromList(<int>[
      0xEF,
      0xBB,
      0xBF,
      ...utf8.encode('# T  \r\n\r\nSee [[Plan]].\t\r\n'),
    ]);
    final PlannedNote planned =
        planNote(_note, original, _renamePlan)! as PlannedNote;
    expect(planned.entry.updated, <int>[
      0xEF,
      0xBB,
      0xBF,
      ...utf8.encode('# T  \r\n\r\nSee [[Roadmap]].\t\r\n'),
    ]);
    expect(planned.entry.original, original);
  });

  test('the preview shows each link before and after, with its line', () {
    final PlannedNote planned = _planned(
      'one\r\ntwo [[Plan|p]]\r\n\r\n[[Plan#H]] and [[Other]]\r\n',
    );
    expect(planned.changes.map((LinkChange c) => c.toString()), <String>[
      '2: [[Plan|p]] -> [[Roadmap|p]]',
      '4: [[Plan#H]] -> [[Roadmap#H]]',
    ]);
  });

  test('a note with nothing to change has no entry', () {
    expect(
      planNote(_note, _bytes('[[Other]] and `[[Plan]]`\n'), _renamePlan),
      isNull,
    );
    expect(planNote(_note, _bytes(''), _renamePlan), isNull);
  });

  test('a note that is not UTF-8 is excluded', () {
    final Object? result = planNote(
      _note,
      Uint8List.fromList(<int>[0x5B, 0x5B, 0xFF, 0x5D, 0x5D]),
      _renamePlan,
    );
    expect(result, isA<ExcludedNote>());
    expect((result! as ExcludedNote).reason, 'It is not UTF-8 text.');
  });

  test('a new target that would change the link excludes the note', () {
    for (final String bad in <String>['A|B', 'A]]x', 'A#B', ' A']) {
      final Object? result = planNote(
        _note,
        _bytes('[[Plan]]\n'),
        (VaultPath n, LocatedWikiLink l) => bad,
      );
      expect(result, isA<ExcludedNote>(), reason: bad);
    }
  });

  test('the same note and choices always give the same plan', () {
    const String text = 'x [[Plan]] y [[Plan.md#H|l]]\n';
    final PlannedNote a = _planned(text);
    final PlannedNote b = _planned(text);
    expect(a.entry.edits, b.entry.edits);
    expect(a.entry.updatedHash, b.entry.updatedHash);
  });

  test('a plan lists notes in path order and counts links', () {
    final LinkUpdatePlan plan = LinkUpdatePlan(
      description: 'Rename Plan to Roadmap',
      notes: <PlannedNote>[
        planNote(
              VaultPath.parse('b.md'),
              _bytes('[[Plan]] [[Plan]]'),
              _renamePlan,
            )!
            as PlannedNote,
        planNote(VaultPath.parse('a.md'), _bytes('[[Plan]]'), _renamePlan)!
            as PlannedNote,
      ],
      excluded: const <ExcludedNote>[],
    );
    expect(plan.notes.map((PlannedNote n) => n.path.toString()), <String>[
      'a.md',
      'b.md',
    ]);
    expect(plan.linkCount, 3);
  });
}
