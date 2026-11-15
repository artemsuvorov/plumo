# M3.0 spike: Markdown rendering and editing

- Date: 2026-11-16
- Code: `spikes/markdown_spike/` (separate Flutter project; none of its packages are Plumo dependencies)
- Decides: D-06 and D-14 in `docs/12-open-decisions.md`, subject to the owner's approval

## Questions

1. Reading mode: `markdown` parser plus our own widgets, or `flutter_markdown_plus`?
2. Is `live_markdown_editor` trustworthy enough for Live Preview?
3. Do the candidates work with Flutter 3.50 and `material_ui` on Windows and Android?
4. Can one parsed model serve rendering now and wiki links, backlinks, and indexing in M4?

## Setup

| Item | Value |
|---|---|
| Flutter / Dart | 3.50.0 / 3.14.0 |
| `material_ui` | 1.11.0 |
| `markdown` | 7.3.1 |
| `flutter_markdown_plus` | 1.0.12 |
| `live_markdown_editor` | 0.11.0, with `native_adaptive_toolbox` 0.1.0 |
| Windows | Windows 11 x64, desktop debug build; timings also in profile mode |
| Android | emulator, API 37, x86_64, debug build |

The same checks (`spikes/markdown_spike/test/checks.dart`) ran three ways: `flutter test` on the host, `flutter test integration_test -d windows`, and `flutter test integration_test -d emulator-5554`.

How input was exercised: text input was sent to the attached input client as whole editing values, the way a platform keyboard or IME does, including a composing range; navigation and shortcuts were sent as key events. This runs each editor's real input and key handling in the real engine. It is not a person typing.

## Not validated

- A real soft keyboard, a real IME (candidate window, autocorrect, swipe typing), and a physical keyboard under a person's hands, on either platform.
- Mouse and touch selection, selection handles, and the context menu.
- A physical arm64 Android device, and Android release or profile builds.
- Clipboard operations.

These go on the manual checklist for the M3 slices that build the editor.

## Results

### 1. One parsed model for rendering and for M4: confirmed

`lib/model.dart` is an adapter over `markdown` that returns an app-owned model (blocks and inlines) with a custom `[[Target]]` / `[[Target|label]]` inline syntax. No `markdown` type leaves that file.

- The fixture produces headings, paragraphs, nested lists, task items with their checked state, a quote, a fenced code block with its language, a table, a rule, links, and an image.
- The same parse result gives the index data M4 needs: headings with levels, link destinations, wiki-link targets, tags, and image sources.
- Wiki links inside a fenced block and inside inline code are not reported as links.
- Malformed input (unclosed emphasis and fences, `[[`, a broken table, raw HTML, a 5,000-character heading) never throws; raw HTML comes through as literal text.
- `ReadingView` draws the model with ordinary widgets, takes its colors from the `material_ui` theme, builds blocks lazily (26 to 28 text widgets for a 10,000-line note), and a tap on a wiki link reports its target.

Limits found:

- **No source offsets.** `markdown` nodes carry no positions (confirmed in its source: `Element` has a tag, children, and attributes; `Text` has a string). The model cannot say where in the file a heading or link is. Reading mode and indexing do not need that. Live Preview, "jump to this heading in the source", and link rewriting on rename (M4) do.
- **Parsing a very large note is not free.** 10,000 lines (193,000 characters) parsed in about 300 ms in profile mode on Windows and about 400 ms in debug on the emulator; 1,000 lines took about 70 ms in debug. Index extraction is negligible. Large notes must be parsed off the UI isolate.

### 2. `flutter_markdown_plus`: works, but its theme lookup is wrong under `material_ui`

- It renders the fixture without errors and builds lazily, on both platforms.
- **Verified:** all five of its Material imports are `package:flutter/material.dart`, the library Flutter 3.50 deprecates. That library's `Theme` is a different class from `material_ui`'s. Inside a dark `material_ui` app, its `Theme.of` returned the light fallback theme, and the style sheet it derived had dark body text for a dark background. Every style would have to be passed explicitly, which removes most of the package's convenience.
- It does not hand the parsed tree to the app, so M4 indexing would be a second, separate parse.
- Wiki links appear as literal `[[...]]` text unless a custom syntax and builder are added.

Earlier this was recorded as an inference; it is now observed.

### 3. `live_markdown_editor`: not usable for M3

What works:

- **Source preservation.** For every format variant (LF, no trailing newline, CRLF, mixed endings with a lone CR, trailing spaces, tabs, combining characters and emoji) and the fixture, showing the text in Raw, Live, and Read and tapping in it left the text identical. Passed on the host and on Android.
- **Typing.** With its editing helpers switched off, the same input in Live and in Raw stored the same text, exactly as sent. With the default helpers, Enter in a list inserts the next `- ` marker, which is intended.
- **Composition.** A composing range was accepted, replaced, and committed without loss.
- Its own undo and redo, Ctrl+A, arrow keys, and Shift+arrow selection behaved correctly.
- Its parse tree has source ranges for every node.

What does not:

