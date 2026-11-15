import 'dart:convert';
import 'dart:typed_data';

/// How a note file represents its text on disk, so that saving keeps what
/// the file already used. See "Encoding and line endings" in
/// `docs/05-domain-and-filesystem.md`.
final class NoteTextFormat {
  const NoteTextFormat({this.byteOrderMark = false, this.crlf = false});

  /// The format of notes created in the app: UTF-8, no byte-order mark, LF.
  static const NoteTextFormat standard = NoteTextFormat();

  /// The file starts with a UTF-8 byte-order mark.
  final bool byteOrderMark;

  /// Every line ending in the file is CRLF. The text is then edited with LF
  /// and converted back on save. Files with mixed or other line endings are
  /// not converted at all.
  final bool crlf;

  @override
  bool operator ==(Object other) =>
      other is NoteTextFormat &&
      other.byteOrderMark == byteOrderMark &&
      other.crlf == crlf;

  @override
  int get hashCode => Object.hash(byteOrderMark, crlf);

  @override
  String toString() => 'NoteTextFormat(bom: $byteOrderMark, crlf: $crlf)';
}

/// A note file's text as the editor sees it, plus the format to save it in.
final class DecodedNote {
  const DecodedNote(this.text, this.format);

  final String text;
  final NoteTextFormat format;
}

const List<int> _utf8ByteOrderMark = <int>[0xEF, 0xBB, 0xBF];

/// Decodes a note file.
///
/// Throws [FormatException] when [bytes] are not valid UTF-8. Nothing is
/// replaced or guessed, so a file in another encoding is never half-read.
DecodedNote decodeNote(List<int> bytes) {
  final bool byteOrderMark =
      bytes.length >= 3 &&
      bytes[0] == _utf8ByteOrderMark[0] &&
      bytes[1] == _utf8ByteOrderMark[1] &&
      bytes[2] == _utf8ByteOrderMark[2];
  final String raw = const Utf8Decoder().convert(
    bytes,
    byteOrderMark ? _utf8ByteOrderMark.length : 0,
  );
  final bool crlf = _usesOnlyCrlf(raw);
  return DecodedNote(
    crlf ? raw.replaceAll('\r\n', '\n') : raw,
    NoteTextFormat(byteOrderMark: byteOrderMark, crlf: crlf),
  );
}

/// Encodes editor [text] in [format]. For text that came from [decodeNote]
/// unchanged, the result is byte-identical to the original file.
Uint8List encodeNote(String text, NoteTextFormat format) {
  final String raw = format.crlf
      // Pasted text may already contain CRLF; do not turn it into CR CR LF.
      ? text.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n')
      : text;
  final BytesBuilder bytes = BytesBuilder(copy: false);
  if (format.byteOrderMark) {
    bytes.add(_utf8ByteOrderMark);
  }
  bytes.add(utf8.encode(raw));
  return bytes.takeBytes();
}

/// Whether [text] has at least one line ending and all of them are CRLF.
bool _usesOnlyCrlf(String text) {
  int crlf = 0;
  int cr = 0;
  int lf = 0;
  for (int i = 0; i < text.length; i++) {
    final int unit = text.codeUnitAt(i);
    if (unit == 0x0D) {
      cr++;
      if (i + 1 < text.length && text.codeUnitAt(i + 1) == 0x0A) {
        crlf++;
      }
    } else if (unit == 0x0A) {
      lf++;
    }
  }
  return crlf > 0 && cr == crlf && lf == crlf;
}
