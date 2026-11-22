/// Exact source positions of the wiki links in a note (ADR-011, section 3).
///
/// The Markdown parser decides what a note's links are, but its nodes carry
/// no source offsets. This locator reads the raw text and finds the same
/// links with their exact ranges. It mirrors the CommonMark rules that
/// decide where links cannot be: code blocks (fenced and indented), HTML
/// blocks, inline code spans (also across lines), escapes, embeds, inline
/// HTML and autolinks, and the text and destination of Markdown links.
/// The same rules place inline tags (ADR-019, section 5), which the parser
/// does not know.
///
/// It is deliberately small, so it can be wrong on exotic nesting. That is
/// safe: [locateWikiLinksChecked] compares it with the parser, and a note
/// whose two readings differ is never rewritten.
library;

import 'front_matter.dart';
import 'markdown_document.dart';
import 'tag_name.dart';
import 'wiki_link.dart';

/// A wiki link with its position in the note's text.
final class LocatedWikiLink {
  const LocatedWikiLink(this.start, this.end, this.parts);

  /// The range of the whole link, from `[[` to `]]`, in UTF-16 code units
  /// of the text as the editor holds it.
  final int start;
  final int end;

  /// What the link says; its offsets are into the whole text too.
  final WikiLinkParts parts;

  @override
  String toString() => '$parts@$start-$end';
}

/// An inline tag with its position in the note's text.
final class LocatedTag {
  const LocatedTag(this.start, this.end, this.tag);

  /// The range from `#` to the end of the name, in UTF-16 code units of
  /// the text as the editor holds it. The name starts at `start + 1`.
  final int start;
  final int end;

  final Tag tag;

  @override
  bool operator ==(Object other) =>
      other is LocatedTag &&
      other.start == start &&
      other.end == end &&
      other.tag == tag;

  @override
  int get hashCode => Object.hash(start, end, tag);

  @override
  String toString() => '#${tag.name}@$start-$end';
}

/// The wiki links of [text], in source order.
List<LocatedWikiLink> locateWikiLinks(String text) {
  final List<LocatedWikiLink> found = <LocatedWikiLink>[];
  for (final _Run run in _BlockScanner(text).runs()) {
    _scanInline(run, found, <LocatedTag>[]);
  }
  return found;
}

/// The inline tags of [text], in source order: `#` at the start of a line
/// or after whitespace, followed by a tag name, outside code, HTML,
/// autolinks, wiki links, embeds, and the text and destination of
/// Markdown links (ADR-019, section 5).
List<LocatedTag> locateTags(String text) {
  final List<LocatedTag> tags = <LocatedTag>[];
  for (final _Run run in _BlockScanner(text).runs()) {
    _scanInline(run, <LocatedWikiLink>[], tags);
  }
  return tags;
}

/// The links of [text] as the locator finds them, and whether they agree
/// with [document], the parser's reading of the same text: the same links
/// in the same order with the same target, heading, and label.
({List<LocatedWikiLink> links, bool agrees}) locateWikiLinksChecked(
  String text,
  MarkdownDocument document,
) {
  final List<LocatedWikiLink> links = locateWikiLinks(text);
  final List<WikiLinkInline> parsed = wikiLinksOf(document);
  bool agrees = links.length == parsed.length;
  for (int i = 0; agrees && i < links.length; i++) {
    agrees = links[i].parts == parsed[i].parts;
  }
  return (links: links, agrees: agrees);
}

/// Where the headings of [text] start, in document order, or null when
/// the locator does not find as many headings as [headingCount], the
/// number the parser found. Then the positions cannot be trusted, and a
/// caller shows the note without placing the caret.
List<int>? locateHeadingStarts(String text, int headingCount) {
  final _BlockScanner scanner = _BlockScanner(text)..runs();
  final List<int> starts = scanner.headingStarts;
  return starts.length == headingCount ? starts : null;
}

// --- Blocks -----------------------------------------------------------------

/// A run of inline content: one paragraph, heading, or table cell, as the
/// source ranges of its lines.
final class _Run {
  _Run({this.table = false});

  final bool table;
  final List<(int, int)> segments = <(int, int)>[];
  late final String source;
}

