import 'dart:io';

import 'package:plumo/features/markdown/domain/markdown_document.dart';
import 'package:plumo/features/notes/domain/note_text_format.dart';

/// Reads `test/fixtures/markdown/<name>` as the editor would see it.
///
/// Fixture files are checked out with the repository's line endings, so they
/// go through the note codec, which gives LF text for a CRLF file.
String markdownFixture(String name) =>
    decodeNote(File('test/fixtures/markdown/$name').readAsBytesSync()).text;

/// A compact, readable description of [document] for expectations, one
/// block per line, nested blocks indented.
///
/// Lines never end in whitespace, so that expectations written in test
/// files survive the repository's trailing-whitespace hook.
String outlineOf(MarkdownDocument document) => _blocks(
  document.blocks,
  '',
).map((String line) => line.trimRight()).join('\n');

List<String> _blocks(List<MarkdownBlock> blocks, String indent) {
  final List<String> out = <String>[];
  for (final MarkdownBlock block in blocks) {
    switch (block) {
      case HeadingBlock():
        out.add('${indent}h${block.level} ${_inlines(block.inlines)}');
      case ParagraphBlock():
        out.add('${indent}p ${_inlines(block.inlines)}');
      case CodeBlock():
        out.add(
          '${indent}code(${block.language ?? ''}) '
          '${block.text.replaceAll('\n', r'\n')}',
        );
      case QuoteBlock():
        out.add('${indent}quote');
        out.addAll(_blocks(block.children, '$indent  '));
      case ListBlock():
        out.add('$indent${block.ordered ? 'ol(${block.start})' : 'ul'}');
        for (final ListItem item in block.items) {
          final String box = switch (item.checked) {
            null => '',
            true => '[x]',
            false => '[ ]',
          };
          out.add('$indent  item$box');
          out.addAll(_blocks(item.children, '$indent    '));
        }
      case TableBlock():
        out.add('${indent}table ${block.header.map(_inlines).join(' | ')}');
        for (final List<List<MarkdownInline>> row in block.rows) {
          out.add('$indent  row ${row.map(_inlines).join(' | ')}');
        }
      case RuleBlock():
        out.add('${indent}rule');
      case LiteralBlock():
        out.add('${indent}literal ${block.text.replaceAll('\n', r'\n')}');
    }
  }
  return out;
}

String _inlines(List<MarkdownInline> inlines) => inlines
    .map(
      (MarkdownInline node) => switch (node) {
        TextInline() => node.text.replaceAll('\n', r'\n'),
        StyledInline() => '<${node.style.name} ${_inlines(node.children)}>',
        CodeInline() => '`${node.text}`',
        LinkInline() =>
          '<link ${_inlines(node.children)} -> ${node.destination}>',
        ImageInline() => '<image ${node.alt} -> ${node.source}>',
        WikiLinkInline() => '<wiki ${node.parts}>',
        TagInline() => '<tag ${node.tag.name}>',
        LineBreakInline() => '<br>',
      },
    )
    .join();
