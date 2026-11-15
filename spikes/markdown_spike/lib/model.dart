/// Spike: an app-owned Markdown document model produced by an adapter over
/// `package:markdown`. Nothing outside this file sees `markdown` types.
library;

import 'package:markdown/markdown.dart' as md;

// ---- Model -----------------------------------------------------------------

sealed class MdBlock {
  const MdBlock();
}

final class MdHeading extends MdBlock {
  const MdHeading(this.level, this.inlines);
  final int level;
  final List<MdInline> inlines;
}

final class MdParagraph extends MdBlock {
  const MdParagraph(this.inlines);
  final List<MdInline> inlines;
}

final class MdCodeBlock extends MdBlock {
  const MdCodeBlock(this.text, this.language);
  final String text;
  final String? language;
}

final class MdQuote extends MdBlock {
  const MdQuote(this.children);
  final List<MdBlock> children;
}

final class MdList extends MdBlock {
  const MdList(this.items, {required this.ordered});
  final bool ordered;
  final List<MdListItem> items;
}

final class MdListItem {
  const MdListItem(this.children, {this.checked});

  /// Null for an ordinary item; true/false for a task item.
  final bool? checked;
  final List<MdBlock> children;
}

final class MdTable extends MdBlock {
  const MdTable(this.header, this.rows);
  final List<List<MdInline>> header;
  final List<List<List<MdInline>>> rows;
}

final class MdRule extends MdBlock {
  const MdRule();
}

/// Anything the model does not understand, kept as literal text.
final class MdLiteral extends MdBlock {
  const MdLiteral(this.text);
  final String text;
}

sealed class MdInline {
  const MdInline();
}

final class MdText extends MdInline {
  const MdText(this.text);
  final String text;
}

enum MdStyle { emphasis, strong, strike }

final class MdStyled extends MdInline {
  const MdStyled(this.style, this.children);
  final MdStyle style;
  final List<MdInline> children;
}

final class MdCode extends MdInline {
  const MdCode(this.text);
  final String text;
}

final class MdLink extends MdInline {
  const MdLink(this.destination, this.children);
  final String destination;
  final List<MdInline> children;
}

final class MdWikiLink extends MdInline {
  const MdWikiLink(this.target, this.label);
  final String target;
  final String label;
}

final class MdImage extends MdInline {
  const MdImage(this.source, this.alt);
  final String source;
  final String alt;
}

final class MdLineBreak extends MdInline {
  const MdLineBreak();
}

final class MdDocument {
  const MdDocument(this.blocks);
  final List<MdBlock> blocks;

  /// Everything M4 needs from a note, taken from the same parse the renderer
  /// uses: headings (outline), links, wiki links (backlinks), tags.
  MdIndexEntry index() {
    final MdIndexEntry entry = MdIndexEntry();
    void inlines(List<MdInline> nodes) {
      for (final MdInline node in nodes) {
        switch (node) {
          case MdText(:final String text):
            for (final RegExpMatch m in _tag.allMatches(text)) {
              entry.tags.add(m.group(1)!);
            }
          case MdStyled(:final List<MdInline> children):
            inlines(children);
          case MdLink(
            :final String destination,
            :final List<MdInline> children,
          ):
            entry.links.add(destination);
            inlines(children);
          case MdWikiLink(:final String target):
            entry.wikiLinks.add(target);
          case MdImage(:final String source):
            entry.images.add(source);
          case MdCode() || MdLineBreak():
            break;
        }
      }
    }

    void blocks(List<MdBlock> nodes) {
      for (final MdBlock node in nodes) {
        switch (node) {
          case MdHeading(:final int level, inlines: final List<MdInline> i):
            entry.headings.add((level, plainText(i)));
            inlines(i);
          case MdParagraph(inlines: final List<MdInline> i):
            inlines(i);
          case MdQuote(:final List<MdBlock> children):
            blocks(children);
          case MdList(:final List<MdListItem> items):
            for (final MdListItem item in items) {
              blocks(item.children);
            }
          case MdTable(:final header, :final rows):
            header.forEach(inlines);
            for (final List<List<MdInline>> row in rows) {
              row.forEach(inlines);
            }
          case MdCodeBlock() || MdRule() || MdLiteral():
            break;
        }
      }
    }

    blocks(this.blocks);
    return entry;
  }
}

final RegExp _tag = RegExp(r'(?:^|\s)#([A-Za-z][\w/-]*)');

final class MdIndexEntry {
  final List<(int, String)> headings = <(int, String)>[];
  final List<String> links = <String>[];
  final List<String> wikiLinks = <String>[];
  final List<String> images = <String>[];
  final List<String> tags = <String>[];
}

String plainText(List<MdInline> inlines) {
  final StringBuffer out = StringBuffer();
  for (final MdInline node in inlines) {
    switch (node) {
      case MdText(:final String text) || MdCode(:final String text):
        out.write(text);
      case MdStyled(:final List<MdInline> children) ||
          MdLink(:final List<MdInline> children):
        out.write(plainText(children));
      case MdWikiLink(:final String label):
        out.write(label);
      case MdImage(:final String alt):
        out.write(alt);
      case MdLineBreak():
        out.write(' ');
    }
  }
  return out.toString();
}

