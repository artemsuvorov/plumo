import '../../markdown/domain/markdown_document.dart';
import '../../vaults/domain/name_key.dart';

/// A heading of a note, in document order.
final class NoteHeading {
  const NoteHeading(this.level, this.text);

  final int level;

  /// The heading's plain text (ADR-011, section 6).
  final String text;

  @override
  String toString() => 'h$level $text';
}

/// The headings of [document] in document order, including those inside
/// quotes and list items.
List<NoteHeading> headingsOf(MarkdownDocument document) {
  final List<NoteHeading> out = <NoteHeading>[];
  void walk(List<MarkdownBlock> blocks) {
    for (final MarkdownBlock block in blocks) {
      switch (block) {
        case HeadingBlock(
          :final int level,
          :final List<MarkdownInline> inlines,
        ):
          out.add(NoteHeading(level, plainTextOf(inlines).trim()));
        case QuoteBlock(:final List<MarkdownBlock> children):
          walk(children);
        case ListBlock(:final List<ListItem> items):
          for (final ListItem item in items) {
            walk(item.children);
          }
        case ParagraphBlock() ||
            CodeBlock() ||
            TableBlock() ||
            RuleBlock() ||
            LiteralBlock():
          break;
      }
    }
  }

  walk(document.blocks);
  return out;
}

/// The index of the top-level block of [document] that holds heading
/// [headingIndex] (as [headingsOf] counts them), or null when there is no
/// such heading. A heading inside a quote or a list belongs to that block.
int? blockOfHeading(MarkdownDocument document, int headingIndex) {
  int seen = 0;
  for (final (int index, MarkdownBlock block) in document.blocks.indexed) {
    seen += headingsOf(MarkdownDocument(<MarkdownBlock>[block])).length;
    if (headingIndex < seen) {
      return index;
    }
  }
  return null;
}

/// Letters, digits, and combining marks make up words. Marks count, so a
/// letter with an accent that has no single-character form stays whole.
final RegExp _notWordCharacter = RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true);

/// The matching key of a heading or an anchor: its [nameKey] (Unicode NFC,
/// lower case), with every run of characters that are not letters, marks,
/// or digits one space, trimmed. So punctuation and spacing never matter.
String headingKey(String text) =>
    nameKey(text).replaceAll(_notWordCharacter, ' ').trim();

/// The index in [headings] that [anchor] leads to, or null when none
/// matches (ADR-011, section 6).
///
/// The first heading with the anchor's key wins. A heading path `A#B`
/// looks for `B` inside the section of `A`: after it and before the next
/// heading of `A`'s level or higher.
int? resolveHeadingAnchor(List<NoteHeading> headings, String anchor) {
  final List<String> steps = anchor.split('#').map(headingKey).toList();
  if (steps.any((String step) => step.isEmpty)) {
    return null;
  }
  int from = 0;
  int end = headings.length;
  int? found;
  for (final String step in steps) {
    int? match;
    for (int i = from; i < end; i++) {
      if (headingKey(headings[i].text) == step) {
        match = i;
        break;
      }
    }
    if (match == null) {
      return null;
    }
    found = match;
    final int level = headings[match].level;
    int sectionEnd = end;
    for (int i = match + 1; i < end; i++) {
      if (headings[i].level <= level) {
        sectionEnd = i;
        break;
      }
    }
    from = match + 1;
    end = sectionEnd;
  }
  return found;
}
