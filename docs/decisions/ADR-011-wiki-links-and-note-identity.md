# ADR-011: Wiki links, note identity, and link updates

- Status: Accepted (2026-11-19, by the owner, with ADR-012). Path normalization (section 1a) and recoverable link updates (section 8) were added at acceptance, at the owner's request. ADR-013 specifies the recovery of link updates and adds an undo (section 8).
- Amended by ADR-019 (accepted 2026-11-28): in section 2, a front-matter block is not Markdown, so a wiki link written inside it is not a link. It is not a backlink, not followed, and never rewritten by a link update. An unclosed block is still ordinary Markdown.
- Date: 2026-11-19
- Decides: D-08 (note identity and link rename semantics)
- Related: `docs/05-domain-and-filesystem.md` ("Wiki-link policy"), `docs/09-milestones.md` (M4), ADR-012 (index and search)

## Context

M4 turns notes into a connected knowledge base: `[[wiki links]]` between notes, backlinks, and link updates when notes are renamed or moved. Links are plain text in Markdown files that other editors and other devices also change, so the rules must be deterministic, must never lose or corrupt text, and must say plainly what happens when a link does not point at exactly one note.

The owner decided (2026-11-19):
- A note's identity is its normalized vault-relative path; the title is an attribute for display and lookup.
- Title matching ignores letter case. A link that matches several notes always asks the user to choose.
- Rename and move offer to update the links they would break; links are never rewritten silently.
- An unresolved target is created beside the note that holds the link, unless the link is path-qualified.
- Wiki-link-like text inside code, escaped expressions, and embeds is never modified.

## Decision

### 1. Identity

- A note is identified by its `VaultPath`: the vault-relative path with `/` separators, no `.` or `..` segments, no leading slash, letter case as stored on disk. This is the key of every index entry, backlink, and layout entry.
- A note's **title** is its file name without the `.md` extension. Titles are not unique; paths are.
- Nothing is written into note files to identify them: no IDs, no front matter. Files stay portable.
- Comparisons that "ignore case" use the match key of section 1a.

### 1a. Path normalization

The same rules hold on Windows and Android. Results never depend on whether a filesystem is case-sensitive, because every comparison is made in Dart, not by the filesystem.

