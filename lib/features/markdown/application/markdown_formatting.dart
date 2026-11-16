import 'package:flutter/services.dart';

/// Text edits behind the formatting buttons. Each takes the editor's text
/// and selection and returns the new ones; they change only the characters
/// a person would type, so the result is what typing would have produced.

/// The selection, or a caret at the end when there is none.
TextSelection _selectionOf(TextEditingValue value) => value.selection.isValid
    ? value.selection
    : TextSelection.collapsed(offset: value.text.length);

/// Wraps the selection in [marker] (for example `**` for bold), or unwraps
/// it when it is wrapped already. With no selection, inserts a pair of
/// markers with the caret between them.
TextEditingValue toggleInline(TextEditingValue value, String marker) {
  final String text = value.text;
  final TextSelection s = _selectionOf(value);
  final int start = s.start;
  final int end = s.end;
  final String selected = text.substring(start, end);
  final int m = marker.length;

  // Markers selected along with the text.
  if (selected.length >= 2 * m &&
      selected.startsWith(marker) &&
      selected.endsWith(marker)) {
    final String inner = selected.substring(m, selected.length - m);
    return TextEditingValue(
      text: text.replaceRange(start, end, inner),
      selection: TextSelection(
        baseOffset: start,
        extentOffset: start + inner.length,
      ),
    );
  }
  // Markers just outside the selection.
  if (start >= m &&
      end + m <= text.length &&
      text.substring(start - m, start) == marker &&
      text.substring(end, end + m) == marker &&
      start != end) {
    return TextEditingValue(
      text: text
          .replaceRange(end, end + m, '')
          .replaceRange(start - m, start, ''),
      selection: TextSelection(baseOffset: start - m, extentOffset: end - m),
    );
  }
  return TextEditingValue(
    text: text.replaceRange(start, end, '$marker$selected$marker'),
    selection: start == end
        ? TextSelection.collapsed(offset: start + m)
        : TextSelection(baseOffset: start + m, extentOffset: end + m),
  );
}

/// The editor's line break; notes are edited with LF.
const String lineBreak = '\n';

/// Heading markers, which replace each other rather than stack.
final RegExp _heading = RegExp(r'^#{1,6} ');

/// Adds [prefix] (for example `- ` or `# `) to the start of every line the
/// selection touches, or removes it when every one of them has it. A
/// heading prefix replaces another heading level.
TextEditingValue toggleLinePrefix(TextEditingValue value, String prefix) {
  final String text = value.text;
  final TextSelection s = _selectionOf(value);
  final int first = s.start == 0
      ? 0
      : text.lastIndexOf(lineBreak, s.start - 1) + 1;
  final int lastBreak = text.indexOf('\n', s.end);
  final int last = lastBreak < 0 ? text.length : lastBreak;
  final List<String> lines = text.substring(first, last).split('\n');
  final bool heading = _heading.hasMatch(prefix);

  final bool remove = lines.every((String line) => line.startsWith(prefix));
  final List<String> changed = <String>[
    for (final String line in lines)
      if (remove)
        line.substring(prefix.length)
      else if (heading)
        prefix + line.replaceFirst(_heading, '')
      else
        prefix + line,
  ];

  // Moves an offset by how much its line grew or shrank before it.
  int moved(int offset) {
    int lineStart = first;
    for (int i = 0; i < lines.length; i++) {
      final int lineEnd = lineStart + lines[i].length;
      if (offset <= lineEnd || i == lines.length - 1) {
        final int delta = changed[i].length - lines[i].length;
        int shift = 0;
        for (int j = 0; j < i; j++) {
          shift += changed[j].length - lines[j].length;
        }
        final int column = offset - lineStart;
        final int removedWidth = lines[i].length - changed[i].length;
        // A caret inside a removed prefix lands at the line start.
        if (delta < 0 && column < removedWidth) {
          return lineStart + shift;
        }
        return offset + shift + delta;
      }
      lineStart = lineEnd + 1;
    }
    return offset;
  }

  final String replaced = changed.join('\n');
  return TextEditingValue(
    text: text.replaceRange(first, last, replaced),
    selection: s.isCollapsed
        ? TextSelection.collapsed(offset: moved(s.start))
        : TextSelection(
            baseOffset: s.start == first ? first : moved(s.start),
            extentOffset: s.end == last
                ? first + replaced.length
                : moved(s.end),
          ),
  );
}