final RegExp _lineBreak = RegExp(r'\r\n|\r|\n');
final RegExp _quoteMarker = RegExp(r'^ {0,3}> ?');
final RegExp _fenceOpen = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');
final RegExp _atxHeading = RegExp(r'^ {0,3}#{1,6}(?:[ \t]|$)');
final RegExp _thematicBreak = RegExp(r'^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$');
final RegExp _setextUnderline = RegExp(r'^ {0,3}(?:=+|-+)[ \t]*$');
final RegExp _listMarker = RegExp(r'^( {0,3})([-+*]|\d{1,9}[.)])( {1,4}|\t|$)');
final RegExp _linkDefinition = RegExp(r'^ {0,3}\[[^\]]+\]:');
final RegExp _tableDelimiter = RegExp(
  r'^ {0,3}\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$',
);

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
final RegExp _htmlRaw = RegExp(
  r'^ {0,3}<(script|pre|style|textarea)(?:[ \t>]|$)',
  caseSensitive: false,
);
final RegExp _htmlBlockTag = RegExp(
  r'^ {0,3}</?([A-Za-z][A-Za-z0-9-]*)(?:[ \t>]|/>|$)',
);
final RegExp _htmlCompleteTag = RegExp(
  r'^ {0,3}(?:<[A-Za-z][A-Za-z0-9-]*'
  r'''(?:[ \t]+[A-Za-z_:][A-Za-z0-9_.:-]*(?:[ \t]*=[ \t]*(?:[^ \t"'=<>`]+|'[^']*'|"[^"]*"))?)*'''
  r'[ \t]*/?>|</[A-Za-z][A-Za-z0-9-]*[ \t]*>)[ \t]*$',
);

/// How an HTML block ends: at a line containing a marker, or at a blank
/// line.
final class _HtmlBlock {
  const _HtmlBlock(this.endMarker);

  /// Null: ends before the next blank line.
  final RegExp? endMarker;
}

final class _BlockScanner {
  _BlockScanner(this.text);

  final String text;
  final List<_Run> _runs = <_Run>[];

  /// Where each heading starts, in document order: an ATX heading's line,
  /// a setext heading's first line. Filled by [runs].
  final List<int> headingStarts = <int>[];

  _Run? _paragraph;
  bool _tableOpen = false;
  String? _fence;
  _HtmlBlock? _html;
  bool _indentedCode = false;
  final List<int> _listColumns = <int>[];

  List<_Run> runs() {
    final List<(int, int)> lines = <(int, int)>[];
    // A front-matter block is not Markdown (ADR-019, section 6). Lines
    // start after it, and every offset stays one of the whole text.
    int start = splitFrontMatter(text).bodyStart;
    for (final Match br in _lineBreak.allMatches(text, start)) {
      lines.add((start, br.start));
      start = br.end;
    }
    lines.add((start, text.length));
    for (int i = 0; i < lines.length; i++) {
      final (int, int)? next = i + 1 < lines.length ? lines[i + 1] : null;
      _line(lines[i].$1, lines[i].$2, next);
    }
    _endParagraph();
    for (final _Run run in _runs) {
      run.source = run.segments
          .map(((int, int) s) => text.substring(s.$1, s.$2))
          .join('\n');
    }
    return _runs;
  }

  void _endParagraph() {
    _paragraph = null;
    _tableOpen = false;
  }

