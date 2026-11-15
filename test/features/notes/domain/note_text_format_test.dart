import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/notes/domain/note_text_format.dart';

const List<int> _bom = <int>[0xEF, 0xBB, 0xBF];

List<int> _bytes(String text) => utf8.encode(text);

void main() {
  group('decodeNote', () {
    test('plain LF text is read as it is', () {
      final DecodedNote note = decodeNote(_bytes('# Title\n\nText\n'));
      expect(note.text, '# Title\n\nText\n');
      expect(note.format, NoteTextFormat.standard);
    });

    test('an empty file is empty standard text', () {
      final DecodedNote note = decodeNote(<int>[]);
      expect(note.text, '');
      expect(note.format, NoteTextFormat.standard);
    });

    test('a CRLF file is edited with LF', () {
      final DecodedNote note = decodeNote(_bytes('one\r\ntwo\r\n'));
      expect(note.text, 'one\ntwo\n');
      expect(note.format, const NoteTextFormat(crlf: true));
    });

    test('mixed and lone-CR line endings are left untouched', () {
      for (final String text in <String>[
        'one\r\ntwo\nthree',
        'one\rtwo\r',
        'one\r\ntwo\r',
        'one\n\rtwo',
      ]) {
        final DecodedNote note = decodeNote(_bytes(text));
        expect(note.text, text, reason: jsonEncode(text));
        expect(note.format.crlf, isFalse, reason: jsonEncode(text));
      }
    });

    test('a byte-order mark is remembered and not part of the text', () {
      final DecodedNote note = decodeNote(<int>[..._bom, ..._bytes('Text')]);
      expect(note.text, 'Text');
      expect(note.format, const NoteTextFormat(byteOrderMark: true));
    });

    test('a file holding only a byte-order mark is empty text', () {
      final DecodedNote note = decodeNote(_bom);
      expect(note.text, '');
      expect(note.format.byteOrderMark, isTrue);
    });

    test('keeps non-ASCII text', () {
      expect(decodeNote(_bytes('Заметка 日本語 ✓')).text, 'Заметка 日本語 ✓');
    });

    test('rejects bytes that are not valid UTF-8', () {
      final Map<String, List<int>> invalid = <String, List<int>>{
        'Latin-1': <int>[0x63, 0x61, 0x66, 0xE9],
        'UTF-16 LE with mark': <int>[0xFF, 0xFE, 0x48, 0x00, 0x69, 0x00],
        'truncated sequence': <int>[0xE2, 0x82],
        'binary': <int>[0x89, 0x50, 0x4E, 0x47, 0xFF, 0xD8],
      };
      invalid.forEach((String label, List<int> bytes) {
        expect(() => decodeNote(bytes), throwsFormatException, reason: label);
      });
    });
  });

  group('encodeNote', () {
    test('unchanged text round-trips to identical bytes', () {
      final List<List<int>> files = <List<int>>[
        <int>[],
        _bytes('plain\ntext\n'),
        _bytes('no trailing newline'),
        _bytes('one\r\ntwo\r\n'),
        _bytes('one\r\ntwo'),
        _bytes('mixed\r\nline\nendings\rhere'),
        _bytes('trailing spaces  \n\n\n'),
        <int>[..._bom, ..._bytes('with mark\r\n')],
        _bom,
        _bytes('Заметка 日本語 ✓\n'),
      ];
      for (final List<int> file in files) {
        final DecodedNote note = decodeNote(file);
        expect(encodeNote(note.text, note.format), file);
      }
    });

    test('lines added to a CRLF file are saved with CRLF', () {
      final DecodedNote note = decodeNote(_bytes('one\r\ntwo\r\n'));
      expect(
        encodeNote('${note.text}three\n', note.format),
        _bytes('one\r\ntwo\r\nthree\r\n'),
      );
    });

    test('CRLF pasted into a CRLF file is not doubled', () {
      expect(
        encodeNote('one\npasted\r\ntwo', const NoteTextFormat(crlf: true)),
        _bytes('one\r\npasted\r\ntwo'),
      );
    });

    test('lines added to a mixed file use LF and keep the rest', () {
      final DecodedNote note = decodeNote(_bytes('one\r\ntwo\n'));
      expect(
        encodeNote('${note.text}three\n', note.format),
        _bytes('one\r\ntwo\nthree\n'),
      );
    });

    test('new notes are UTF-8 with LF and no byte-order mark', () {
      expect(
        encodeNote('Привет\nworld\n', NoteTextFormat.standard),
        _bytes('Привет\nworld\n'),
      );
    });

    test('adds no trailing newline and trims nothing', () {
      expect(encodeNote('  a  ', NoteTextFormat.standard), _bytes('  a  '));
    });
  });
}