/// Turns the selection into a link, `[selection]()`, with the caret where
/// the address goes; with no selection, `[]()` with the caret in the text.
TextEditingValue insertLink(TextEditingValue value) {
  final String text = value.text;
  final TextSelection s = _selectionOf(value);
  final String selected = text.substring(s.start, s.end);
  final String link = '[$selected]()';
  return TextEditingValue(
    text: text.replaceRange(s.start, s.end, link),
    selection: TextSelection.collapsed(
      offset: selected.isEmpty ? s.start + 1 : s.start + link.length - 1,
    ),
  );
}

/// Spaces that make one level of indentation.
const int _spacesPerLevel = 4;

/// One level of indentation, as typed with Tab: four spaces. CommonMark
/// gives a tab the same meaning (up to four columns), but Flutter's text
/// layout has no tab stops and draws a tab about one space wide, so spaces
/// are what keeps indented code and lists looking indented.
final String indentUnit = ' ' * _spacesPerLevel;

/// A tab character, which Shift+Tab also removes as one level.
const String _tab = '\t';

/// The start and end of the lines that [s] touches. A selection that ends
/// at the very start of a line does not take that line along.
(int, int) _lineBlock(String text, TextSelection s) {
  int end = s.end;
  if (end > s.start && end > 0 && text[end - 1] == lineBreak) {
    end -= 1;
  }
  final int first = s.start == 0
      ? 0
      : text.lastIndexOf(lineBreak, s.start - 1) + 1;
  final int lastBreak = text.indexOf(lineBreak, end);
  return (first, lastBreak < 0 ? text.length : lastBreak);
}

/// What Tab does in the editor: inserts one level at the caret (replacing
/// a selection within one line), or indents every line of a selection that
/// spans lines, keeping those lines selected.
TextEditingValue indent(TextEditingValue value) {
  final String text = value.text;
  final TextSelection s = _selectionOf(value);
  if (!text.substring(s.start, s.end).contains(lineBreak)) {
    return TextEditingValue(
      text: text.replaceRange(s.start, s.end, indentUnit),
      selection: TextSelection.collapsed(offset: s.start + indentUnit.length),
    );
  }
  final (int first, int last) = _lineBlock(text, s);
  final String block = text
      .substring(first, last)
      .split(lineBreak)
      .map((String line) => '$indentUnit$line')
      .join(lineBreak);
  return TextEditingValue(
    text: text.replaceRange(first, last, block),
    selection: TextSelection(
      baseOffset: first,
      extentOffset: first + block.length,
    ),
  );
}

/// How much indentation [line] starts with that one Shift+Tab removes: a
/// tab, or up to four spaces.
int _leadingLevel(String line) {
  if (line.startsWith(_tab)) {
    return _tab.length;
  }
  int spaces = 0;
  while (spaces < _spacesPerLevel &&
      spaces < line.length &&
      line[spaces] == ' ') {
    spaces++;
  }
  return spaces;
}

/// What Shift+Tab does: removes one level of indentation from the caret's
/// line, or from every line of a selection that spans lines.
TextEditingValue outdent(TextEditingValue value) {
  final String text = value.text;
  final TextSelection s = _selectionOf(value);
  final (int first, int last) = _lineBlock(text, s);
  final List<String> lines = text.substring(first, last).split(lineBreak);
  final String block = lines
      .map((String line) => line.substring(_leadingLevel(line)))
      .join(lineBreak);
  final String result = text.replaceRange(first, last, block);
  if (lines.length == 1) {
    final int removed = _leadingLevel(lines.single);
    int moved(int offset) =>
        offset - first <= removed ? first : offset - removed;
    return TextEditingValue(
      text: result,
      selection: TextSelection(
        baseOffset: moved(s.baseOffset.clamp(0, text.length)),
        extentOffset: moved(s.extentOffset.clamp(0, text.length)),
      ),
    );
  }
  return TextEditingValue(
    text: result,
    selection: TextSelection(
      baseOffset: first,
      extentOffset: first + block.length,
    ),
  );
}
