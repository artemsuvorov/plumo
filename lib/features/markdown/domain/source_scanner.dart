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
final RegExp _whitespace = RegExp(r'\s');

// --- HTML, where no tag is styled -------------------------------------------
//
// Reading shows raw HTML as literal text (ADR-008), and a `#` inside it is
// no tag (ADR-019, section 5). The scanner follows CommonMark's HTML block
// start and end conditions, as the link locator does, and inline HTML with
// quoted attribute values, also across lines. Where it is unsure it treats
// text as HTML, so the worst outcome is a tag shown as plain text.

final RegExp _autolink = RegExp(
  r'<(?:[A-Za-z][A-Za-z0-9.+-]{1,31}:[^<>\x00-\x20]*'
  r"|[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9.-]+)>",
);
final RegExp _tagOpen = RegExp(r'</?[A-Za-z][A-Za-z0-9-]*');

const Set<String> _htmlBlockTags = <String>{
  'address', 'article', 'aside', 'base', 'basefont', 'blockquote', 'body',
  'caption', 'center', 'col', 'colgroup', 'dd', 'details', 'dialog', 'dir',
  'div', 'dl', 'dt', 'fieldset', 'figcaption', 'figure', 'footer', 'form',
  'frame', 'frameset', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'head',
  'header', 'hr', 'html', 'iframe', 'legend', 'li', 'link', 'main', 'menu',
  'menuitem', 'nav', 'noframes', 'ol', 'optgroup', 'option', 'p', 'param',
  'search', 'section', 'summary', 'table', 'tbody', 'td', 'tfoot', 'th',
  'thead', 'title', 'tr', 'track', 'ul', //
};

/// CommonMark HTML block starts 1 to 5, each with the marker that ends it.
final List<(RegExp, RegExp)> _htmlBlockMarked = <(RegExp, RegExp)>[
  (
    RegExp(
      r'^ {0,3}<(?:script|pre|style|textarea)(?:[ \t>]|$)',
      caseSensitive: false,
    ),
    RegExp(r'</(?:script|pre|style|textarea)>', caseSensitive: false),
  ),
  (RegExp(r'^ {0,3}<!--'), RegExp(r'-->')),
  (RegExp(r'^ {0,3}<\?'), RegExp(r'\?>')),
  (RegExp(r'^ {0,3}<![A-Za-z]'), RegExp(r'>')),
  (RegExp(r'^ {0,3}<!\[CDATA\['), RegExp(r'\]\]>')),
];

/// Start 6: a block-level tag name. Ends at a blank line.
final RegExp _htmlBlockTag = RegExp(
  r'^ {0,3}</?([A-Za-z][A-Za-z0-9-]*)(?:[ \t>]|/>|$)',
);

/// Start 7: a complete tag alone on its line; it cannot interrupt a
/// paragraph. Ends at a blank line.
final RegExp _htmlCompleteTag = RegExp(
  r'^ {0,3}(?:<[A-Za-z][A-Za-z0-9-]*'
  r'''(?:[ \t]+[A-Za-z_:][A-Za-z0-9_.:-]*(?:[ \t]*=[ \t]*(?:[^ \t"'=<>`]+|'[^']*'|"[^"]*"))?)*'''
  r'[ \t]*/?>|</[A-Za-z][A-Za-z0-9-]*[ \t]*>)[ \t]*$',
);

/// HTML that is open at the end of a line and goes on in the next.
final class _Html {
  /// An HTML block that ends at a line matching this.
  RegExp? blockEnd;

  /// An HTML block that ends before a blank line.
  bool blockUntilBlank = false;

  /// Inside an inline tag: '' outside an attribute value, or the quote
  /// that ends the value it is in.
  String? tag;

  /// Inside an inline comment.
  bool comment = false;

  /// The previous line was paragraph text, which start 7 cannot interrupt.
  bool paragraph = false;

  bool get inBlock => blockEnd != null || blockUntilBlank;

