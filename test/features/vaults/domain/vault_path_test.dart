import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/vaults/domain/vault_path.dart';

void main() {
  group('VaultPath.parse', () {
    test('empty string is the root', () {
      expect(VaultPath.parse(''), VaultPath.root);
      expect(VaultPath.root.isRoot, isTrue);
      expect(VaultPath.root.toString(), '');
    });

    test('splits on forward and back slashes', () {
      final VaultPath path = VaultPath.parse(r'Notes\Ideas/Plan.md');
      expect(path.segments, <String>['Notes', 'Ideas', 'Plan.md']);
      expect(path.toString(), 'Notes/Ideas/Plan.md');
      expect(VaultPath.parse(path.toString()), path);
    });

    test('keeps Unicode names unchanged', () {
      expect(VaultPath.parse('Заметки/日本語 ✓.md').name, '日本語 ✓.md');
    });

    final Map<String, String> invalid = <String, String>{
      'absolute': '/Notes/a.md',
      'backslash absolute': r'\Notes',
      'drive letter': 'C:/Notes',
      'parent segment': 'Notes/../secret.md',
      'dot segment': './a.md',
      'double separator': 'Notes//a.md',
      'trailing separator': 'Notes/',
      'reserved name': 'CON',
      'reserved name with extension': 'Notes/nul.md',
      'reserved lower-case COM port': 'com1.txt',
      'question mark': 'what?.md',
      'pipe': 'a|b.md',
      'trailing dot': 'Notes./a.md',
      'trailing space': 'a.md ',
      'leading space': ' a.md',
      'control character': 'a\u0007.md',
      'too long': 'a' * (VaultPath.maxSegmentLength + 1),
    };
    invalid.forEach((String label, String input) {
      test('rejects $label', () {
        expect(
          () => VaultPath.parse(input),
          throwsA(isA<InvalidVaultPathException>()),
        );
      });
    });

    test('accepts names that only resemble reserved ones', () {
      expect(VaultPath.parse('CONSOLE.md').name, 'CONSOLE.md');
      expect(VaultPath.parse('COM10').name, 'COM10');
      expect(VaultPath.parse('.hidden').name, '.hidden');
    });
  });

  group('VaultPath navigation', () {
    final VaultPath note = VaultPath.parse('Notes/Ideas/Plan.MD');

    test('name, parent and extension', () {
      expect(note.name, 'Plan.MD');
      expect(note.extension, '.md');
      expect(note.parent, VaultPath.parse('Notes/Ideas'));
      expect(VaultPath.root.parent, VaultPath.root);
      expect(VaultPath.parse('.hidden').extension, '');
      expect(VaultPath.parse('README').extension, '');
    });

    test('child validates the new segment', () {
      expect(VaultPath.root.child('a.md'), VaultPath.parse('a.md'));
      expect(
        () => VaultPath.root.child('a/b'),
        throwsA(isA<InvalidVaultPathException>()),
      );
      expect(
        () => VaultPath.root.child('..'),
        throwsA(isA<InvalidVaultPathException>()),
      );
    });

    test('isWithin compares whole segments', () {
      expect(note.isWithin(VaultPath.parse('Notes')), isTrue);
      expect(note.isWithin(note), isTrue);
      expect(note.isWithin(VaultPath.root), isTrue);
      expect(note.isWithin(VaultPath.parse('Note')), isFalse);
      expect(VaultPath.parse('Notes').isWithin(note), isFalse);
    });

    test('equality is exact and case-sensitive', () {
      expect(VaultPath.parse('a.md'), VaultPath.parse('a.md'));
      expect(VaultPath.parse('a.md'), isNot(VaultPath.parse('A.md')));
      expect(
        VaultPath.parse('x/a.md').hashCode,
        VaultPath.parse('x/a.md').hashCode,
      );
    });
  });
}
