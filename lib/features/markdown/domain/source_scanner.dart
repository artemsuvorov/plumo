/// Source positions of Markdown syntax in raw note text.
///
/// The scanner answers one question: which character ranges of the source
/// are syntax markers, and which ranges do they style. The editor uses that
/// to style the text it shows without changing a character.
///
/// It is deliberately not a parser. It works line by line, knows only the
/// common inline and line-prefix syntax, and does not build a document.
/// What a note's headings, links, and blocks are is decided only by the
/// Markdown adapter (`parseMarkdown`); nothing may derive structure from
/// these spans. Where the two could disagree (setext headings, nested
/// emphasis, reference links, indented code), the scanner simply reports
/// less, so the worst outcome is text that is styled as plain text.
library;

import 'dart:math' as math;

import 'front_matter.dart';
import 'tag_name.dart';
import 'wiki_link.dart';

enum SourceSpanKind {
  /// Syntax characters: `#`, `**`, list bullets, fence lines, a link's
  /// brackets and destination.
  marker,

  /// Ordinary text that needs a span only because it is in a heading.
  text,
  strong,
  emphasis,
  strikethrough,

  /// Inline code and the lines inside a fenced code block.
  code,

  /// The visible text of a link.
  link,

  /// An inline `#tag`, from `#` to the end of the name (ADR-019).
  tag,

  /// A front-matter block, delimiters included (ADR-019). Not Markdown, so
  /// nothing inside it gets another span.
  frontMatter,
}

final class SourceSpan {
  const SourceSpan(this.start, this.end, this.kind, {this.headingLevel = 0});

  /// Offsets into the scanned text, in UTF-16 code units; [end] is exclusive.
  final int start;
  final int end;
  final SourceSpanKind kind;

  /// 1 to 6 when the span is on an ATX heading line, otherwise 0.
  final int headingLevel;

  @override
  bool operator ==(Object other) =>
      other is SourceSpan &&
      other.start == start &&
      other.end == end &&
      other.kind == kind &&
      other.headingLevel == headingLevel;

  @override
  int get hashCode => Object.hash(start, end, kind, headingLevel);

  @override
  String toString() =>
      '${kind.name}($start-$end${headingLevel > 0 ? ' h$headingLevel' : ''})';
}

final RegExp _lineBreak = RegExp(r'[\r\n]');
final RegExp _fence = RegExp(r'^ {0,3}(`{3,}|~{3,})');
final RegExp _heading = RegExp(r'^ {0,3}#{1,6}(?:[ \t]+|$)');
final RegExp _rule = RegExp(r'^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$');
final RegExp _quote = RegExp(r'^(?: {0,3}>[ \t]?)+');
final RegExp _listMarker = RegExp(
  r'^[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?',
);
final RegExp _inline = RegExp(
  r'(\\[!-/:-@\[-`{-~])' // 1: escaped punctuation, not syntax
  r'|(`+)(?!`)(.+?)(?<!`)\2(?!`)' // 2, 3: inline code
  r'|(\*\*|__)(?=\S)(.+?)(?<=\S)\4' // 4, 5: strong
  r'|(~~)(?=\S)(.+?)(?<=\S)~~' // 6, 7: strikethrough
  r'|(?<![\w*_])([*_])(?=\S)([^*_]+?)(?<=\S)\8(?![\w*_])' // 8, 9: emphasis
  r'|(!?\[)([^\]]*)(\]\([^)]*\))', // 10, 11, 12: inline link or image
);

final RegExp _tag = RegExp(r'#([\p{L}\p{M}\p{Nd}_\-/]+)', unicode: true);
final RegExp _angled = RegExp(r'<[^<>]*>');
final RegExp _whitespace = RegExp(r'\s');

