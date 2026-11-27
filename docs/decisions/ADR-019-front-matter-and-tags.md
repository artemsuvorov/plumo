# ADR-019: Front matter and tags

- Status: **Accepted** (2026-11-28, by the owner, with the metadata milestone). Proposed 2026-11-22 and implemented on the `metadata-front-matter-tags` branch. Implementation refined it in five places, all recorded below:
  - a tag needs a letter (section 5);
  - the parser decides what the tags are, the locator only places them (section 7, as for links);
  - the derivation and schema versions both change (section 10);
  - `#` queries in search (section 10);
  - Find, Ctrl+click, and HTML-safe styling in the editor (section 9).
  The merge rule (section 11) is implemented in M6.
- Date: 2026-11-22; accepted 2026-11-28
- Decides: D-07 (`docs/12-open-decisions.md`), the first deliverable of the metadata milestone (`docs/09-milestones.md`).
- Amends: ADR-011, section 2. Its last parsing rule ("Front matter is not interpreted in M4") is replaced by section 6 below.
- Related:
  - ADR-008: Markdown rendering and the three editor modes;
  - ADR-011: wiki links, note identity, source positions;
  - ADR-012: the index and its derivation version;
  - ADR-013: recoverable link updates;
  - `docs/05-domain-and-filesystem.md`: encoding and line endings;
  - `docs/16-conflict-resolution.md`: merge tiers.

## Context

Tags are P1 (FR-13). FR-13 prefers a Markdown-compatible representation: front matter, inline tags, or both. Today a note's metadata is not interpreted at all. A `---` block at the top of a note is ordinary Markdown, so:
- it renders as a thematic break followed by a setext heading;
- that heading counts for heading anchors and search;
- a wiki link inside it counts as a link, for backlinks and link updates.

The product promise sets the limits. Notes stay ordinary Markdown files that other editors open, metadata is never required, and Plumo never loses or rewrites what the user wrote. Users coming from Obsidian and similar tools already have YAML front matter with `tags` and many other keys. Those keys must survive untouched.

The milestone is 1–2 weeks. So the decision interprets as little as it can, and keeps every other byte as the user wrote it.

## Decision

### 1. Both conventions, nothing required

A note may carry tags in YAML front matter, inline in its body, or both. A note with neither is fully valid, and nothing in this ADR changes how it reads.

### 2. Recognizing a front-matter block

Recognition works on the note's text as the editor holds it (`NoteDocument.text`): after the byte-order mark is removed, and with CRLF already turned into LF when the file uses only CRLF (doc 05). A file with mixed line endings keeps its `\r\n`, so every rule below accepts both `\n` and `\r\n` as a line end.

A front-matter block exists when **all** of these hold:
- The text's first line is exactly `---`, optionally followed by spaces or tabs. It is line 1: no blank line, space, or other text comes before it. A byte-order mark doesn't count, because it is already gone.
- A later line is exactly `---` or `...`, optionally followed by spaces or tabs. The first such line closes the block.

The block runs from the start of the text through the end of the closing line, including its line end when there is one. The **body** is everything after it. Text that consists of just the block, with or without a final line end, is a note with front matter and an empty body.

Not front matter:
- An opening line with no closing line (**unclosed**). The whole text stays ordinary Markdown, exactly as today. Plumo can't know where an unclosed block was meant to end, so it doesn't guess.
- A `---` anywhere but line 1, for example a thematic break later in the note.
- An opening line with other text on it (`--- x`, `----`).

### 3. Reading a block: valid, empty, or malformed

The lines between the delimiters (the **content**) are parsed with `package:yaml`. The owner approved it on 2026-11-22 for **read-only** parsing. Plumo never serializes YAML and never rewrites front matter (section 8).

| Content | State | Effect |
|---|---|---|
| Nothing, only blank lines, or only comments | **Valid, empty** | No fields. `---` directly followed by `---` is the simplest case. |
| A YAML mapping | **Valid** | Only `tags` is interpreted (section 4). Every other key is shown, never read. |
| Not parseable YAML, a duplicate key, or a document that is not a mapping (a scalar or a list) | **Malformed** | No field is interpreted. The block is still front matter: it is kept out of the Markdown body and shown raw, marked as unreadable. |

