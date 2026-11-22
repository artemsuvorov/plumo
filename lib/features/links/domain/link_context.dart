import '../../markdown/domain/markdown_document.dart';

/// The words around a wiki link, for showing where a note is linked from:
/// the plain text of the paragraph, heading, or table cell that holds the
/// link, shortened around it, with the link's own text at [start]..[end].
final class LinkContext {
  const LinkContext(this.text, this.start, this.end);

  final String text;
  final int start;
  final int end;

  @override
  String toString() =>
      '${text.substring(0, start)}[${text.substring(start, end)}]'
      '${text.substring(end)}';
}

/// The context of every wiki link of [document], in the order of
/// [wikiLinksOf]. At most [room] characters are kept on each side of a
/// link.
List<LinkContext> linkContextsOf(MarkdownDocument document, {int room = 80}) {
  final List<LinkContext> out = <LinkContext>[];

  void container(List<MarkdownInline> inlines) {
    final StringBuffer text = StringBuffer();
    final List<(int, int)> spans = <(int, int)>[];
    void walk(List<MarkdownInline> nodes) {
      for (final MarkdownInline node in nodes) {
        switch (node) {
          case TextInline(text: final String t) ||
              CodeInline(text: final String t):
            text.write(t);
          case StyledInline(:final List<MarkdownInline> children) ||
              LinkInline(:final List<MarkdownInline> children):
            walk(children);
          case ImageInline(:final String alt):
            text.write(alt);
          case LineBreakInline():
            text.write(' ');
          case TagInline(:final tag):
            text.write('#${tag.name}');
          case WikiLinkInline(:final parts):
            final int start = text.length;
            text.write(parts.text);
            spans.add((start, text.length));
        }
      }
    }

    walk(inlines);
    final String whole = text.toString();
    for (final (int start, int end) in spans) {
      out.add(_around(whole, start, end, room));
    }
  }

  void blocks(List<MarkdownBlock> nodes) {
    for (final MarkdownBlock block in nodes) {
      switch (block) {
        case HeadingBlock(inlines: final List<MarkdownInline> content) ||
            ParagraphBlock(inlines: final List<MarkdownInline> content):
          container(content);
        case QuoteBlock(:final List<MarkdownBlock> children):
          blocks(children);
        case ListBlock(:final List<ListItem> items):
          for (final ListItem item in items) {
            blocks(item.children);
          }
        case TableBlock(:final header, :final rows):
          for (final List<MarkdownInline> cell in header) {
            container(cell);
          }
          for (final List<List<MarkdownInline>> row in rows) {
            for (final List<MarkdownInline> cell in row) {
              container(cell);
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

/// [text] cut to at most [room] characters on each side of [start]..[end],
/// with an ellipsis where it was cut and outer spaces trimmed.
LinkContext _around(String text, int start, int end, int room) {
  int from = start - room < 0 ? 0 : start - room;
  int to = end + room > text.length ? text.length : end + room;
  while (from < start && text[from] == ' ') {
    from++;
  }
  while (to > end && text[to - 1] == ' ') {
    to--;
  }
  final String head = from > 0 ? '…' : '';
  final String tail = to < text.length ? '…' : '';
  return LinkContext(
    '$head${text.substring(from, to)}$tail',
    start - from + head.length,
    end - from + head.length,
  );
}