  void _line(int start, int end, (int, int)? next) {
    // Block quote markers are container prefixes; strip them.
    int at = start;
    String line = text.substring(at, end);
    for (
      Match? m = _quoteMarker.matchAsPrefix(line);
      m != null;
      m = _quoteMarker.matchAsPrefix(line)
    ) {
      at += m.end;
      line = line.substring(m.end);
    }
    final bool blank = line.trim().isEmpty;

    if (_fence != null) {
      final RegExpMatch? close = _fenceOpen.firstMatch(_dedent(line));
      if (close != null &&
          close[1]![0] == _fence![0] &&
          close[1]!.length >= _fence!.length &&
          close[2]!.trim().isEmpty) {
        _fence = null;
      }
      return;
    }
    if (_html != null) {
      final RegExp? marker = _html!.endMarker;
      if (marker == null ? blank : marker.hasMatch(line)) {
        _html = null;
      }
      return;
    }
    if (blank) {
      _endParagraph();
      return;
    }

    // List items: pop the ones this line is not indented into.
    final int indent = _indentOf(line);
    while (_listColumns.isNotEmpty &&
        indent < _listColumns.last &&
        _paragraph == null) {
      _listColumns.removeLast();
    }
    final int base = _listColumns.isEmpty ? 0 : _listColumns.last;

    if (_indentedCode) {
      if (indent - base >= 4) {
        return;
      }
      _indentedCode = false;
    }
    if (_paragraph == null && indent - base >= 4) {
      _indentedCode = true;
      return;
    }

    // Leading list markers open items; the rest of the line is the item's
    // first line. Columns are measured on the whole line.
    int offset = 0;
    int column = base;
    bool startsItem = false;
    while (true) {
      final String rest = line.substring(offset);
      final int skip = _leading(rest, column - _columnOf(line, offset));
      final String dedented = rest.substring(skip);
      if (_thematicBreak.hasMatch(dedented) ||
          (_paragraph != null && _setextUnderline.hasMatch(dedented))) {
        break;
      }
      final RegExpMatch? marker = _listMarker.firstMatch(dedented);
      if (marker == null) {
        break;
      }
      final int markerStart = offset + skip + marker[1]!.length;
      final int width = marker[2]!.length;
      final String gap = marker[3]!;
      final int gapColumns = gap.isEmpty || gap.length > 4 ? 1 : gap.length;
      _endParagraph();
      column = _columnOf(line, markerStart) + width + gapColumns;
      _listColumns.add(column);
      startsItem = true;
      offset = markerStart + width + (gap.length > 4 ? 1 : gap.length);
      if (offset >= line.length) {
        return; // An empty item.
      }
    }

    _block(line.substring(offset), at + offset, next, dedent: !startsItem);
  }

  void _block(String line, int at, (int, int)? next, {required bool dedent}) {
    if (_skipDelimiter) {
      _skipDelimiter = false;
      return;
    }
    final String dedented = dedent ? _dedent(line) : line;
    final RegExpMatch? fence = _fenceOpen.firstMatch(dedented);
    if (fence != null && !(fence[1]![0] == '`' && fence[2]!.contains('`'))) {
      _endParagraph();
      _fence = fence[1];
      return;
    }
    if (_atxHeading.hasMatch(dedented)) {
      _endParagraph();
      headingStarts.add(at);
      _runs.add(_Run()..segments.add((at, at + line.length)));
      return;
    }
    if (_paragraph != null && !_tableOpen && _setextUnderline.hasMatch(line)) {
      // The paragraph above was a setext heading.
      headingStarts.add(_paragraph!.segments.first.$1);
      _endParagraph();
      return;
    }
    if (_thematicBreak.hasMatch(dedented)) {
      _endParagraph();
      return;
    }
    final _HtmlBlock? html = _htmlStart(line);
    if (html != null) {
      _endParagraph();
      // A block whose end marker is on its first line ends right there.
      final RegExp? marker = html.endMarker;
      if (marker == null || !marker.hasMatch(line.substring(1))) {
        _html = html;
      }
      return;
    }
    if (_tableOpen) {
      _tableRow(line, at);
      return;
    }
    if (_paragraph == null && next != null && line.contains('|')) {
      final String nextLine = text.substring(next.$1, next.$2);
      if (_tableDelimiter.hasMatch(nextLine) && nextLine.contains('-')) {
        _tableRow(line, at);
        _tableOpen = true;
        _skipDelimiter = true;
        return;
      }
    }
    if (_paragraph == null && _linkDefinition.hasMatch(line)) {
      return;
    }
    final _Run paragraph = _paragraph ??= () {
      final _Run run = _Run();
      _runs.add(run);
      return run;
    }();
    paragraph.segments.add((at, at + line.length));
  }

  bool _skipDelimiter = false;

  void _tableRow(String line, int at) {
    // Cells split at unescaped pipes, before any inline parsing.
    int cellStart = 0;
    for (int i = 0; i < line.length; i++) {
      final int unit = line.codeUnitAt(i);
      if (unit == 0x5C && i + 1 < line.length) {
        i++;
      } else if (unit == 0x7C) {
        _runs.add(_Run(table: true)..segments.add((at + cellStart, at + i)));
        cellStart = i + 1;
      }
    }
    _runs.add(
      _Run(table: true)..segments.add((at + cellStart, at + line.length)),
    );
  }

