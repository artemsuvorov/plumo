import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/links/application/link_update_plan.dart';
import 'package:plumo/features/links/application/relocated_links.dart';
import 'package:plumo/features/links/domain/link_resolution.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

VaultPath _p(String path) => VaultPath.parse(path);

/// The text of [source] (a path after the move) once the move's affected
/// links are updated, or null when none is affected.
String? _updated(Relocation r, String source, String text) {
  final Object? planned = planNote(
    _p(source),
    Uint8List.fromList(utf8.encode(text)),
    relocatedTargets(r),
  );
  if (planned == null) {
    return null;
  }
  expect(planned, isA<PlannedNote>());
  return utf8.decode((planned as PlannedNote).entry.updated!);
}

Relocation _move(String from, String to, List<String> notes) => Relocation(
  from: _p(from),
  to: _p(to),
  notesBefore: <VaultPath>[for (final String n in notes) _p(n)],
);

void main() {
  group('renaming a note', () {
    final Relocation r = _move('Work/Plan.md', 'Work/Roadmap.md', <String>[
      'Work/Plan.md',
      'Notes.md',
      'Other/Ideas.md',
    ]);

    test('rewrites the target of every link that led to it', () {
      expect(
        _updated(
          r,
          'Notes.md',
          '[[Plan]] [[plan.md]] [[Plan#Goals|g]] [[Work/Plan]] [[Ideas]] '
              '`[[Plan]]`\n',
        ),
        '[[Roadmap]] [[Roadmap.md]] [[Roadmap#Goals|g]] [[Roadmap]] '
        '[[Ideas]] `[[Plan]]`\n',
      );
    });

    test('a link that did not lead to it alone is left', () {
      final Relocation two = _move('A/Plan.md', 'A/Roadmap.md', <String>[
        'A/Plan.md',
        'B/Plan.md',
        'Notes.md',
      ]);
      // Ambiguous before; B/Plan still matches the path link.
      expect(_updated(two, 'Notes.md', '[[Plan]] [[B/Plan]]\n'), isNull);
      expect(_updated(two, 'Notes.md', '[[A/Plan]]\n'), '[[Roadmap]]\n');
    });

    test(
      'a title that is now taken elsewhere gets the shortest unique path',
      () {
        final Relocation clash = _move('A/Plan.md', 'A/Roadmap.md', <String>[
          'A/Plan.md',
          'B/Roadmap.md',
          'Notes.md',
        ]);
        expect(_updated(clash, 'Notes.md', '[[Plan]]\n'), '[[A/Roadmap]]\n');
      },
    );

    test('changing only the case breaks nothing', () {
      final Relocation c = _move('Plan.md', 'plan.md', <String>[
        'Plan.md',
        'Notes.md',
      ]);
      expect(_updated(c, 'Notes.md', '[[Plan]] [[PLAN.md]]\n'), isNull);
    });

    test('a link that only now resolves is not rewritten', () {
      expect(_updated(r, 'Notes.md', '[[Roadmap]]\n'), isNull);
    });

    test('a link in the renamed note to itself is updated', () {
      expect(
        _updated(r, 'Work/Roadmap.md', 'See [[Plan#Top]] and [[#Top]].\n'),
        'See [[Roadmap#Top]] and [[#Top]].\n',
      );
    });
  });

  group('moving', () {
    test('a uniquely named note keeps its title links; path links get the '
        'title', () {
      final Relocation r = _move('Work/Plan.md', 'Archive/Plan.md', <String>[
        'Work/Plan.md',
        'Notes.md',
      ]);
      expect(_updated(r, 'Notes.md', '[[Plan]]\n'), isNull);
      expect(_updated(r, 'Notes.md', '[[Work/Plan|p]]\n'), '[[Plan|p]]\n');
    });

    test('a folder: path links follow it, also from notes inside it', () {
      final Relocation r = _move('Work', 'Projects', <String>[
        'Work/Plan.md',
        'Work/Sub/Plan.md',
        'Notes.md',
      ]);
      expect(r.moved, <VaultPath, VaultPath>{
        _p('Work/Plan.md'): _p('Projects/Plan.md'),
        _p('Work/Sub/Plan.md'): _p('Projects/Sub/Plan.md'),
      });
      expect(
        _updated(r, 'Notes.md', '[[Work/Plan]] [[Work/Sub/Plan.md]]\n'),
        '[[Projects/Plan]] [[Sub/Plan.md]]\n',
      );
      expect(
        _updated(r, 'Projects/Sub/Plan.md', '[[Work/Plan]]\n'),
        '[[Projects/Plan]]\n',
      );
    });
  });

  test('the full path is used when nothing shorter is unique', () {
    final NoteLinkResolver resolver = NoteLinkResolver(<VaultPath>[
      _p('A/X/Plan.md'),
      _p('B/X/Plan.md'),
    ]);
    expect(
      newLinkTarget(_p('A/X/Plan.md'), from: _p('n.md'), resolver: resolver),
      'A/X/Plan',
    );
  });

  test('no target leads to a note whose name collides in case', () {
    final NoteLinkResolver resolver = NoteLinkResolver(<VaultPath>[
      _p('A/Plan.md'),
      _p('A/plan.md'),
    ]);
    expect(
      newLinkTarget(_p('A/Plan.md'), from: _p('n.md'), resolver: resolver),
      isNull,
    );
  });

  test('candidates are the index\'s sources, by their new paths', () {
    final Relocation r = Relocation(
      from: _p('Work'),
      to: _p('Projects'),
      notesBefore: <VaultPath>[_p('Work/Plan.md'), _p('a.md'), _p('b.md')],
      candidatesBefore: <VaultPath>[
        _p('b.md'),
        _p('Work/Plan.md'),
        _p('gone.md'),
      ],
    );
    expect(r.candidates, <VaultPath>[_p('Projects/Plan.md'), _p('b.md')]);
    expect(
      _move('Work', 'Projects', <String>['Work/Plan.md', 'a.md']).candidates,
      <VaultPath>[_p('Projects/Plan.md'), _p('a.md')],
    );
  });

  test('descriptions name the change', () {
    expect(
      _move('W/Plan.md', 'W/Roadmap.md', <String>[]).description,
      'Rename "Plan" to "Roadmap"',
    );
    expect(
      _move('W/Plan.md', 'Plan.md', <String>[]).description,
      'Move "Plan" to the vault',
    );
    expect(_move('W', 'A/W', <String>[]).description, 'Move "W" to A');
  });
}