  /// Whether [line] is part of an HTML block: an open one, or one it
  /// starts. Updates the state for the next line.
  bool block(String line) {
    if (blockUntilBlank) {
      if (line.trim().isEmpty) {
        blockUntilBlank = false;
        return false;
      }
      return true;
    }
    final RegExp? end = blockEnd;
    if (end != null) {
      if (end.hasMatch(line)) {
        blockEnd = null;
      }
      return true;
    }
    if (tag != null || comment) {
      return false; // Inline HTML from the line before goes on.
    }
    for (final (RegExp startPattern, RegExp endPattern) in _htmlBlockMarked) {
      final RegExpMatch? m = startPattern.firstMatch(line);
      if (m != null) {
        if (!endPattern.hasMatch(line.substring(m.end))) {
          blockEnd = endPattern;
        }
        return true;
      }
    }
    final RegExpMatch? named = _htmlBlockTag.firstMatch(line);
    if ((named != null && _htmlBlockTags.contains(named[1]!.toLowerCase())) ||
        (!paragraph && _htmlCompleteTag.hasMatch(line))) {
      blockUntilBlank = true;
      return true;
    }
    return false;
  }

  /// The ranges of [line] that are inline HTML or autolinks, following
  /// what is open from the line before and leaving open what goes on.
  List<(int, int)> inline(String line) {
    final List<(int, int)> out = <(int, int)>[];
    if (line.trim().isEmpty) {
      // Inline HTML never crosses a blank line.
      tag = null;
      comment = false;
      return out;
    }
    int i = 0;
    while (i < line.length) {
      if (comment) {
        final int close = line.indexOf('-->', i);
        if (close < 0) {
          out.add((i, line.length));
          return out;
        }
        out.add((i, close + 3));
        comment = false;
        i = close + 3;
        continue;
      }
      final String? quote = tag;
      if (quote != null) {
        final (int close, String open) = _tagEnd(line, i, quote);
        if (close < 0) {
          out.add((i, line.length));
          tag = open;
          return out;
        }
        out.add((i, close + 1));
        tag = null;
        i = close + 1;
        continue;
      }
      final int lt = line.indexOf('<', i);
      if (lt < 0) {
        break;
      }
      if (line.startsWith('<!--', lt)) {
        comment = true;
        out.add((lt, lt + 4));
        i = lt + 4;
        continue;
      }
      final Match? link = _autolink.matchAsPrefix(line, lt);
      if (link != null) {
        out.add((lt, link.end));
        i = link.end;
        continue;
      }
      final Match? open = _tagOpen.matchAsPrefix(line, lt);
      if (open != null) {
        tag = '';
        out.add((lt, open.end));
        i = open.end;
        continue;
      }
      i = lt + 1;
    }
    return out;
  }

  /// The `>` that ends a tag at or after [from] in [line], with [quote]
  /// open, or -1 and the quote still open at the end of the line.
  static (int, String) _tagEnd(String line, int from, String quote) {
    String q = quote;
    for (int k = from; k < line.length; k++) {
      final String c = line[k];
      if (q.isEmpty) {
        if (c == '"' || c == "'") {
          q = c;
        } else if (c == '>') {
          return (k, '');
        }
      } else if (c == q) {
        q = '';
      }
    }
    return (-1, q);
  }
}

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
  final _Html html = _Html();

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
    } else if (fence != null && !html.inBlock) {
      openFence = fence[1];
      html.paragraph = false;
      if (wanted) {
        spans.add(SourceSpan(lineStart, contentEnd, SourceSpanKind.marker));
      }
    } else if (html.block(line)) {
      // Literal in Reading: nothing in it is styled.
      html.paragraph = false;
    } else {
      final List<(int, int)> inlineHtml = html.inline(line);
      html.paragraph = line.trim().isNotEmpty;
      if (wanted && line.isNotEmpty) {
        _scanLine(line, lineStart, spans, inlineHtml);
      }
    }
    lineStart = lineEnd + 1;
  }
  return spans;
}

void _scanLine(
  String line,
  int offset,
  List<SourceSpan> spans,
  List<(int, int)> inlineHtml,
) {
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
  _scanInline(line, at, offset, level, spans, inlineHtml);
}

void _scanInline(
  String line,
  int from,
  int offset,
  int level,
  List<SourceSpan> spans,
  List<(int, int)> inlineHtml,
) {
  void add(int start, int end, SourceSpanKind kind) {
    if (end > start) {
      spans.add(
        SourceSpan(offset + start, offset + end, kind, headingLevel: level),
      );
    }
  }

  // Wiki links, inline HTML, and autolinks hold no tags; tags are only
  // looked for in the plain text between other syntax.
  final List<(int, int)> noTags = <(int, int)>[
    for (final Match m in wikiLinkPattern.allMatches(line)) (m.start, m.end),
    ...inlineHtml,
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
