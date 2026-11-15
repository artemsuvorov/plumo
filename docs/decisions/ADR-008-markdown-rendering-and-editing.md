# ADR-008: Markdown rendering and editing

- Status: Accepted
- Date: 2026-11-16
- Resolves: D-06 and D-14 in `docs/12-open-decisions.md`
- Evidence: `docs/spikes/M3-markdown-rendering-and-editing.md`

## Context

M3 shows a note in three modes over one unchanged source: Source, Reading, and Live Preview. Three things are needed: a parsed model the app can reuse for links, headings, and tags (M4); a read-only renderer; and an editor that shows formatting while the user types. No single package provides all three well, and a text editor that must never lose or alter input is not a place to accept an immature dependency.

The M3.0 spike compared, on Windows and on an Android emulator under Flutter 3.50 with `material_ui`: the `markdown` parser with our own widgets, `flutter_markdown_plus`, the framework's text field with a styling controller, and `live_markdown_editor`.

## Decision

1. **Parsing.** `package:markdown` (CommonMark plus GitHub tables, strikethrough, task lists, autolinks) is used behind one adapter, `parseMarkdown`, which returns the app-owned `MarkdownDocument`. No other file imports the package. The adapter is the only authority on a note's structure.
2. **Reading mode.** Our own widgets (`MarkdownView`) draw the `MarkdownDocument`. Every visual choice comes from `MarkdownStyle`, so M3.5 restyles Markdown without changing the renderer.
3. **Source positions.** The parser's nodes have no source offsets. A separate line scanner, `scanSource`, reports where syntax markers and styled runs are in the raw text. It is limited to position mapping: it builds no document, and nothing may derive headings, links, or blocks from it. Where it could disagree with the adapter it reports less, so the worst case is unstyled text. Tests hold it to the adapter's answers on ATX heading levels and inline link texts.
4. **Editing.** Source and Live Preview are the framework's text field with `MarkdownEditingController`, which only styles existing characters. Its spans always add up to exactly the text. Notes over 400 lines are styled only 200 lines around the caret and around the scrolled position.
5. **Live Preview in M3 means inline styling with faded markers.** Markers are not hidden, and tables, checkboxes, and images do not render while editing.
6. **Large notes** are parsed in a background isolate from 20,000 characters.
7. **Links.** Only `http`, `https`, and `mailto` links are handed to the platform, through `url_launcher` in external-application mode behind the `ExternalLinkOpener` port. Every other scheme is refused with an explanation. Links without a scheme (other notes, files) are reported as not supported until M4.

Dependencies added: `markdown` ^7.3.1 and `url_launcher` ^6.3.3.

## Alternatives rejected

- **`flutter_markdown_plus`.** It imports the Material library that Flutter 3.50 deprecates; inside a dark `material_ui` app its theme lookup returned the light fallback theme. It also keeps its parsed tree to itself, so indexing would need a second parse.
- **`live_markdown_editor`.** It preserved source and handled composition correctly, and its parse tree has source ranges. But it does not build for Windows as published, it ignores Home, End, and Shift+End on both platforms, the Windows process terminated in one check, a 10,000-line note took seconds to open, and it brings a second parser.
- **An editor of our own** with source-offset mapping. It is the only way to hide markers and render blocks while editing. It is months of work and is listed as optional milestone M14.
- **Other renderers** (`gpt_markdown`, `markdown_widget`, `flutter_md`): see "Markdown" in `docs/08-tech-stack.md`.

## Consequences

- One parse serves Reading now and M4 indexing later. Wiki links are added as a custom inline syntax in the adapter and a new inline type in the model.
- There are two descriptions of Markdown syntax: the parser, and the scanner's small subset. The scanner must stay a subset. Any feature that needs structure with positions (link rewriting on rename in M4, jumping from an outline entry to its line) has to be designed against this split, not by growing the scanner into a parser.
- Scroll position cannot be mapped exactly between editing and Reading; it is mapped by scrolled fraction.
- The mode is per open page. Remembering it per note, and a wide-window layout with source beside preview, belong to M3.5.

## Known limitations

- **Typing in a very large note.** The framework's text field lays out the whole note as one paragraph. In the spike, one keystroke in a 10,000-line note took about 32 ms in profile mode on Windows with no styling at all, which is above one frame, and windowed styling adds about 5 ms. This is a limit of the M2 editor that M3 keeps; M3 does not try to remove it. Notes of ordinary size are unaffected. Removing it needs the editor of M14 or a paged editing model.
- **Windowed styling follows an estimate.** The line in view is estimated from the scrolled fraction. In a very large note with long wrapped lines the estimate can be off, and text scrolled into view stays unstyled until the caret is placed there.
- **Scanner subset.** Setext headings, nested emphasis, reference links, and indented code are not styled while editing. Reading mode renders them correctly.
- **Not validated:** a real soft keyboard and input method, mouse and touch selection, the `url_launcher` adapter against a real browser, and a physical arm64 device. They are on the manual checklist in `docs/10-testing-quality.md`.