Duplicate keys count as malformed even if a YAML library would accept them, because which value applies would be a guess. If `package:yaml` doesn't reject them itself, Plumo checks for them.

A malformed block is never repaired, reformatted, or dropped. The note stays readable and editable, and the user fixes the block as text.

### 4. `tags` in front matter

Only the key `tags` is interpreted, spelled exactly that way (lowercase).

| Value of `tags` | Result |
|---|---|
| Absent, or null (`tags:` with nothing after it) | No tags, no problem |
| An empty list (`[]`) | No tags, no problem |
| A string | One tag, if the string is a valid tag name (section 5) |
| A flat list of strings | One tag for each valid string |
| Anything else: a number, boolean, mapping, nested list, or a list item of one of these kinds | Not a tag. Reported as an unsupported value |

**Nothing is coerced.** A value that isn't a valid tag name is reported and ignored. It is never converted, split, trimmed, or stripped. In particular:
- `tags: work, home` is one string containing a comma and a space. It is reported, not split into two tags.
- `tags: "#work"` is reported. The `#` is inline syntax, not part of the name, and it is not stripped.
- `tags: 2024` is a number in YAML. It is reported. The user can write `"2024"` (which is itself reported, because a tag needs a letter, section 5) or `y2024`.
- `tags: 2024-01-01` is a string, because `package:yaml` has no date type. It is reported, since it has no letter.

In a list, valid items still count and invalid ones are reported one by one. A front-matter tag that appears twice (equal `nameKey`) counts once.

Reported problems (an unsupported `tags` value, or a malformed block) appear with the note's properties in Reading and Live Preview (section 9). They never block opening, editing, saving, indexing, or sync.

### 5. Tag names and inline tags

**A tag name** is one or more characters, each of which is:
- a Unicode letter (`\p{L}`), combining mark (`\p{M}`), or decimal digit (`\p{Nd}`); or
- `_`, `-`, or `/`.

Further rules:
- At least one character is a letter, so `2024`, `2024-01-01`, and `-` are not tags.
- `/` separates nesting levels (`project/plumo`). A name doesn't start or end with `/` and has no empty level (`a//b`).
- The rules apply to code points, not UTF-16 code units. A letter outside the Basic Multilingual Plane (for example `𝒜`, U+1D49C) is one character.
- Emoji and other symbols are not tag characters.

**An inline tag** is `#` followed by a tag name, in the body only, where:
- the `#` is at the start of a line or follows whitespace;
- the `#` isn't escaped (`\#`);
- the name runs to the first character that isn't a tag character. A trailing `/` is not part of it, so `#todo.` is `todo` and `#a/b/` is `a/b`.

It is not an inline tag when it is in any of the places ADR-011, section 2, excludes wiki links from: fenced and indented code blocks, inline code spans, the text or destination of a Markdown link or image, an autolink, or raw HTML. Nor is it a tag inside a wiki link, or inside front matter (front matter has its own `tags`).

These count as tags or not as follows:
- `#tag` at the start of a line is a tag. CommonMark needs a space after `#` for a heading, so the line is paragraph text.
- `# Heading` is a heading, not a tag.
- `## Plan #todo` is a heading that contains the tag `todo`. The heading's text, and so its anchor, stay as written.
- `foo#bar` and `https://example.org/#x` contain no tag.

### 6. Front matter in the Markdown reading

A recognized block, whether valid, empty, or malformed, is **not Markdown**:
- It renders no thematic break and no heading, and its text is no heading source for anchors.
- **Wiki links inside it are not links.** They are not backlinks, not followed, and never rewritten by link updates (ADR-013). YAML values are data, not Markdown. Known limitation: a rename doesn't fix a `[[link]]` written in front matter.
- Its raw text **stays in the searchable text**, so searching for `draft` finds `status: draft`. The note's text is indexed as a whole, as today.

An unclosed block is ordinary Markdown, as today, and so is everything in a note without front matter.

### 7. Identity, spelling, and positions

