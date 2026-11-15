import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/notes/domain/entry_name.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

Matcher get _invalid => throwsA(isA<InvalidEntryName>());

void main() {
  group('noteFileNameFor', () {
    test('adds the .md extension to the trimmed title', () {
      expect(noteFileNameFor('Idea'), 'Idea.md');
      expect(noteFileNameFor('  Project plan  '), 'Project plan.md');
      expect(noteFileNameFor('Заметка 1'), 'Заметка 1.md');
      expect(noteFileNameFor('v1.2 notes'), 'v1.2 notes.md');
    });

    test('does not double an extension the user typed', () {
      expect(noteFileNameFor('Idea.md'), 'Idea.md');
      expect(noteFileNameFor('Idea.MD'), 'Idea.md');
      expect(noteFileNameFor('Idea .md'), 'Idea.md');
    });

    test('rejects empty titles', () {
      expect(() => noteFileNameFor(''), _invalid);
      expect(() => noteFileNameFor('   '), _invalid);
      expect(() => noteFileNameFor('.md'), _invalid);
    });

    test('rejects hidden names', () {
      expect(() => noteFileNameFor('.secret'), _invalid);
    });

    test('rejects characters Windows cannot store', () {
      for (final String title in <String>[
        'a/b',
        r'a\b',
        'what?',
        'a:b',
        'a*b',
        'a|b',
        '<a>',
        '"a"',
        'a\u0007b',
      ]) {
        expect(() => noteFileNameFor(title), _invalid, reason: title);
      }
    });

    // The rules do not look at the platform, so these hold on Android too.
    test('rejects Windows-reserved names on every platform', () {
      for (final String title in <String>[
        'CON',
        'con',
        'Nul',
        'PRN',
        'AUX',
        'COM1',
        'lpt9',
        'CON.md',
        'nul.backup',
        'AUX ',
      ]) {
        expect(() => noteFileNameFor(title), _invalid, reason: title);
      }
      expect(noteFileNameFor('Console'), 'Console.md');
      expect(noteFileNameFor('COM10'), 'COM10.md');
    });

    test('rejects titles ending in a dot and overlong titles', () {
      expect(() => noteFileNameFor('Idea.'), _invalid);
      expect(
        () => noteFileNameFor('a' * VaultPath.maxSegmentLength),
        _invalid,
        reason: 'the extension must fit too',
      );
    });

    test('explains the problem in a sentence', () {
      expect(
        () => noteFileNameFor('a:b'),
        throwsA(
          isA<InvalidEntryName>().having(
            (InvalidEntryName e) => e.message,
            'message',
            'The name contains the character ":".',
          ),
        ),
      );
    });
  });

  group('folderNameFor', () {
    test('trims and keeps valid names', () {
      expect(folderNameFor(' Projects '), 'Projects');
      expect(folderNameFor('2026.11'), '2026.11');
    });

    test('applies the same portable rules as notes', () {
      for (final String name in <String>['', ' ', '.git', 'CON', 'a/b', 'x.']) {
        expect(() => folderNameFor(name), _invalid, reason: name);
      }
    });
  });

  test('noteTitleOf drops only the note extension', () {
    expect(noteTitleOf(VaultPath.parse('Notes/Idea.md')), 'Idea');
    expect(noteTitleOf(VaultPath.parse('v1.2 notes.MD')), 'v1.2 notes');
    expect(noteTitleOf(VaultPath.parse('image.png')), 'image.png');
  });

  test('sameNameIgnoringCase compares without letter case', () {
    expect(sameNameIgnoringCase('Idea.md', 'idea.MD'), isTrue);
    expect(sameNameIgnoringCase('Idea.md', 'Idea 2.md'), isFalse);
  });
}
