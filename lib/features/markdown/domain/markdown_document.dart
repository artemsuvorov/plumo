/// The app's own model of a parsed Markdown note.
///
/// It is the single description of a note's structure: the Reading view
/// draws it, and link, heading, and tag indexing (M4) read it. It is plain
/// immutable data with no Flutter or parser-package types, so it can be
/// built in a background isolate and used anywhere.
///
/// The model has no source positions; see `source_scanner.dart` for those.
library;

final class MarkdownDocument {
  const MarkdownDocument(this.blocks);

  static const MarkdownDocument empty = MarkdownDocument(<MarkdownBlock>[]);

  final List<MarkdownBlock> blocks;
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
      case LineBreakInline():
        out.write(' ');
    }
  }
  return out.toString();
}