  _HtmlBlock? _htmlStart(String line) {
    if (_htmlRaw.hasMatch(line)) {
      return _HtmlBlock(
        RegExp(r'</(?:script|pre|style|textarea)>', caseSensitive: false),
      );
    }
    final String trimmed = line.trimLeft();
    if (line.length - trimmed.length > 3 || !trimmed.startsWith('<')) {
      return null;
    }
    if (trimmed.startsWith('<!--')) {
      return _HtmlBlock(RegExp('-->'));
    }
    if (trimmed.startsWith('<?')) {
      return _HtmlBlock(RegExp(r'\?>'));
    }
    if (trimmed.startsWith('<![CDATA[')) {
      return _HtmlBlock(RegExp(r'\]\]>'));
    }
    if (RegExp(r'^<![A-Za-z]').hasMatch(trimmed)) {
      return _HtmlBlock(RegExp('>'));
    }
    final RegExpMatch? tag = _htmlBlockTag.firstMatch(line);
    if (tag != null && _htmlBlockTags.contains(tag[1]!.toLowerCase())) {
      return const _HtmlBlock(null);
    }
    if (_paragraph == null && _htmlCompleteTag.hasMatch(line)) {
      return const _HtmlBlock(null);
    }
    return null;
  }

  /// [line] without the indentation of the innermost list item.
  String _dedent(String line) {
    final int base = _listColumns.isEmpty ? 0 : _listColumns.last;
    return line.substring(_leading(line, base));
  }

  /// How many leading characters of [line] make up [columns] columns of
  /// indentation, at most.
  static int _leading(String line, int columns) {
    int column = 0;
    int i = 0;
    while (i < line.length && column < columns) {
      final int unit = line.codeUnitAt(i);
      if (unit == 0x20) {
        column++;
      } else if (unit == 0x09) {
        column = (column ~/ 4 + 1) * 4;
      } else {
        break;
      }
      i++;
    }
    return i;
  }

  static int _indentOf(String line) => _columnOf(line, _leading(line, 1 << 30));

  /// The column at character [index] of [line], with tabs to multiples
  /// of four.
  static int _columnOf(String line, int index) {
    int column = 0;
    for (int i = 0; i < index && i < line.length; i++) {
      column = line.codeUnitAt(i) == 0x09 ? (column ~/ 4 + 1) * 4 : column + 1;
    }
    return column;
  }
}

// --- Inlines ----------------------------------------------------------------

final RegExp _autolink = RegExp(
  r'<(?:[A-Za-z][A-Za-z0-9.+-]{1,31}:[^<>\x00-\x20]*'
  r"|[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*)>",
);
final RegExp _inlineHtml = RegExp(
  r'<(?:[A-Za-z][A-Za-z0-9-]*'
  r'''(?:\s+[A-Za-z_:][A-Za-z0-9_.:-]*(?:\s*=\s*(?:[^\s"'=<>`]+|'[^']*'|"[^"]*"))?)*'''
  r'\s*/?>'
  r'|/[A-Za-z][A-Za-z0-9-]*\s*>'
  r'|!--[\s\S]*?-->'
  r'|\?[\s\S]*?\?>'
  r'|![A-Za-z][^>]*>'
  r'|!\[CDATA\[[\s\S]*?\]\]>)',
);
const String _asciiPunctuation = r'''!"#$%&'()*+,-./:;<=>?@[\]^_`{|}~''';

/// The longest run of tag characters; matched by code point.
final RegExp _tagRun = RegExp(r'[\p{L}\p{M}\p{Nd}_\-/]+', unicode: true);
final RegExp _whitespace = RegExp(r'\s');

