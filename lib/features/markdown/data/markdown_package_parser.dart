import 'package:markdown/markdown.dart' as md;

import '../domain/front_matter.dart';
import '../domain/markdown_document.dart';
import '../domain/tag_name.dart';
import '../domain/wiki_link.dart';
import 'yaml_front_matter_reader.dart';

/// Parses Markdown source into the app's [MarkdownDocument] using
/// `package:markdown` (CommonMark plus GitHub tables, strikethrough, task
/// lists, and autolinks).
///
/// This is the only file that sees the parser package's types, so the
/// parser can be replaced without touching the model's users. It is the
/// authority on a note's structure. It never throws on malformed Markdown
/// and never changes [source].
///
/// A front-matter block is not Markdown (ADR-019, section 6): only the
/// body after it is parsed. The model has no source offsets, so nothing
/// needs shifting; the locator skips the same block and keeps its
/// offsets in the whole text.
MarkdownDocument parseMarkdown(String source) {
  final md.Document document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    // Keep the text as written; nothing here is rendered as HTML.
    encodeHtml: false,
    inlineSyntaxes: <md.InlineSyntax>[
      _WikiLinkSyntax(),
      _TagSyntax(),
      // Registering any syntax makes the package step through text one
      // character at a time; this passes whole runs of words (ASCII or
      // not) as text again, stopping before whitespace as its own fast
      // path does, so autolinks and emphasis still see their characters.
      // Safe because the wiki-link syntax starts only at [ or !.
      md.TextSyntax(
        r'[ \tA-Za-z0-9\u0080-\uFFFF]*[A-Za-z0-9\u0080-\uFFFF](?=\s)',
      ),
    ],
  );
  final FrontMatterSplit split = splitFrontMatter(source);
  final FrontMatterBlock? block = split.block;
  return MarkdownDocument(
    _blocks(document.parse(source.substring(split.bodyStart))),
    frontMatter: block == null ? null : readFrontMatter(source, block),
  );
}

const Set<String> _blockTags = <String>{
  'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'p', 'pre', 'blockquote', 'ul', 'ol',
  'table', 'hr', //
};

List<MarkdownBlock> _blocks(List<md.Node>? nodes) {
  final List<MarkdownBlock> out = <MarkdownBlock>[];
  final List<md.Node> inlineRun = <md.Node>[];
  void flushInlineRun() {
    final List<MarkdownInline> inlines = _inlines(inlineRun);
    inlineRun.clear();
    if (plainTextOf(inlines).trim().isNotEmpty || inlines.any(_isImage)) {
      out.add(ParagraphBlock(inlines));
    }
  }

  for (final md.Node node in nodes ?? const <md.Node>[]) {
    if (node is md.Element && _blockTags.contains(node.tag)) {
      flushInlineRun();
      out.add(_block(node));
    } else if (node is md.Element && node.tag == 'input') {
      // The checkbox of a task item is read by _listItem.
      continue;
    } else {
      // Inline content that is not wrapped in a block: the text of a tight
      // list item, or raw HTML, which is shown as the literal text it is.
      inlineRun.add(node);
    }
  }
  flushInlineRun();
  return out;
}

bool _isImage(MarkdownInline inline) => inline is ImageInline;

MarkdownBlock _block(md.Element e) {
  switch (e.tag) {
    case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
      return HeadingBlock(int.parse(e.tag.substring(1)), _inlines(e.children));
    case 'p':
      return ParagraphBlock(_inlines(e.children));
    case 'pre':
      final md.Node? code = e.children?.firstOrNull;
      final String? cls = code is md.Element ? code.attributes['class'] : null;
      final String text = e.textContent;
      return CodeBlock(
        text.endsWith('\n') ? text.substring(0, text.length - 1) : text,
        language: cls != null && cls.startsWith('language-')
            ? cls.substring('language-'.length)
            : null,
      );
    case 'blockquote':
      return QuoteBlock(_blocks(e.children));
    case 'ul' || 'ol':
      return ListBlock(
        <ListItem>[
          for (final md.Node item in e.children ?? const <md.Node>[])
            if (item is md.Element) _listItem(item),
        ],
        ordered: e.tag == 'ol',
        start: int.tryParse(e.attributes['start'] ?? '') ?? 1,
      );
    case 'table':
      final List<List<List<MarkdownInline>>> rows =
          <List<List<MarkdownInline>>>[];
      void collectRows(md.Element parent) {
        for (final md.Node child in parent.children ?? const <md.Node>[]) {
          if (child is! md.Element) {
            continue;
          }
          if (child.tag == 'tr') {
            rows.add(<List<MarkdownInline>>[
              for (final md.Node cell in child.children ?? const <md.Node>[])
                if (cell is md.Element) _inlines(cell.children),
            ]);
          } else {
            collectRows(child);
          }
        }
      }

      collectRows(e);
      return TableBlock(
        rows.isEmpty ? const <List<MarkdownInline>>[] : rows.first,
        rows.skip(1).toList(),
      );
    case 'hr':
      return const RuleBlock();
    default:
      return LiteralBlock(e.textContent);
  }
}