- **Identity** of a tag is the `nameKey` of its name (`lib/features/vaults/domain/name_key.dart`: lowercased, then NFC). `#Work`, `#work`, and a decomposed `#Café` are the same tag as `work` and a composed `café`.
- **Spelling** is preserved. Every occurrence keeps the name exactly as written, and the note is never changed to unify spellings. When the tag view (section 10) shows one label for a tag that is spelled several ways across the vault, it uses the spelling of the first occurrence, taking notes by path and occurrences in source order. That spelling is derived from the files, so every device shows the same label.
- **Nesting:** finding notes by `project` includes notes tagged `project/plumo`. It matches whole levels by `nameKey`, not prefixes: `proj` doesn't match `project`.
- **Positions** follow ADR-011, section 3. Every range is in UTF-16 code units of `NoteDocument.text`, and this holds for the front-matter block, its content, the body start, and every inline tag. Parsing the body alone never makes its positions relative to the body: links, headings, find results, inline tags, and Live Preview styling all report positions in the full text. Tests cover non-ASCII text (Cyrillic, composed and decomposed accents) and supplementary characters (surrogate pairs, such as `𝒜` and an emoji) before, inside, and after the block and in tag names. They check that every range lands on the intended text and never splits a surrogate pair.

### 8. Preservation: Plumo never writes front matter

In this milestone Plumo has **no properties editor**, and no feature writes, reformats, reorders, or "repairs" front matter. The only way front matter changes is through the user's own text edits in Source or Live Preview. So the block, and every key Plumo doesn't interpret, round-trip byte for byte by construction. That covers unknown keys, comments, quoting style, key order, and line endings.

A later feature that writes metadata needs its own decision. It must change only the bytes it owns and leave everything else in the block as written.

### 9. Presentation

- **Reading:** a muted, read-only properties block replaces the front matter at the top. Tags show as tag chips. Other keys show with their raw source text, not a re-rendering of parsed YAML. A malformed block shows its raw content with a short note that the properties couldn't be read. Unsupported `tags` values are named in the block. Inline tags are styled as tags in the body. Tag chips and inline tags open the tag view. Find in note searches the block's content as written, before the body, and each match maps to its offset in the source. A current match there stays current when switching to an editing mode. Tag chips and problem notes repeat or describe the content, so they are not searched.
- **Live Preview:** the block stays editable text, styled muted and monospace. Problem notes are shown in Reading only: in Live Preview the block is the text being edited, and nothing is drawn into it. Inline tags are styled, never inside HTML, and syntax markers fade as elsewhere. Ctrl+click opens a tag on desktop, as it follows a wiki link; what counts as a tag comes from the locator, not from the styling.
- **Source:** unchanged. Every character stays plain to see.

An unclosed block shows as today, as ordinary Markdown.

### 10. Index and finding by tag

- An existing index is rebuilt (ADR-012) for two reasons. `indexDerivationVersion` goes from 3 to 4 for the new reading of headings and links. The store's schema version goes from 2 to 3 for the tags table.
- A note's tags are stored per occurrence with: the spelling, the `nameKey`, the source (front matter or inline), and the inline range. Front-matter tags come first, then inline tags in source order. The index stays derived data, rebuildable from the files.
- The tag view lists the vault's tags with their note counts, and the notes for a tag (section 7, nesting). A tag's count is the number of notes that finding it gives, so nested tags count toward their parents. It is reachable from the search panel and a "Find by tag" command. In search, a query that starts with `#` finds by tag. Until it names one of the vault's tags exactly (by `nameKey`), it lists the tags whose key starts with what follows the `#`. Once it does, it lists the notes for that tag. "Find by tag" opens search at `#`. A tag tapped in Reading opens search at `#tag`: in the sidebar on Windows, as the search screen on Android.
- The index stores no problems. They are computed again when a note is shown.

### 11. Sync and merging

Front matter is text and merges under the tiers of `docs/16-conflict-resolution.md`. There is no field-level YAML merge. Added to those tiers:
- **A malformed result is not a merge.** When an automatic merge (tier 2, 3, or 4) produces text whose front matter is malformed, or unclosed where any input had a block, the merge is not accepted. The note becomes a visible conflict that the user resolves (tier 5, ADR-018), even though the textual merge succeeded.
  - Example: both devices add `status:` on different lines with different values. The lines merge cleanly into a block with a duplicate key, which section 3 calls malformed, so the user resolves it.