void _scanInline(_Run run, List<LocatedWikiLink> found, List<LocatedTag> tags) {
  final String s = run.source;
  // Candidates inside an open `[` may turn out to be Markdown link text.
  final List<int> openers = <int>[];
  final int firstOfRun = found.length;
  final int firstTagOfRun = tags.length;
  int i = 0;
  while (i < s.length) {
    final int unit = s.codeUnitAt(i);
    switch (unit) {
      case 0x23: // #
        if (i == 0 || _whitespace.hasMatch(s[i - 1])) {
          final Match? m = _tagRun.matchAsPrefix(s, i + 1);
          if (m != null) {
            String name = m.group(0)!;
            while (name.endsWith('/')) {
              name = name.substring(0, name.length - 1);
            }
            if (isTagName(name)) {
              // A run joins its lines with line breaks, and a name never
              // contains one, so one offset places it.
              final int start = _source(run, i);
              tags.add(LocatedTag(start, start + 1 + name.length, Tag(name)));
            }
            i = m.end;
            continue;
          }
        }
      case 0x5C: // backslash
        if (i + 1 < s.length && _asciiPunctuation.contains(s[i + 1])) {
          i += 2;
          continue;
        }
      case 0x60: // backtick
        int n = 1;
        while (i + n < s.length && s.codeUnitAt(i + n) == 0x60) {
          n++;
        }
        final int close = _closingBackticks(s, i + n, n);
        i = close < 0 ? i + n : close + n;
        continue;
      case 0x3C: // <
        final Match? m =
            _autolink.matchAsPrefix(s, i) ?? _inlineHtml.matchAsPrefix(s, i);
        if (m != null) {
          i = m.end;
          continue;
        }
      case 0x21: // !
        if (i + 1 < s.length && s.codeUnitAt(i + 1) == 0x5B) {
          final Match? embed = wikiLinkPattern.matchAsPrefix(s, i + 1);
          if (embed != null) {
            i = embed.end; // An embed is literal text.
            continue;
          }
          openers.add(i + 1);
          i += 2;
          continue;
        }
      case 0x5B: // [
        final Match? m = wikiLinkPattern.matchAsPrefix(s, i);
        if (m != null) {
          final String inner = m.group(1)!;
          final WikiLinkParts? parts = parseWikiLinkInner(
            inner,
            escapedPipes: run.table,
          );
          if (parts != null) {
            found.add(
              LocatedWikiLink(
                _source(run, i),
                _source(run, m.end - 1) + 1,
                // A wiki link never spans lines: one offset moves it all.
                parts.shifted(_source(run, i + 2)),
              ),
            );
          }
          i = m.end;
          continue;
        }
        openers.add(i);
      case 0x5D: // ]
        if (openers.isNotEmpty) {
          final int opener = openers.removeLast();
          if (i + 1 < s.length && s.codeUnitAt(i + 1) == 0x28) {
            final int close = _destinationEnd(s, i + 2);
            if (close >= 0) {
              // A Markdown link or image: wiki links in its text are text.
              final int openerSource = _source(run, opener);
              while (found.length > firstOfRun &&
                  found.last.start > openerSource) {
                found.removeLast();
              }
              while (tags.length > firstTagOfRun &&
                  tags.last.start > openerSource) {
                tags.removeLast();
              }
              i = close + 1;
              continue;
            }
          }
        }
    }
    i++;
  }
}

/// The start of the next run of exactly [n] backticks at or after [from],
/// or -1.
int _closingBackticks(String s, int from, int n) {
  int i = from;
  while (i < s.length) {
    if (s.codeUnitAt(i) != 0x60) {
      i++;
      continue;
    }
    int run = 1;
    while (i + run < s.length && s.codeUnitAt(i + run) == 0x60) {
      run++;
    }
    if (run == n) {
      return i;
    }
    i += run;
  }
  return -1;
}

/// The index of the `)` that ends an inline link destination and title
/// starting at [from], or -1 when there is none.
int _destinationEnd(String s, int from) {
  int depth = 0;
  int i = from;
  if (i < s.length && s.codeUnitAt(i) == 0x3C) {
    final int close = s.indexOf('>', i);
    if (close < 0) {
      return -1;
    }
    i = close + 1;
  }
  while (i < s.length) {
    final int unit = s.codeUnitAt(i);
    if (unit == 0x5C) {
      i += 2;
      continue;
    }
    if (unit == 0x22 || unit == 0x27) {
      final int close = s.indexOf(s[i], i + 1);
      if (close < 0) {
        return -1;
      }
      i = close + 1;
      continue;
    }
    if (unit == 0x28) {
      depth++;
    } else if (unit == 0x29) {
      if (depth == 0) {
        return i;
      }
      depth--;
    }
    i++;
  }
  return -1;
}

/// The source offset of [index] in [run]'s joined text.
int _source(_Run run, int index) {
  int offset = index;
  for (final (int, int) segment in run.segments) {
    final int length = segment.$2 - segment.$1;
    if (offset <= length) {
      return segment.$1 + offset;
    }
    offset -= length + 1;
  }
  return run.segments.last.$2;
}
