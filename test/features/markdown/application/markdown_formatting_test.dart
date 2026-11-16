import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/markdown/application/markdown_formatting.dart';

/// Builds a value from text with the selection marked by `[` and `]`, or
/// the caret by `|`. The markers are not part of the text.
TextEditingValue v(String marked) {
  final int caret = marked.indexOf('|');
  if (caret >= 0) {
    return TextEditingValue(
      text: marked.replaceFirst('|', ''),
      selection: TextSelection.collapsed(offset: caret),
    );
  }
  final int start = marked.indexOf('[');
  final int end = marked.indexOf(']') - 1;
  return TextEditingValue(
    text: marked.replaceFirst('[', '').replaceFirst(']', ''),
    selection: TextSelection(baseOffset: start, extentOffset: end),
  );
}

/// The inverse of [v], for readable expectations.
String show(TextEditingValue value) {
  final TextSelection s = value.selection;
  if (s.isCollapsed) {
    return value.text.replaceRange(s.start, s.start, '|');
  }
  return value.text
      .replaceRange(s.end, s.end, ']')
      .replaceRange(s.start, s.start, '[');
}

void main() {
  group('toggleInline', () {
    test('wraps the selection and keeps it selected', () {
      expect(show(toggleInline(v('a [word] b'), '**')), 'a **[word]** b');
    });

    test('unwraps a selection that is already wrapped', () {
      expect(show(toggleInline(v('a **[word]** b'), '**')), 'a [word] b');
    });

    test('unwraps when the markers are selected too', () {
      expect(show(toggleInline(v('a [**word**] b'), '**')), 'a [word] b');
    });

    test('with no selection, inserts a pair with the caret inside', () {
      expect(show(toggleInline(v('a | b'), '*')), 'a *|* b');
    });

    test('an invalid selection appends at the end', () {
      const TextEditingValue none = TextEditingValue(text: 'abc');
      expect(show(toggleInline(none, '**')), 'abc**|**');
    });
  });

  group('toggleLinePrefix', () {
    test('adds the prefix to the caret line', () {
      expect(
        show(toggleLinePrefix(v('one\ntw|o\nthree'), '- ')),
        'one\n- tw|o\nthree',
      );
    });

    test('removes it when every selected line has it', () {
      expect(
        show(toggleLinePrefix(v('- [one\n- two]\nthree'), '- ')),
        '[one\ntwo]\nthree',
      );
    });

    test('adds it to every selected line otherwise', () {
      expect(
        show(toggleLinePrefix(v('[one\n- two]'), '- ')),
        '[- one\n- - two]',
      );
    });

    test('a heading replaces a list marker it would clash with', () {
      expect(show(toggleLinePrefix(v('# Ti|tle'), '# ')), 'Ti|tle');
      expect(show(toggleLinePrefix(v('## Ti|tle'), '# ')), '# Ti|tle');
    });

    test('works on an empty note', () {
      expect(show(toggleLinePrefix(v('|'), '- [ ] ')), '- [ ] |');
    });
  });

  group('insertLink', () {
    test('turns the selection into a link and puts the caret in the URL', () {
      expect(
        show(insertLink(v('see [the guide] now'))),
        'see [the guide](|) now',
      );
    });

    test('with no selection, puts the caret in the link text', () {
      expect(show(insertLink(v('see | now'))), 'see [|]() now');
    });
  });

  group('indent', () {
    test('inserts four spaces at the caret', () {
      expect(show(indent(v('a|b'))), 'a    |b');
    });

    test('replaces a selection within one line', () {
      expect(show(indent(v('a[bc]d'))), 'a    |d');
    });

    test('indents every selected line of a code block', () {
      expect(
        show(indent(v('```\n[one\n  two]\n```'))),
        '```\n[    one\n      two]\n```',
      );
    });

    test('a selection ending at a line start leaves that line alone', () {
      expect(show(indent(v('[one\n]two'))), '[    one]\ntwo');
    });

    test('Shift+Tab undoes what Tab did', () {
      expect(show(outdent(indent(v('|abc')))), '|abc');
    });
  });

  group('outdent', () {
    test('removes a tab before the caret line', () {
      expect(show(outdent(v('\tab|c'))), 'ab|c');
    });

    test('removes up to four spaces', () {
      expect(show(outdent(v('      x|'))), '  x|');
      expect(show(outdent(v('  x|'))), 'x|');
    });

    test('keeps the caret on its line when it was in the indent', () {
      expect(show(outdent(v('a\n\t|b'))), 'a\n|b');
    });

    test('outdents every selected line and leaves others alone', () {
      expect(
        show(outdent(v('[\tone\n    two\nthree]\n\tfour'))),
        '[one\ntwo\nthree]\n\tfour',
      );
    });

    test('a line without indent is unchanged', () {
      expect(show(outdent(v('x|y'))), 'x|y');
    });
  });
}
