import 'package:markdown/markdown.dart' as md;

import '../domain/markdown_document.dart';

/// Parses Markdown source into the app's [MarkdownDocument] using
/// `package:markdown` (CommonMark plus GitHub tables, strikethrough, task
/// lists, and autolinks).
///
/// This is the only file that sees the parser package's types, so the
/// parser can be replaced without touching the model's users. It is the
/// authority on a note's structure. It never throws on malformed Markdown
/// and never changes [source].
MarkdownDocument parseMarkdown(String source) {
  final md.Document document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    // Keep the text as written; nothing here is rendered as HTML.
    encodeHtml: false,
  );
  return MarkdownDocument(_blocks(document.parse(source)));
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

List<MarkdownInline> _inlines(List<md.Node>? nodes) {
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
      'em' => StyledInline(InlineStyle.emphasis, _inlines(node.children)),
      'strong' => StyledInline(InlineStyle.strong, _inlines(node.children)),
      'del' => StyledInline(InlineStyle.strikethrough, _inlines(node.children)),
      'code' => CodeInline(node.textContent),
      'a' => LinkInline(node.attributes['href'] ?? '', _inlines(node.children)),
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