/// Returns the syntax spans of the lines of [text] that begin in
/// `[start, end)`, in order and without overlaps. Text between spans is
/// plain.
///
/// Lines before [start] are only checked for code fences, so that a window
/// that begins inside a fenced block is still treated as code.
List<SourceSpan> scanSource(String text, {int start = 0, int? end}) {
  final int limit = end ?? text.length;
  final List<SourceSpan> spans = <SourceSpan>[];
  String? openFence;

  int lineStart = 0;
  final FrontMatterBlock? block = splitFrontMatter(text).block;
  if (block != null) {
    // Within the wanted lines only, so that windows never overlap.
    final int from = math.max(start, 0);
    final int to = math.min(block.end, limit);
    if (from < to) {
      spans.add(SourceSpan(from, to, SourceSpanKind.frontMatter));
    }
    lineStart = block.end;
  }
  while (lineStart <= text.length && lineStart < limit) {
    // A line ends at LF, CRLF, or a lone CR, as in CommonMark.
    int contentEnd = text.indexOf(_lineBreak, lineStart);
    if (contentEnd < 0) {
      contentEnd = text.length;
    }
    final int lineEnd =
        contentEnd + 1 < text.length &&
            text.codeUnitAt(contentEnd) == 0x0D &&
            text.codeUnitAt(contentEnd + 1) == 0x0A
        ? contentEnd + 1
        : contentEnd;
    final String line = text.substring(lineStart, contentEnd);
    final bool wanted = lineStart >= start;

    final RegExpMatch? fence = _fence.firstMatch(line);
    if (openFence != null) {
      final bool closes =
          fence != null &&
          fence[1]![0] == openFence[0] &&
          fence[1]!.length >= openFence.length &&
          line.substring(fence.end).trim().isEmpty;
      if (closes) {
        openFence = null;
      }
      if (wanted && line.isNotEmpty) {
        spans.add(
          SourceSpan(
            lineStart,
            contentEnd,
            closes ? SourceSpanKind.marker : SourceSpanKind.code,
          ),
        );
      }
    } else if (fence != null) {
      openFence = fence[1];
      if (wanted) {
        spans.add(SourceSpan(lineStart, contentEnd, SourceSpanKind.marker));
      }
    } else if (wanted && line.isNotEmpty) {
      _scanLine(line, lineStart, spans);
    }
    lineStart = lineEnd + 1;
  }
  return spans;
}

void _scanLine(String line, int offset, List<SourceSpan> spans) {
  if (_rule.hasMatch(line)) {
    spans.add(SourceSpan(offset, offset + line.length, SourceSpanKind.marker));
    return;
  }
  int at = 0;
  int level = 0;
  void prefix(RegExp pattern) {
    final RegExpMatch? match = pattern.firstMatch(line.substring(at));
    if (match != null && match.end > 0) {
      spans.add(
        SourceSpan(offset + at, offset + at + match.end, SourceSpanKind.marker),
      );
      at += match.end;
    }
  }

  prefix(_quote);
  final RegExpMatch? heading = _heading.firstMatch(line.substring(at));
  if (heading != null) {
    level = heading[0]!.trim().length;
    prefix(_heading);
  } else {
    prefix(_listMarker);
  }
  _scanInline(line, at, offset, level, spans);
}

void _scanInline(
  String line,
  int from,
  int offset,
  int level,
  List<SourceSpan> spans,
) {
  void add(int start, int end, SourceSpanKind kind) {
    if (end > start) {
      spans.add(
        SourceSpan(offset + start, offset + end, kind, headingLevel: level),
      );
    }
  }

  // Wiki links and anything in angle brackets hold no tags; tags are only
  // looked for in the plain text between other syntax.
  final List<(int, int)> noTags = <(int, int)>[
    for (final Match m in wikiLinkPattern.allMatches(line)) (m.start, m.end),
    for (final Match m in _angled.allMatches(line)) (m.start, m.end),
  ];

  // In a heading even plain text needs a span, to carry the level.
  void text(int start, int end) {
    if (level > 0) {
      add(start, end, SourceSpanKind.text);
    }
  }

  void plain(int start, int end) {
    int at = start;
    for (final Match m in _tag.allMatches(line.substring(0, end), start)) {
      final int hash = m.start;
      if ((hash > 0 && !_whitespace.hasMatch(line[hash - 1])) ||
          noTags.any(((int, int) r) => hash >= r.$1 && hash < r.$2)) {
        continue;
      }
      String name = m[1]!;
      while (name.endsWith('/')) {
        name = name.substring(0, name.length - 1);
      }
      if (!isTagName(name)) {
        continue;
      }
      text(at, hash);
      add(hash, hash + 1 + name.length, SourceSpanKind.tag);
      at = hash + 1 + name.length;
    }
    text(at, end);
  }

  int at = from;
  for (final RegExpMatch m in _inline.allMatches(line, from)) {
    plain(at, m.start);
    at = m.end;
    if (m[1] != null) {
      text(m.start, m.end);
      continue;
    }
    final (int open, SourceSpanKind kind) = switch (m) {
      _ when m[2] != null => (m[2]!.length, SourceSpanKind.code),
      _ when m[4] != null => (2, SourceSpanKind.strong),
      _ when m[6] != null => (2, SourceSpanKind.strikethrough),
      _ when m[8] != null => (1, SourceSpanKind.emphasis),
      _ => (m[10]!.length, SourceSpanKind.link),
    };
    final int close = m[12]?.length ?? open;
    add(m.start, m.start + open, SourceSpanKind.marker);
    add(m.start + open, m.end - close, kind);
    add(m.end - close, m.end, SourceSpanKind.marker);
  }
  plain(at, line.length);
}
