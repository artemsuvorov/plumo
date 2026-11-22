/// The app's own model of a parsed Markdown note.
///
/// It is the single description of a note's structure: the Reading view
/// draws it, and link, heading, and tag indexing (M4) read it. It is plain
/// immutable data with no Flutter or parser-package types, so it can be
/// built in a background isolate and used anywhere.
///
/// The model has no source positions; `wiki_link_locator.dart` finds those
/// of wiki links, and `source_scanner.dart` those the editor styles.
library;

import 'front_matter.dart';
import 'tag_name.dart';
import 'wiki_link.dart';

final class MarkdownDocument {
  const MarkdownDocument(this.blocks, {this.frontMatter});

  static const MarkdownDocument empty = MarkdownDocument(<MarkdownBlock>[]);

  /// The body's blocks. A front-matter block is never among them.
  final List<MarkdownBlock> blocks;

  /// The note's front matter as read (ADR-019), or null when it has none.
  /// An unclosed block is no front matter: it is in [blocks] as Markdown.
  final FrontMatter? frontMatter;
}

sealed class MarkdownBlock {
  const MarkdownBlock();
}

final class HeadingBlock extends MarkdownBlock {
  const HeadingBlock(this.level, this.inlines);

  /// 1 to 6.
  final int level;
  final List<MarkdownInline> inlines;
}

final class ParagraphBlock extends MarkdownBlock {
  const ParagraphBlock(this.inlines);

  final List<MarkdownInline> inlines;
}

final class CodeBlock extends MarkdownBlock {
  const CodeBlock(this.text, {this.language});

  /// The code without its fence lines and without a final line break.
  final String text;

  /// The first word after the opening fence, if any.
  final String? language;
}

final class QuoteBlock extends MarkdownBlock {
  const QuoteBlock(this.children);

  final List<MarkdownBlock> children;
}

final class ListBlock extends MarkdownBlock {
  const ListBlock(this.items, {required this.ordered, this.start = 1});

  final bool ordered;

  /// The number of the first item of an ordered list.
  final int start;
  final List<ListItem> items;
}

final class ListItem {
  const ListItem(this.children, {this.checked});

  /// Null for an ordinary item; whether a task item is ticked otherwise.
  final bool? checked;
  final List<MarkdownBlock> children;
}

final class TableBlock extends MarkdownBlock {
  const TableBlock(this.header, this.rows);

  final List<List<MarkdownInline>> header;
  final List<List<List<MarkdownInline>>> rows;
}

final class RuleBlock extends MarkdownBlock {
  const RuleBlock();
}

/// Content the app does not render, such as raw HTML, kept as literal text
/// so that nothing in a note is ever hidden or shown as an error.
final class LiteralBlock extends MarkdownBlock {
  const LiteralBlock(this.text);

  final String text;
}

sealed class MarkdownInline {
  const MarkdownInline();
}

final class TextInline extends MarkdownInline {
  const TextInline(this.text);

  final String text;
}

enum InlineStyle { emphasis, strong, strikethrough }

final class StyledInline extends MarkdownInline {
  const StyledInline(this.style, this.children);

  final InlineStyle style;
  final List<MarkdownInline> children;
}

final class CodeInline extends MarkdownInline {
  const CodeInline(this.text);

  final String text;
}

final class LinkInline extends MarkdownInline {
  const LinkInline(this.destination, this.children);

  /// The link target exactly as written in the note. It is not validated
  /// here; see `link_target.dart`.
  final String destination;
  final List<MarkdownInline> children;
}

/// A `[[wiki link]]` to another note or a heading (ADR-011). Its target is
/// not resolved here; the model only says what the link is.
final class WikiLinkInline extends MarkdownInline {
  const WikiLinkInline(this.parts);

  final WikiLinkParts parts;
}

/// An inline `#tag` (ADR-019, section 5). Inside a Markdown link's text it
/// is that link's text instead, as a wiki link is.
final class TagInline extends MarkdownInline {
  const TagInline(this.tag);

  final Tag tag;
}

final class ImageInline extends MarkdownInline {
  const ImageInline(this.source, this.alt);

  final String source;
  final String alt;
}

final class LineBreakInline extends MarkdownInline {
  const LineBreakInline();
}

/// The text of [inlines] without any formatting.
String plainTextOf(List<MarkdownInline> inlines) {
  final StringBuffer out = StringBuffer();
  for (final MarkdownInline node in inlines) {
    switch (node) {
      case TextInline(:final String text) || CodeInline(:final String text):
        out.write(text);
      case StyledInline(:final List<MarkdownInline> children) ||
          LinkInline(:final List<MarkdownInline> children):
        out.write(plainTextOf(children));
      case ImageInline(:final String alt):
        out.write(alt);
      case WikiLinkInline(:final WikiLinkParts parts):
        out.write(parts.text);
      case TagInline(:final Tag tag):
        out.write('#${tag.name}');
      case LineBreakInline():
        out.write(' ');
    }
  }
  return out.toString();
}

/// The wiki links of [document] in source order: blocks from top to
/// bottom, a table's header before its rows, a list item's blocks in order.
List<WikiLinkInline> wikiLinksOf(MarkdownDocument document) => <WikiLinkInline>[
  for (final MarkdownInline node in _inlinesOf(document))
    if (node is WikiLinkInline) node,
];

/// The inline tags of [document] in source order, as [wikiLinksOf].
List<TagInline> tagsOf(MarkdownDocument document) => <TagInline>[
  for (final MarkdownInline node in _inlinesOf(document))
    if (node is TagInline) node,
];

/// Every inline node of [document] in source order, nested ones after
/// the node that holds them.
List<MarkdownInline> _inlinesOf(MarkdownDocument document) {
  final List<MarkdownInline> out = <MarkdownInline>[];
  void inlines(List<MarkdownInline> nodes) {
    for (final MarkdownInline node in nodes) {
      out.add(node);
      switch (node) {
        case StyledInline(:final List<MarkdownInline> children) ||
            LinkInline(:final List<MarkdownInline> children):
          inlines(children);
        case TextInline() ||
            CodeInline() ||
            ImageInline() ||
            WikiLinkInline() ||
            TagInline() ||
            LineBreakInline():
          break;
      }
    }
  }

  void blocks(List<MarkdownBlock> nodes) {
    for (final MarkdownBlock block in nodes) {
      switch (block) {
        case HeadingBlock(inlines: final List<MarkdownInline> content) ||
            ParagraphBlock(inlines: final List<MarkdownInline> content):
          inlines(content);
        case QuoteBlock(:final List<MarkdownBlock> children):
          blocks(children);
        case ListBlock(:final List<ListItem> items):
          for (final ListItem item in items) {
            blocks(item.children);
          }
        case TableBlock(:final header, :final rows):
          for (final List<MarkdownInline> cell in header) {
            inlines(cell);
          }
          for (final List<List<MarkdownInline>> row in rows) {
            for (final List<MarkdownInline> cell in row) {
              inlines(cell);
            }
          }
        case CodeBlock() || RuleBlock() || LiteralBlock():
          break;
      }
    }
  }

  blocks(document.blocks);
  return out;
}