// ---- Adapter over package:markdown -----------------------------------------

/// `[[Target]]` and `[[Target|label]]`.
final class _WikiLinkSyntax extends md.InlineSyntax {
  _WikiLinkSyntax() : super(r'\[\[([^\]\|\n]+)(?:\|([^\]\n]+))?\]\]');

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final String target = match.group(1)!.trim();
    final md.Element element = md.Element.text(
      'wikilink',
      (match.group(2) ?? target).trim(),
    )..attributes['target'] = target;
    parser.addNode(element);
    return true;
  }
}

MdDocument parseMarkdown(String source) {
  final md.Document document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    inlineSyntaxes: <md.InlineSyntax>[_WikiLinkSyntax()],
    encodeHtml: false,
  );
  return MdDocument(_blocks(document.parse(source)));
}

List<MdBlock> _blocks(List<md.Node>? nodes) {
  final List<MdBlock> out = <MdBlock>[];
  final List<md.Node> looseInlines = <md.Node>[];
  void flush() {
    if (looseInlines.isNotEmpty) {
      out.add(MdParagraph(_inlines(looseInlines)));
      looseInlines.clear();
    }
  }

  for (final md.Node node in nodes ?? const <md.Node>[]) {
    if (node is! md.Element || !_blockTags.contains(node.tag)) {
      // Tight list items hold inline nodes directly.
      looseInlines.add(node);
      continue;
    }
    flush();
    out.add(_block(node));
  }
  flush();
  return out;
}

const Set<String> _blockTags = <String>{
  'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'p', 'pre', 'blockquote', 'ul', 'ol',
  'table', 'hr', //
};

MdBlock _block(md.Element e) {
  switch (e.tag) {
    case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
      return MdHeading(int.parse(e.tag.substring(1)), _inlines(e.children));
    case 'p':
      return MdParagraph(_inlines(e.children));
    case 'pre':
      final md.Node? code = e.children?.firstOrNull;
      final String? cls = code is md.Element ? code.attributes['class'] : null;
      return MdCodeBlock(
        e.textContent,
        cls != null && cls.startsWith('language-') ? cls.substring(9) : null,
      );
    case 'blockquote':
      return MdQuote(_blocks(e.children));
    case 'ul' || 'ol':
      return MdList(<MdListItem>[
        for (final md.Node item in e.children ?? const <md.Node>[])
          if (item is md.Element) _listItem(item),
      ], ordered: e.tag == 'ol');
    case 'table':
      final List<List<List<MdInline>>> rows = <List<List<MdInline>>>[];
      void collect(md.Element section) {
        for (final md.Node row in section.children ?? const <md.Node>[]) {
          if (row is md.Element && row.tag == 'tr') {
            rows.add(<List<MdInline>>[
              for (final md.Node cell in row.children ?? const <md.Node>[])
                if (cell is md.Element) _inlines(cell.children),
            ]);
          } else if (row is md.Element) {
            collect(row);
          }
        }
      }

      collect(e);
      return MdTable(
        rows.isEmpty ? const <List<MdInline>>[] : rows.first,
        rows.skip(1).toList(),
      );
    case 'hr':
      return const MdRule();
    default:
      return MdLiteral(e.textContent);
  }
}

MdListItem _listItem(md.Element li) {
  bool? checked;
  final List<md.Node> children = <md.Node>[...?li.children];
  if (children.isNotEmpty) {
    final md.Node first = children.first;
    if (first is md.Element && first.tag == 'input') {
      checked = first.attributes['checked'] == 'true';
      children.removeAt(0);
    }
  }
  return MdListItem(_blocks(children), checked: checked);
}

List<MdInline> _inlines(List<md.Node>? nodes) {
  final List<MdInline> out = <MdInline>[];
  for (final md.Node node in nodes ?? const <md.Node>[]) {
    if (node is md.Text) {
      out.add(MdText(node.text));
    } else if (node is md.Element) {
      out.add(switch (node.tag) {
        'em' => MdStyled(MdStyle.emphasis, _inlines(node.children)),
        'strong' => MdStyled(MdStyle.strong, _inlines(node.children)),
        'del' => MdStyled(MdStyle.strike, _inlines(node.children)),
        'code' => MdCode(node.textContent),
        'a' => MdLink(node.attributes['href'] ?? '', _inlines(node.children)),
        'wikilink' => MdWikiLink(node.attributes['target']!, node.textContent),
        'img' => MdImage(
          node.attributes['src'] ?? '',
          node.attributes['alt'] ?? '',
        ),
        'br' => const MdLineBreak(),
        _ => MdText(node.textContent),
      });
    } else {
      out.add(MdText(node.textContent));
    }
  }
  return out;
}
