import 'package:crypto/crypto.dart';

import '../../links/domain/heading_anchor.dart';
import '../../links/domain/link_context.dart';
import '../../links/domain/link_target_key.dart';
import '../../markdown/data/markdown_package_parser.dart';
import '../../markdown/domain/markdown_document.dart';
import '../../markdown/domain/tag_name.dart';
import '../../markdown/domain/wiki_link_locator.dart';
import '../../notes/domain/note_text_format.dart';
import '../../vaults/domain/vault_path.dart';
import '../domain/indexed_note.dart';

IndexedLink _link(
  WikiLinkInline link,
  LinkContext context,
  LocatedWikiLink? located,
) {
  final ({LinkTargetKind kind, String key}) target = linkTargetKey(
    link.parts.target,
  );
  return IndexedLink(
    target: link.parts.target,
    heading: link.parts.heading,
    label: link.parts.label,
    targetKind: target.kind,
    targetKey: target.key,
    start: located?.start,
    end: located?.end,
    context: context.text,
    contextStart: context.start,
    contextEnd: context.end,
  );
}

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
      tags: const <IndexedTag>[],
    );
  }
  final MarkdownDocument document = parseMarkdown(text);
  final List<WikiLinkInline> parsed = wikiLinksOf(document);
  final ({List<LocatedWikiLink> links, bool agrees}) located =
      locateWikiLinksChecked(text, document);
  final List<LinkContext> contexts = linkContextsOf(document);
  final List<TagInline> tags = tagsOf(document);
  final List<LocatedTag> locatedTags = locateTags(text);
  bool tagsAgree = locatedTags.length == tags.length;
  for (int i = 0; tagsAgree && i < tags.length; i++) {
    tagsAgree = locatedTags[i].tag == tags[i].tag;
  }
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
        _link(link, contexts[i], located.agrees ? located.links[i] : null),
    ],
    tags: <IndexedTag>[
      for (final Tag tag in document.frontMatter?.tags ?? const <Tag>[])
        IndexedTag(name: tag.name, key: tag.key, inline: false),
      // As with links, the parser decides what the tags are; the locator
      // only adds positions, and only when the two agree.
      for (final (int i, TagInline tag) in tags.indexed)
        IndexedTag(
          name: tag.tag.name,
          key: tag.tag.key,
          inline: true,
          start: tagsAgree ? locatedTags[i].start : null,
          end: tagsAgree ? locatedTags[i].end : null,
        ),
    ],
  );
}