- **It does not build for Windows as published.** Its plugin `native_adaptive_toolbox` fails to compile: the CMake file does not link the plugin wrapper, there is no public header where Flutter's generated registrant looks for one, and the registration function has the wrong signature. The spike ran on Windows only with a local three-part patch (`spikes/markdown_spike/README.md`). The same native file keeps a pointer to a method channel that is destroyed when registration returns.
- **It did not build for Android on this machine** until a Gradle workaround was added: the plugin sets Java 17 without a Kotlin JVM target, which fails under a newer JDK.
- **Home, End, and Shift+End do nothing**, on Windows and on Android. The standard text field handled the same key events correctly. One consequence observed: Ctrl+A, End, Backspace deletes the whole note, because End does not collapse the selection.
- **On Windows the process terminated** during the mode-switching check, at the same point in two runs. The same check passes on the host and on Android, and the same text in isolation does not reproduce it. The cause was not determined; the native menu plugin is a suspect, not a finding.
- **Large notes.** A 10,000-line note took about 3.4 s to show its first frame in profile mode on Windows, and one keystroke took about 5 s in debug on Windows and 8.6 s in debug on the emulator. A profile-mode keystroke time was not obtained: in that run the editor did not take the input.
- It brings a second parser (about 21,700 lines of package code in total), so Live and Reading could disagree, and its publisher is unverified with one visible maintainer.

### 4. Styled source in the standard text field: correct input, with two limits

`lib/styled_controller.dart` styles Markdown ranges in the framework's text field. The spans always concatenate to exactly the text, for every variant.

- Input, composition, Home/End, Shift+End, Ctrl+A, Backspace, Delete, and undo behave as in the M2 editor on both platforms, because they are the framework's.
- **Limit: styling the whole note does not scale.** One keystroke in a 10,000-line note took about 890 ms in profile mode on Windows (7 s in debug; 12 s in debug on the emulator), against 32 ms for an unstyled field. At 2,000 lines it was 94 ms in profile.
- **Mitigation that worked:** styling only 200 lines around the caret and emitting the rest as plain text brought a keystroke to about 5 ms in profile at 10,000 lines (1 ms at 2,000). The unstyled field measured 32 ms in the same run; do not read a real difference into those two single measurements, only that windowed styling costs about as much as no styling.
- **Limit: markers can be dimmed, not hidden.** The field draws exactly the characters it stores. Bold, italics, heading sizes, code, and link colors render inline, and syntax markers are de-emphasized away from the caret line, but they still occupy space. Tables, checkboxes, and images cannot render inside it. This is a styled source editor, less than Obsidian's Live Preview.

Baseline worth knowing: the unstyled M2 editor itself needs about 32 ms per keystroke at 10,000 lines in profile mode on Windows, above one frame.

## Timings

Milliseconds. "Key" is one inserted character.

| 10,000 lines | Windows profile | Windows debug | Android emulator debug |
|---|---:|---:|---:|
| `markdown` parse to app model | 304 | 364 | 414 |
| Own widgets, first frame after parse | 7 | 59 | 105 |
| `flutter_markdown_plus`, first frame including its parse | 506 | 588 | 611 |
| Plain text field, key | 32 | 162 | 348 |
| Styled text field, whole note, key | 887 | 7,069 | 11,830 |
| Styled text field, 200-line window, key | 5 | 316 | 518 |
| `live_markdown_editor`, first frame | 3,431 | 4,886 | 5,920 |
| `live_markdown_editor`, key | not obtained | 5,087 | 8,591 |

Single runs on one machine and one emulator; treat them as orders of magnitude.

## Recommendation

1. **Reading mode: `markdown` behind an adapter, rendered by our own widgets.** Confirmed by the spike. Parse off the UI isolate above a size threshold.
2. **Do not adopt `flutter_markdown_plus`.** It is tied to the deprecated Material library and gives the app no model.
3. **Do not adopt `live_markdown_editor`.** It preserves source well, but it does not build on Windows, mishandles basic keys on both platforms, and is slow on large notes. Revisit only if it matures.
4. **Editing: keep the framework's text field with a styling controller, windowed around the caret.** This is Source mode styling and Live Preview level 1.
5. **Be explicit about what Live Preview means in M3:** inline styling with dimmed markers. Hidden markers and rendered blocks while editing need an editor of our own with source-offset mapping; that is a later, separately estimated piece of work, not a stretch goal of M3.

Dependencies to add, pending approval: `markdown` ^7.3.1 and `url_launcher` ^6.3.3. Nothing else.

## Consequences for the design

- The Markdown model needs a second, small source of truth for positions: a line-level scanner (heading lines, fences, list markers, inline delimiters) that works on raw text and knows offsets. The styling controller uses it now; M4 can use it for link rewriting. Fixture tests must hold it and the `markdown` adapter to the same answers on headings, links, and wiki links.
- Parsing and index extraction take a string and return plain data, so they can run in an isolate without change.
- Scroll position cannot be mapped exactly between Source and Reading without offsets; map by the nearest heading and its index instead.