- Both sides changing the same key to different values is already tier 5 (doc 16).
- Tier 1, a one-sided change, is not a merge. It takes that side's text as it is, malformed or not, because it is the user's own content.
- Tier 4 (concurrent append) doesn't touch front matter: both sides keep the base, block included, as an exact prefix.

The rule is recorded in `docs/16-conflict-resolution.md` ("Front matter", under Tier 5). The merge engine is M6's: M6 implements the rule and tests it with the merge contract's base/local/remote fixtures.

## Consequences

- Notes without metadata read exactly as before. Notes that start with a closed `---` block read differently: they lose a heading and some links. Tests pin down each such change against today's reading.
- Links in front matter stop being backlinks, and rename doesn't fix them. That is acceptable for data that Plumo doesn't interpret.
- Front matter written by Obsidian and other tools survives untouched. Only `tags` means something to Plumo, and its unsupported forms (comma-separated strings, `#` prefixes, numbers) are reported rather than silently half-supported.
- One new dependency, `package:yaml`: dart-lang, MIT license, pure Dart, so there is no platform code to validate. It is pinned the way `markdown` is.
- The body is parsed apart from the block, so every position needs care. The full-text position rule in section 7 and its tests guard against that.

## Alternatives considered

- **Inline tags only.** Simpler, but existing vaults put their tags in front matter, and those blocks would keep rendering as a rule and a heading.
- **Front matter only.** Portable for structured data, but writing `#tag` while typing is the common way to tag, and FR-13 names both.
- **A hand-written YAML subset reader.** No dependency, but it would misjudge what is malformed for everything outside the subset. Plumo would then report valid blocks as broken, or treat broken ones as fine.
- **Coercing `tags` values** (splitting on commas, stripping `#`, stringifying numbers), as some tools do. Convenient, but it guesses at meaning. Reporting is honest and can be relaxed later without breaking anything.
- **Treating unclosed blocks as front matter up to the end of the note.** It would hide a whole note's body behind a typo.
- **Keeping links in front matter as links.** Rewriting them would mean editing YAML, which section 8 rules out. Keeping them as backlinks without ever updating them would be a half-rule.
- **A `title` key overriding the filename.** It would change note identity and link resolution (ADR-011). It is deferred, with `aliases`.

## Not decided here

- Typed properties and dates. When a date is interpreted, the format is ISO 8601: `YYYY-MM-DD`, optionally with a time and offset. Nothing is interpreted in this milestone.
- A properties editor, tag rename or merge across notes, tag autocomplete, `aliases`, and a front-matter `title`.
- Field-level YAML merging.

## Required tests

These are behavior tests, written first (doc 15) for the domain rules:
- **Recognition:** LF, CRLF, and mixed line ends; a file with a BOM; `...` as the closer; trailing spaces on the delimiters; empty `---\n---`; comment-only content; a leading blank line; `----` and `--- x`; a later thematic break; unclosed; a file that is only the block, with and without a final line end.
- **Reading:** a valid mapping; a scalar or list document; YAML syntax errors; duplicate keys; unknown keys left uninterpreted.
- **`tags`:** absent, null, empty list, string, list, mixed valid and invalid items, a number, a boolean, a nested list, a mapping, `work, home`, `#work`, `2024`, and duplicates by `nameKey`.
- **Inline tags:** every exclusion in section 5; escapes; tags in headings; trailing punctuation and `/`; nesting rules; names without a letter.
- **Identity and spelling:** case and NFC equivalence; first-occurrence labels; a nested match versus a prefix non-match.
- **UTF-16 positions** (section 7): non-ASCII and supplementary characters before, inside, and after the block and in tag names, for block, body, link, heading, find, and tag ranges.
- **Changed reading:** each change from today's reading, as a before/after pair: the heading is gone, the link is no longer a backlink, link updates leave the block byte for byte.
- **Round trip:** opening, editing the body, and saving leave the block's bytes unchanged.
- **Index:** a rebuild from derivation version 3, tags after reconciliation, and a stable `dump()`.
- **Merge** (in M6): a clean textual merge that yields malformed front matter becomes a conflict; a one-sided malformed change is taken as it is; an append leaves the block intact.
