import 'package:crypto/crypto.dart';

import '../../links/domain/heading_anchor.dart';
import '../../markdown/data/markdown_package_parser.dart';
import '../../markdown/domain/markdown_document.dart';
import '../../markdown/domain/wiki_link_locator.dart';
import '../../notes/domain/note_text_format.dart';
import '../../vaults/domain/name_key.dart';
import '../../vaults/domain/vault_path.dart';
import '../domain/indexed_note.dart';

/// The hash the index keeps of a note's bytes: SHA-256 in hex.
String contentHash(List<int> bytes) => sha256.convert(bytes).toString();

/// Derives the index entry of the note at [path] from its [bytes] and its
/// modification time. Pure; never throws for any content.
IndexedNote deriveIndexedNote(
  VaultPath path,
  List<int> bytes, {
  required int modified,
}) {
  final String hash = contentHash(bytes);
  final String text;
  try {
    text = decodeNote(bytes).text;
  } on FormatException {
    return IndexedNote(
      path: path,
      size: bytes.length,
      modified: modified,
      hash: hash,
      readable: false,
      text: '',
      headings: const <IndexedHeading>[],
      links: const <IndexedLink>[],
    );
  }
  final MarkdownDocument document = parseMarkdown(text);
  final List<WikiLinkInline> parsed = wikiLinksOf(document);
  final ({List<LocatedWikiLink> links, bool agrees}) located =
      locateWikiLinksChecked(text, document);
  return IndexedNote(
    path: path,
    size: bytes.length,
    modified: modified,
    hash: hash,
    readable: true,
    text: text,
    headings: <IndexedHeading>[
      for (final NoteHeading heading in headingsOf(document))
        IndexedHeading(heading.level, heading.text, headingKey(heading.text)),
    ],
    links: <IndexedLink>[
      // The parser decides what the links are; the locator only adds
      // positions, and only when the two agree.
      for (final (int i, WikiLinkInline link) in parsed.indexed)
        IndexedLink(
          target: link.parts.target,
          heading: link.parts.heading,
          label: link.parts.label,
          targetKey: nameKey(link.parts.target),
          start: located.agrees ? located.links[i].start : null,
          end: located.agrees ? located.links[i].end : null,
        ),
    ],
  );
}
