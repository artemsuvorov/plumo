/// The syntax of `[[wiki links]]` (ADR-011, section 2), shared by the
/// Markdown parser adapter and the link locator so that the two readers of
/// a note cannot disagree about what a link says.
library;

/// A wiki link or embed candidate: `[[`, text without brackets or line
/// breaks, `]]`. The text between the brackets is group 1. Whether it is a
/// link is decided by [parseWikiLinkInner].
final RegExp wikiLinkPattern = RegExp(r'\[\[([^\[\]\r\n]*)\]\]');

/// What a wiki link says: its target, heading anchor, and label, as
/// written (trimmed), with their offsets inside the text between the
/// brackets.
final class WikiLinkParts {
  const WikiLinkParts({
    required this.target,
    required this.targetStart,
    required this.targetEnd,
    this.heading,
    this.headingStart = -1,
    this.headingEnd = -1,
    this.label,
    this.labelStart = -1,
    this.labelEnd = -1,
    required this.text,
  });

  /// The note the link points to, as written: may be empty (the same
  /// note), carry `.md`, a leading `/`, or folders.
  final String target;
  final int targetStart;
  final int targetEnd;

  /// The heading anchor after the first `#`, possibly a heading path
  /// (`A#B`), or null when the link has none.
  final String? heading;
  final int headingStart;
  final int headingEnd;

  /// The text after the label separator, or null when the link has none.
  final String? label;
  final int labelStart;
  final int labelEnd;

  /// What the link shows: its label, or else the text between the
  /// brackets, trimmed.
  final String text;

  /// The parts with every offset moved by [delta], for offsets into the
  /// whole note.
  WikiLinkParts shifted(int delta) => WikiLinkParts(
    target: target,
    targetStart: targetStart + delta,
    targetEnd: targetEnd + delta,
    heading: heading,
    headingStart: heading == null ? -1 : headingStart + delta,
    headingEnd: heading == null ? -1 : headingEnd + delta,
    label: label,
    labelStart: label == null ? -1 : labelStart + delta,
    labelEnd: label == null ? -1 : labelEnd + delta,
    text: text,
  );

  @override
  bool operator ==(Object other) =>
      other is WikiLinkParts &&
      other.target == target &&
      other.heading == heading &&
      other.label == label;

  @override
  int get hashCode => Object.hash(target, heading, label);

  @override
  String toString() =>
      'WikiLink($target${heading == null ? '' : '#$heading'}'
      '${label == null ? '' : '|$label'})';
}

/// Reads the text between `[[` and `]]`. Returns null when it is not a
/// link: no target and no heading (`[[]]`, `[[|label]]`, `[[#]]`).
///
/// The target is the text up to the first `#` or label separator, the
/// heading the text after that `#` up to the separator, the label the
/// rest. The separator is `|`, and in a table row also `\|`, the form a
/// table needs; there [escapedPipes] is true and `\|` reads as `|` in
/// every part, as the table syntax unescapes it before the parser sees
/// the cell.
WikiLinkParts? parseWikiLinkInner(String inner, {bool escapedPipes = false}) {
  int separator = -1;
  int separatorLength = 1;
  for (int i = 0; i < inner.length; i++) {
    final int unit = inner.codeUnitAt(i);
    if (unit == _pipe) {
      separator = i;
      break;
    }
    if (escapedPipes &&
        unit == _backslash &&
        i + 1 < inner.length &&
        inner.codeUnitAt(i + 1) == _pipe) {
      separator = i;
      separatorLength = 2;
      break;
    }
  }
  final int mainEnd = separator < 0 ? inner.length : separator;
  final int hash = inner.indexOf('#');
  final bool hasHeading = hash >= 0 && hash < mainEnd;

  String clean(String s) => escapedPipes ? s.replaceAll(r'\|', '|') : s;

  final (int, int) main = _trimmed(inner, 0, mainEnd);
  final (int, int) target = _trimmed(inner, 0, hasHeading ? hash : mainEnd);
  final (int, int)? heading = hasHeading
      ? _trimmed(inner, hash + 1, mainEnd)
      : null;
  final (int, int)? label = separator < 0
      ? null
      : _trimmed(inner, separator + separatorLength, inner.length);

  final String targetText = clean(inner.substring(target.$1, target.$2));
  final String? headingText = heading == null || heading.$1 == heading.$2
      ? null
      : clean(inner.substring(heading.$1, heading.$2));
  final String? labelText = label == null || label.$1 == label.$2
      ? null
      : clean(inner.substring(label.$1, label.$2));
  if (targetText.isEmpty && headingText == null) {
    return null;
  }
  return WikiLinkParts(
    target: targetText,
    targetStart: target.$1,
    targetEnd: target.$2,
    heading: headingText,
    headingStart: headingText == null ? -1 : heading!.$1,
    headingEnd: headingText == null ? -1 : heading!.$2,
    label: labelText,
    labelStart: labelText == null ? -1 : label!.$1,
    labelEnd: labelText == null ? -1 : label!.$2,
    text: labelText ?? clean(inner.substring(main.$1, main.$2)),
  );
}

const int _pipe = 0x7C;
const int _backslash = 0x5C;

/// [start, end) of [s] without leading and trailing spaces and tabs.
(int, int) _trimmed(String s, int start, int end) {
  while (start < end && _isBlank(s.codeUnitAt(start))) {
    start++;
  }
  while (end > start && _isBlank(s.codeUnitAt(end - 1))) {
    end--;
  }
  return (start, end);
}

bool _isBlank(int unit) => unit == 0x20 || unit == 0x09;
