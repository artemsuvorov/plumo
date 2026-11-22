/// A note's front-matter block: where it is (ADR-019, section 2) and what
/// it says (sections 3 and 4).
///
/// [splitFrontMatter] only finds where the block is, and never changes the
/// text: the block and the body are both ranges of the text exactly as
/// given, so `block + body == text` always holds. Reading the YAML is the
/// data layer's (`yaml_front_matter_reader.dart`).
library;

import 'tag_name.dart';

/// A recognized front-matter block. Every offset is in UTF-16 code units of
/// the note's text as the editor holds it (ADR-011, section 3), and the
/// block always starts at offset 0.
final class FrontMatterBlock {
  const FrontMatterBlock({
    required this.contentStart,
    required this.contentEnd,
    required this.end,
  });

  /// Where the content begins: just after the opening line's line end.
  final int contentStart;

  /// Where the content ends: the start of the closing `---` or `...`
  /// line. Equal to [contentStart] for an empty block.
  final int contentEnd;

  /// Just after the closing line, including its line end when it has one.
  /// The body starts here.
  final int end;

  /// The lines between the delimiters, exactly as written.
  String contentOf(String text) => text.substring(contentStart, contentEnd);

  @override
  bool operator ==(Object other) =>
      other is FrontMatterBlock &&
      other.contentStart == contentStart &&
      other.contentEnd == contentEnd &&
      other.end == end;

  @override
  int get hashCode => Object.hash(contentStart, contentEnd, end);

  @override
  String toString() =>
      'FrontMatterBlock(content: $contentStart-$contentEnd, end: $end)';
}

/// How a note's text divides into front matter and body.
final class FrontMatterSplit {
  const FrontMatterSplit._(this.block, {required this.unclosed});

  /// No front matter: the whole text is the body.
  static const FrontMatterSplit none = FrontMatterSplit._(
    null,
    unclosed: false,
  );

  /// The block, or null when the note has none.
  final FrontMatterBlock? block;

  /// The first line opens a block that no later line closes. The whole
  /// text is then ordinary Markdown, as if there were no block.
  final bool unclosed;

  /// Where the Markdown body begins in the text.
  int get bodyStart => block?.end ?? 0;

  @override
  String toString() => 'FrontMatterSplit($block, unclosed: $unclosed)';
}

/// Finds the front-matter block at the start of [text], if any.
///
/// The first line must be exactly `---`, and a later line exactly `---` or
/// `...`; either may be followed by spaces or tabs. A line ends at `\n` or
/// `\r\n`, since a file with mixed line endings keeps its `\r\n` (doc 05).
/// Nothing may come before the opening line, not even a blank line or a
/// byte-order mark left in the text.
FrontMatterSplit splitFrontMatter(String text) {
  final _Line? opening = _lineAt(text, 0);
  if (opening == null || !_isDelimiter(text, opening, dotsAllowed: false)) {
    return FrontMatterSplit.none;
  }
  if (opening.next == opening.contentEnd) {
    // `---` with nothing after it: no line can close it.
    return const FrontMatterSplit._(null, unclosed: true);
  }
  int start = opening.next;
  while (start < text.length) {
    final _Line line = _lineAt(text, start)!;
    if (_isDelimiter(text, line, dotsAllowed: true)) {
      return FrontMatterSplit._(
        FrontMatterBlock(
          contentStart: opening.next,
          contentEnd: line.start,
          end: line.next,
        ),
        unclosed: false,
      );
    }
    start = line.next;
  }
  return const FrontMatterSplit._(null, unclosed: true);
}

/// A line of the text: [start] to [contentEnd] without its line end, and
/// [next] where the following line starts (or the text's length).
final class _Line {
  const _Line(this.start, this.contentEnd, this.next);

  final int start;
  final int contentEnd;
  final int next;
}

_Line? _lineAt(String text, int start) {
  if (start >= text.length) {
    return null;
  }
  final int newline = text.indexOf('\n', start);
  if (newline < 0) {
    return _Line(start, text.length, text.length);
  }
  final int contentEnd = newline > start && text.codeUnitAt(newline - 1) == _cr
      ? newline - 1
      : newline;
  return _Line(start, contentEnd, newline + 1);
}

const int _cr = 0x0D;
const int _space = 0x20;
const int _tab = 0x09;
const int _dash = 0x2D;
const int _dot = 0x2E;

bool _isDelimiter(String text, _Line line, {required bool dotsAllowed}) {
  if (line.contentEnd - line.start < 3) {
    return false;
  }
  final int mark = text.codeUnitAt(line.start);
  if (mark != _dash && !(dotsAllowed && mark == _dot)) {
    return false;
  }
  if (text.codeUnitAt(line.start + 1) != mark ||
      text.codeUnitAt(line.start + 2) != mark) {
    return false;
  }
  for (int i = line.start + 3; i < line.contentEnd; i++) {
    final int unit = text.codeUnitAt(i);
    if (unit != _space && unit != _tab) {
      return false;
    }
  }
  return true;
}

/// What a recognized block says (ADR-019, sections 3 and 4).
final class FrontMatter {
  const FrontMatter({
    required this.block,
    required this.content,
    required this.tags,
    required this.problems,
  });

  final FrontMatterBlock block;

  /// The lines between the delimiters, exactly as written, for showing.
  final String content;

  /// The valid tags of the `tags` key, in source order, each once by key.
  /// Empty for a malformed block.
  final List<Tag> tags;

  /// What could not be read. Empty for a valid block whose `tags`, if
  /// any, are all valid.
  final List<FrontMatterProblem> problems;

  /// No field could be read: the content is not a YAML mapping.
  bool get malformed => problems.any(
    (FrontMatterProblem problem) => problem is MalformedFrontMatter,
  );
}

/// Something in a block that Plumo reports instead of guessing.
sealed class FrontMatterProblem {
  const FrontMatterProblem();
}

/// The content does not parse, has a duplicate key, or is not a mapping.
final class MalformedFrontMatter extends FrontMatterProblem {
  const MalformedFrontMatter(this.reason);

  /// For people, not for code; may come from the YAML parser.
  final String reason;

  @override
  bool operator ==(Object other) =>
      other is MalformedFrontMatter && other.reason == reason;

  @override
  int get hashCode => reason.hashCode;

  @override
  String toString() => 'MalformedFrontMatter($reason)';
}

/// A value of `tags`, or an item of its list, that is not a valid tag
/// name written as a string.
final class UnsupportedTagValue extends FrontMatterProblem {
  const UnsupportedTagValue(this.source);

  /// The value as written in the block, without trailing whitespace.
  final String source;

  @override
  bool operator ==(Object other) =>
      other is UnsupportedTagValue && other.source == source;

  @override
  int get hashCode => source.hashCode;

  @override
  String toString() => 'UnsupportedTagValue($source)';
}