ListItem _listItem(md.Element li) {
  final List<md.Node> children = li.children ?? const <md.Node>[];
  // The checkbox of a task item is the first node of the item, or of its
  // first paragraph when the list is loose.
  md.Node? first = children.firstOrNull;
  if (first is md.Element && first.tag == 'p') {
    first = first.children?.firstOrNull;
  }
  final bool? checked = first is md.Element && first.tag == 'input'
      ? first.attributes['checked'] == 'true'
      : null;
  return ListItem(_blocks(children), checked: checked);
}

/// `[[wiki links]]` (ADR-011). Custom syntaxes are tried before the
/// built-in ones at every position, so a wiki link wins over a Markdown
/// link starting at the same bracket. An embed (`![[...]]`) and text that
/// is not a link (`[[]]`) are kept as literal text.
class _WikiLinkSyntax extends md.InlineSyntax {
  _WikiLinkSyntax() : super('!?${wikiLinkPattern.pattern}');

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final String raw = match[0]!;
    final WikiLinkParts? parts = raw.startsWith('!')
        ? null
        : parseWikiLinkInner(match[1]!);
    if (parts == null) {
      parser.addNode(md.Text(raw));
      return true;
    }
    parser.addNode(_WikiLinkElement(raw, parts));
    return true;
  }
}

/// Inline `#tags` (ADR-019, section 5): `#` at the start of the inline
/// text or after whitespace, then a tag name. Code spans, autolinks,
/// inline HTML, escapes, and wiki links are consumed by their own syntax
/// before the parser reaches a `#` inside them, so the exclusions match
/// the locator's. The package compiles a syntax's pattern without
/// Unicode mode, so matching is done here with one that has it.
class _TagSyntax extends md.InlineSyntax {
  _TagSyntax() : super('#', startCharacter: 0x23);

  static final RegExp _run = RegExp(r'[\p{L}\p{M}\p{Nd}_\-/]+', unicode: true);
  static final RegExp _whitespace = RegExp(r'\s');

  @override
  bool tryMatch(md.InlineParser parser, [int? startMatchPos]) {
    final int start = startMatchPos ?? parser.pos;
    final String source = parser.source;
    if (source.codeUnitAt(start) != 0x23 ||
        (start > 0 && !_whitespace.hasMatch(source[start - 1]))) {
      return false;
    }
    final Match? run = _run.matchAsPrefix(source, start + 1);
    if (run == null) {
      return false;
    }
    String name = run[0]!;
    while (name.endsWith('/')) {
      name = name.substring(0, name.length - 1);
    }
    parser.writeText();
    if (isTagName(name)) {
      parser.addNode(_TagElement(name));
      // A trailing slash is text after the tag.
      parser.consume(1 + name.length);
    } else {
      parser.addNode(md.Text('#${run[0]}'));
      parser.consume(1 + run[0]!.length);
    }
    return true;
  }

  @override
  bool onMatch(md.InlineParser parser, Match match) => false;
}

class _TagElement extends md.Element {
  _TagElement(this.name) : super('tag', <md.Node>[md.Text('#$name')]);

  final String name;
}

/// Carries the parsed parts to the adapter; its text is the link as
/// written, which is what an image's alt text or a Markdown link's text
/// shows when a wiki link appears inside one.
class _WikiLinkElement extends md.Element {
  _WikiLinkElement(String raw, this.parts)
    : super('wikilink', <md.Node>[md.Text(raw)]);

  final WikiLinkParts parts;
}

List<MarkdownInline> _inlines(List<md.Node>? nodes, {bool inLink = false}) {
  final List<MarkdownInline> out = <MarkdownInline>[];
  for (final md.Node node in nodes ?? const <md.Node>[]) {
    if (node is! md.Element) {
      if (node.textContent.isNotEmpty) {
        // A line ending inside a paragraph is a soft break, which reads as
        // a space (CommonMark); only a hard break (`br`) starts a new line.
        out.add(TextInline(node.textContent.replaceAll('\n', ' ')));
      }
      continue;
    }
    if (node.tag == 'input') {
      // The checkbox of a task item is read by _listItem.
      continue;
    }
    out.add(switch (node.tag) {
      // Inside a Markdown link's text a wiki link is not a link (ADR-011).
      'wikilink' when inLink => TextInline(node.textContent),
      'wikilink' => WikiLinkInline((node as _WikiLinkElement).parts),
      // Inside a Markdown link's text a tag is that text too.
      'tag' when inLink => TextInline(node.textContent),
      'tag' => TagInline(Tag((node as _TagElement).name)),
      'em' => StyledInline(
        InlineStyle.emphasis,
        _inlines(node.children, inLink: inLink),
      ),
      'strong' => StyledInline(
        InlineStyle.strong,
        _inlines(node.children, inLink: inLink),
      ),
      'del' => StyledInline(
        InlineStyle.strikethrough,
        _inlines(node.children, inLink: inLink),
      ),
      'code' => CodeInline(node.textContent),
      'a' => LinkInline(
        node.attributes['href'] ?? '',
        _inlines(node.children, inLink: true),
      ),
      'img' => ImageInline(
        node.attributes['src'] ?? '',
        node.attributes['alt'] ?? '',
      ),
      'br' => const LineBreakInline(),
      _ => TextInline(node.textContent),
    });
  }
  return out;
}
