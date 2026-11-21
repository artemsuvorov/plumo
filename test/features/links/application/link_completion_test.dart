import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/links/application/link_completion.dart';

/// [text] with `^` marking the caret (not `|`, the label separator).
(String, int) _at(String marked) {
  final int caret = marked.indexOf('^');
  return (marked.replaceFirst('^', ''), caret);
}

LinkCompletion? _completion(String marked) {
  final (String text, int caret) = _at(marked);
  return linkCompletionAt(text, caret);
}

String _apply(String marked, String target) {
  final (String text, int caret) = _at(marked);
  final ({String text, int caret}) done = applyLinkCompletion(
    text,
    linkCompletionAt(text, caret)!,
    target,
  );
  return '${done.text.substring(0, done.caret)}^'
      '${done.text.substring(done.caret)}';
}

String _name(String marked) =>
    marked.replaceAll('\n', r'\n').replaceAll('\r', r'\r');

void main() {
  group('applies in a link target', () {
    for (final (String marked, String query) in <(String, String)>[
      ('See [[Pla^', 'Pla'),
      ('See [[^', ''),
      ('See [[^]] later', ''),
      ('[[ Pla^', 'Pla'),
      ('one\nSee [[Pla^\nthree', 'Pla'),
      ('[[A]] and [[Pla^', 'Pla'),
      ('[[Work/Pla^', 'Work/Pla'),
      ('[[\u0417\u0430\u043C^', '\u0417\u0430\u043C'),
      ('| a | [[Pla^ |\n|---|---|\n', 'Pla'),
      ('line\r\n[[Pla^\r\nnext', 'Pla'),
      ('[[[Pla^', 'Pla'),
    ]) {
      test(_name(marked), () {
        final LinkCompletion? c = _completion(marked);
        expect(c, isNotNull);
        expect(c!.query, query);
      });
    }
  });

  group('does not apply', () {
    for (final String marked in <String>[
      'no link here^',
      '`[[Pla^`',
      '```\n[[Pla^\n```',
      '    [[Pla^',
      r'\[[Pla^',
      '![[Pla^',
      '[x](y [[Pla^)',
      '[[Plan#He^',
      '[[Plan|lab^',
      '[[Plan]] after^',
      '[[Pl\nan^',
    ]) {
      test(_name(marked), () {
        expect(_completion(marked), isNull);
      });
    }

    test('in a note over the size limit', () {
      final String big = '${'x' * linkCompletionLimit}\n[[Pla';
      expect(linkCompletionAt(big, big.length), isNull);
    });
  });

  group('inserting', () {
    test('closes an open link and puts the caret after it', () {
      expect(_apply('See [[Pla^ today', 'Plan'), 'See [[Plan]]^ today');
    });

    test('keeps a closing that is there, and its label or heading', () {
      expect(_apply('[[Pla^]] x', 'Plan'), '[[Plan]]^ x');
      expect(_apply('[[Pla^|label]]', 'Work/Plan'), '[[Work/Plan^|label]]');
      expect(_apply('[[Pla^#Top]]', 'Plan'), '[[Plan^#Top]]');
    });

    test('replaces the rest of a target being edited', () {
      expect(_apply('[[Pl^xx]]', 'Plan'), '[[Plan]]^');
    });

    test('right after [[', () {
      expect(_apply('See [[^', 'Plan'), 'See [[Plan]]^');
    });

    test('keeps leading space and everything else byte for byte', () {
      expect(
        _apply('a\r\n\t[[  pla^\r\nb\u00E9', 'Plan'),
        'a\r\n\t[[  Plan]]^\r\nb\u00E9',
      );
    });
  });
}
