import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/search/application/note_catalog.dart';
import 'package:plumo/features/search/domain/title_search.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

import '../../support/vault_fakes.dart';

void main() {
  List<VaultPath> paths(List<String> all) => <VaultPath>[
    for (final String path in all) VaultPath.parse(path),
  ];

  group('matchTitles', () {
    final List<VaultPath> notes = paths(<String>[
      'Weekly review.md',
      'Journal/Review notes.md',
      'Projects/Plumo roadmap.md',
      'Inbox.md',
      'Projects/Preview ideas.md',
      'Review.md',
      'Киото поездка.md',
    ]);

    List<String> titles(String query) => <String>[
      for (final TitleMatch m in matchTitles(notes, query)) m.title,
    ];

    test('an empty query lists every note by title', () {
      expect(titles('  '), <String>[
        'Inbox',
        'Plumo roadmap',
        'Preview ideas',
        'Review',
        'Review notes',
        'Weekly review',
        'Киото поездка',
      ]);
    });

    test('exact titles, then prefixes, then word starts, then the rest', () {
      expect(titles('review'), <String>[
        'Review',
        'Review notes',
        'Weekly review',
        'Preview ideas',
      ]);
    });

    test('every word must match, in any order', () {
      expect(titles('notes rev'), <String>['Review notes']);
      expect(titles('roadmap zzz'), isEmpty);
    });

    test('folders are not searched; titles are', () {
      expect(titles('projects'), isEmpty);
      expect(titles('journal'), isEmpty);
    });

    test('ignores case, Cyrillic included', () {
      expect(titles('КИОТО'), <String>['Киото поездка']);
      expect(titles('поез'), <String>['Киото поездка']);
    });

    test('reports the matched parts for highlighting', () {
      final TitleMatch match = matchTitles(notes, 'rev wee').single;
      expect(match.title, 'Weekly review');
      expect(match.ranges, <(int, int)>[(0, 3), (7, 10)]);
      expect(match.note, VaultPath.parse('Weekly review.md'));
    });

    test('same titles in different folders are both kept, by path', () {
      final List<TitleMatch> found = matchTitles(
        paths(<String>['b/Plan.md', 'a/Plan.md']),
        'plan',
      );
      expect(
        <String>[for (final m in found) m.note.toString()],
        <String>['a/Plan.md', 'b/Plan.md'],
      );
    });
  });

  group('listNotes', () {
    test('walks every folder for Markdown notes, leaving out hidden '
        'entries', () async {
      final FakeVaultStorage storage = FakeVaultStorage()
        ..addFile('Top.md', '')
        ..addFile('image.png', '')
        ..addFolder('Projects')
        ..addFile('Projects/Plan.md', '')
        ..addFolder('Projects/Old')
        ..addFile('Projects/Old/Draft.md', '')
        ..addFolder('.git')
        ..addFile('.git/HEAD.md', '')
        ..addFile('.hidden.md', '');

      final List<String> found = <String>[
        for (final VaultPath note in await listNotes(storage)) note.toString(),
      ]..sort();

      expect(found, <String>[
        'Projects/Old/Draft.md',
        'Projects/Plan.md',
        'Top.md',
      ]);
    });
  });
}