- **Form.** A `VaultPath` is a list of names joined with `/`. A `\` is accepted only when parsing and becomes `/`. No leading or trailing separator, no empty, `.`, or `..` segment. Every name satisfies the portable name rules of doc 05 (reserved Windows names, forbidden characters, no trailing dot or space) on both platforms. The storage adapter converts filesystem paths at its boundary; raw paths, long-path prefixes, and drive letters never reach a `VaultPath`.
- **Identity is the stored form**: the names exactly as the filesystem reports them, code unit for code unit. The index, backlinks, the layout, and the link-update journal all key on it. It is never lower-cased or otherwise rewritten.
- **Match key.** Wherever two names or paths are compared as "the same name" (link resolution, title lookup, sibling collisions, heading anchors, index lookups by name), both sides go through one function, `nameKey`: per segment, Dart's locale-independent `toLowerCase()`, then Unicode **NFC** (canonical composition). A `.md` extension is compared through the key as well. Heading keys (section 6) are built on it.
- **NFC, not NFKC** (owner, 2026-11-19). Composed and decomposed forms of the same text are one name (`é` as one character or as `e` plus a combining accent; `Й` or `И` plus a breve). Compatibility normalization is not applied, so distinct characters stay distinct: `ﬁ` and `fi`, `²` and `2`, full-width `Ａ` and `A`, a no-break space and a space. Canonical singletons such as the Kelvin sign and `K` are equal, because NFC defines them so. ё and е, й and и remain different letters. NFC comes from `unorm_dart` (MIT, Unicode 18.0), approved by the owner on 2026-11-19.
- **Normalize comparisons, never user data** (owner, 2026-11-19). The key is used only to compare and resolve. File and folder names, stored paths, link text, and note content are never normalized, neither existing names nor new ones: a note is created, renamed, and created from a link with its name exactly as typed or written. Resolution returns the stored path unchanged.
- **Entries whose keys collide.** Another tool or a case-sensitive filesystem can create two entries in one folder whose keys are equal, such as `Plan.md` and `plan.md`. Both are valid, distinct identities. Links that match both are ambiguous. The app refuses to create a third entry with the same key, and offers nothing that would merge them.

### 2. Syntax

Recognized forms, where `T` is a target, `H` a heading anchor, `L` a label:

| Form | Meaning |
|---|---|
| `[[T]]` | Link to note `T` |
| `[[T\|L]]` | Same, shown as `L` |
| `[[T#H]]`, `[[T#H\|L]]` | Link to heading `H` in `T` |
| `[[#H]]`, `[[#H\|L]]` | Link to heading `H` in the same note |
| `[[A/B/T]]` | Path-qualified link |

Parsing rules:
- A link starts at `[[` and ends at the first following `]]` on the same line. It never spans a line break. The text between the brackets contains no `[` or `]`.
- The target is the text up to the first `#` or `|`; the heading is the text after `#` up to the first `|`; the label is the rest. A heading may contain further `#` (see heading paths below). The target, each heading segment, and the label are trimmed of spaces and tabs.
- A trailing `.md` on the target (any case) is ignored for resolution and kept as written.
- In a table row, `|` separates cells, so a label is written `[[T\|L]]` there; the backslash belongs to the table syntax and is kept by rewrites. An unescaped `|` inside a link in a table splits the cell, as in other Markdown editors.
- Not a link, and left as literal text:
  - `[[` preceded by an unescaped backslash (`\[[...]]`);
  - an embed `![[...]]` (embeds wait for attachments, M10);
  - an empty link: no target and no heading (`[[]]`, `[[ ]]`, `[[|L]]`);
  - text between the brackets that contains `[`, `]`, or a line break;
  - anything inside a fenced code block, an indented code block, or an inline code span (including a code span that continues onto the next line of the same paragraph);
  - anything inside the text or destination of a Markdown link or image, or inside an autolink;
  - raw HTML (rendered as literal text, ADR-008), whose contents stay literal.
- Anything inside a front-matter block (ADR-019, sections 2 and 6, which amend this rule). Until ADR-019, front matter was not interpreted and a link written inside it counted as a link. An unclosed block is still ordinary Markdown.

### 3. Source positions

Every recognized link carries exact source ranges in the note's text as the editor holds it (`NoteDocument.text`, UTF-16 code units, after the byte-order mark and line-ending handling of doc 05): the whole link from `[[` to `]]`, and the ranges of the target, the heading, and the label when present.

- Ranges come from a dedicated **link locator** that works on the raw text and knows exactly where code blocks, code spans, escapes, embeds, and Markdown links are. It is separate from the editor's styling scanner (`scanSource`), which reports less on purpose and must not be used for structure.
- The Markdown parser adapter also produces a wiki-link node in the document model. The parser decides structure (what is a link); the locator decides positions (where it is). Fixture tests, and generated documents, require both to find the same links, in the same order, with the same target, heading, and label, and require `text.substring(range)` to equal the link as written.
- **Safety rule:** if the parser and the locator disagree on a note, its links are still shown and indexed from the parser, but no link in that note is rewritten. The note is reported as not updated.

### 4. Resolving a target

The candidates are the notes the folder tree shows (Markdown files, hidden entries left out, as in `visibleEntries`).

1. **Same note:** no target, only a heading (`[[#H]]`): the note that holds the link.
2. **Path-qualified** (the target contains `/`): the path is read from the vault root, with `.md` added when missing. A leading `/` is allowed and means the same. `.` and `..` segments, empty segments, and backslashes make the link invalid (shown as unresolved, not creatable).
   1. Notes whose whole path equals it, ignoring case. One: resolved. Several (possible only when another tool created entries that differ only in case): ambiguous.
   2. Otherwise, notes whose path ends with it at a segment boundary, ignoring case (`Plan/Q1` matches `Work/Plan/Q1.md`). One: resolved. Several: ambiguous.
   3. Otherwise unresolved.
3. **Bare target:** notes whose title equals the target, ignoring case. One: resolved. Several: ambiguous. None: unresolved.

Outcomes:
- **Resolved:** the link opens its note.
- **Ambiguous:** the link lists its candidates and the user chooses each time; there is no automatic preference (not the nearest folder, not the most recent). The picker may also offer "Make this link specific", which rewrites the link to a path that resolves uniquely, only on that explicit request and under the rewrite rules below.
- **Unresolved:** the link is drawn as unresolved and offers Create note, unless the target cannot be a file name under the name rules of doc 05 (then it explains why).

A link never resolves to a folder or a non-Markdown file in M4.

### 5. Creating an unresolved target

- Bare target: `<folder of the note holding the link>/<target>.md`.
- Path-qualified target: `<vault root>/<path>.md`, creating missing folders.
- The name is validated with the doc 05 rules; the case is kept as written in the link. The new note is empty. The link's text is not changed.
- Creation never replaces an entry: if anything exists at that path in any letter case, creation is refused with a message.

### 6. Heading anchors

A heading anchor does not affect which note a link resolves to. It only chooses where the note opens.

- **Headings** are the ATX and setext headings of the parsed document. Headings inside code blocks, quotes, or list items count as long as the parser reports them as headings. A heading's text is its plain text: formatting markers removed, inline code and link text kept, a wiki link contributing what it shows: its label, or else the text between its brackets, trimmed (`Ideas#Setup` for `[[Ideas#Setup]]`).
- **Matching key:** the text is lower-cased, every run of characters that are not Unicode letters or digits (`[^\p{L}\p{N}]+`) is replaced by one space, and the result is trimmed. The anchor gets the same treatment. So punctuation and spacing never matter: `[[Note#Setup step 1]]` matches the heading `Setup: Step 1!`, and a heading containing `#`, `|`, `[` or `]`, which cannot be written in a link, is still reachable. Cyrillic and other scripts compare by their letters.
- An anchor whose key is empty (only punctuation) matches nothing.
- **Duplicates:** when several headings have the same key, the first in document order is the target.
- **Heading paths:** `[[Note#A#B]]` reaches the first heading matching `B` inside the section of the first heading matching `A`, meaning after `A` and before the next heading of `A`'s level or higher. Longer paths apply the same rule step by step. This is the way to reach a later duplicate.
- **Not found:** the note opens at the top with a non-modal notice that the heading was not found. The link still counts as a link to the note (and as its backlink).
- Renaming a heading does not update links in M4.

### 7. Backlinks

The backlinks of note N are the links, in any note including N, that resolve to N. An ambiguous link is listed under every candidate, marked as ambiguous. Unresolved links are kept in the index by target text so that creating or renaming a note can make them resolve without a full rebuild. Embeds and Markdown links are not backlinks in M4. A link to a heading of the same note (`[[#Heading]]`) is navigation within the note and not a backlink (settled in slice 4); a link in N that names N by title is one.

### 8. Updating links after rename or move

Steps 4 and 5 below describe one note's rewrite. A link update across several notes must also be recoverable as a whole: per-note atomic writes alone are not enough (owner, 2026-11-19). Before slice 8 (link updates), slice 7 implements and records in its own ADR:
- **Preview:** before anything is written, the user sees every note that would change and every link before and after, and confirms.
- **Journal:** a link-update journal in app support storage, written atomically before the first note changes. It holds the original contents (or their exact bytes) and hashes of every affected note, the planned new contents' hashes, and the state of each note.
- **Interrupted updates:** an update stopped by a crash, a kill, or a full disk is found on the next vault open. The user can finish it, undo it, or keep the notes as they are. A note is restored only when it still has exactly the content the update wrote; a note edited since is left alone and reported.
- **Failures** are reported per note, and the original contents stay available until the user dismisses the update.

After a rename or move (of a note or a folder) has succeeded:

1. **Affected links** are the links, anywhere in the vault, that resolved to one of the moved notes before the operation and would not resolve to that same note afterwards (they would be unresolved, ambiguous, or point at another note). A link that still resolves to the same note is not affected. For example, moving a uniquely named note to another folder leaves its bare-title links alone. The index is not used for this, because it can be behind the files (owner, 2026-11-21): the vault's notes before the move are listed from its folders in the same exclusive step as the move, and planning lists the folders again and reads every note's current contents. A rename therefore reads the whole vault; the listing and reading run on a background isolate, and the listing is still awaited inside the move's exclusive step (owner, 2026-11-21).
2. **Offer:** if there are affected links, a non-modal notice says how many links in how many notes, with Update links and Leave. Nothing is rewritten without the user choosing Update links. Leave keeps the files as they are; those links show as unresolved or ambiguous. Update links plans again from the current files, shows the preview, and applies through the journal of ADR-013. Offers are kept across restarts (owner, 2026-11-21): each rename or move is saved under app support (`link_offers/<vault id>.json`) before it is made, and when that save fails the rename or move is refused and nothing changes, its links are counted again when the vault opens, and Leave and done are remembered. Links follow a note renamed or moved again while earlier offers were pending. A saved file that cannot be read is moved aside unchanged and reported. Removing a vault deletes its offers, which hold no note content.
3. **New form of a link:** the bare title if it now resolves uniquely to the moved note; otherwise the shortest path suffix that resolves uniquely; otherwise the full vault path. The heading and label are kept exactly as written; a `.md` suffix is kept if the link had one. No label is added.
4. **Rewrite safety:**
   - Only the target range of an affected link is replaced. Every other character of the file, including line endings, a byte-order mark, and trailing whitespace, stays identical (tested byte for byte).
   - The ranges are computed again from the note's current text just before writing, and the text at each range must still equal the target the link had. A link that changed since is skipped and reported.
   - Code, escaped expressions, embeds, and Markdown links are never touched, because they are never links (section 2). Notes where the parser and the locator disagree are skipped (section 3).
   - Every changed note is written through the vault's serialized write queue, atomically, one note at a time. An open note is saved before it is planned and again before it is written; afterwards its `NoteDocument` takes the new text, or asks Keep mine or Load from disk when it has edits of its own (ADR-013, section 5). An open note that cannot be saved or waits for a Keep mine or Load from disk choice is skipped and reported.
5. **Partial failure:** each note is updated independently. There is no rollback across notes. Each updated note is complete and consistent, and every link that was not updated stays visible as unresolved or ambiguous, so nothing is lost silently. The notice lists the notes that were not updated and why.

A rename can also make other links change meaning, for example an unresolved `[[New name]]` that now resolves, or links to another note of the same title that become ambiguous. These are not rewritten. They show their new state through the normal link styles and backlinks.

## Reasons

- Paths are what files, sync, and other editors share. Embedded IDs would add metadata to every note and break portability for a benefit that offered link updates provide anyway.
- Never choosing among ambiguous candidates keeps resolution the same on every device and in every index state. A preference rule, such as the nearest folder or the newest note, would make the same text mean different notes on different devices.
- An exact locator plus an agreement check between two independent readings of the text is the cheapest way to make rewriting provably local. When they disagree, the app does less instead of guessing.
- Punctuation-insensitive heading keys make anchors robust to the characters links cannot contain; first-match with heading paths keeps duplicates deterministic and reachable.

## Consequences

- Moving a note without renaming it rarely affects links. Renaming one usually does, and the offer appears.
- A vault edited by another tool can contain links that became ambiguous; they ask the user rather than resolve.
- Two link readers (parser node and locator) must be kept in agreement; the fixture and generated-document tests guard this.
- A link update can be undone until it is dismissed (ADR-013); every update is a minimal, reported change.
- Heading renames remain a known limitation.
