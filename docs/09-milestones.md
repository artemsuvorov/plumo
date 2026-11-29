# 09 — Delivery Milestones

## Delivery strategy

Use rapid iterations and vertical slices. Each milestone should produce something runnable and demonstrable. Avoid spending months building architecture before opening a note on both target platforms.

The order below intentionally validates platform risks early. Git and OAuth are late enough not to derail the first editor prototype, but a small Android storage/Git feasibility spike should happen near the beginning.

Estimates are rough solo-developer ranges, not promises. Assume part-time work around 10–20 hours/week. Adjust after the first two milestones.

## M0 — Toolchain and cross-platform skeleton

**Goal:** prove the toolchain and app shell on both targets.

Scope: project identity, application shell, basic navigation, development tooling, testing infrastructure, CI, and Windows/Android build verification. No vault, storage, Markdown, or sync code, and no dependencies beyond what the shell needs.

Deliverables:
- Flutter project created and builds on Windows and Android.
- Basic navigation and responsive shell.
- Formatting, linting, unit/widget-test setup.
- A minimal CI workflow runs formatting, analysis, and tests; it builds at least the targets supported by the selected runners.
- Debug and release build commands documented.
- A small example unit test and widget test demonstrate the expected test conventions.

Acceptance:
- App launches on a Windows machine and a physical Android device/emulator.
- A simple interaction works on both.
- A clean checkout can run the documented quality commands and CI reports their results.

Estimate: 2–5 days.

## M1 — Storage feasibility spike and vault skeleton

**Goal:** settle how the app accesses a vault on both platforms before building too much on top.

Storage decision: ADR-007 (Android vaults are app-private; vaults under `getApplicationDocumentsDirectory()`, app metadata under `getApplicationSupportDirectory()`; Android backup disabled). The storage implementation must satisfy "Storage implementation requirements" in `docs/04-architecture.md`.

Deliverables:
- Minimal `VaultStorage` interface over vault-relative paths, with one `dart:io` adapter for both platforms (atomic writes, traversal prevention).
- Shared storage contract test suite run on the host, on Windows, and on Android.
- Per-vault serialized write queue with a barrier.
- Vault registry stored in the app support directory, outside every vault.
- Windows: create a vault under Documents, or register an existing folder through a directory picker.
- Android: create a vault in app-private storage.
- Minimal UI: vault list, add vault, read-only browse of a vault's folders and Markdown files.
- Android Auto Backup explicitly disabled.
- ADR-007 recording the storage decision and MVP limitations.
- Git-on-Android smoke test with `git2dart` in a release build: init, add, commit, status, close and reopen the repository. Remote operations are deferred to M5.

Acceptance:
- The same storage contract passes on Windows and Android.
- Registered vaults survive an app restart; a missing or unreadable vault root is reported as unavailable, never as empty.
- The Git smoke test result on an Android release build is recorded.

Validation status: Android was validated only on an **x86_64 emulator** (API 37), not on a physical arm64 device. This covers the storage contract, vault persistence across a process restart, the packaged backup flags, and the `git2dart` smoke test. Before relying on Android storage or Git in later milestones, repeat the integration tests and the `git2dart` smoke test on a physical arm64 device.

Estimate: 1–2 weeks. This is a risk-reduction milestone, not UI polish.

## M2 — Local vault and note lifecycle

**Goal:** the first useful local-only application.

Deliverables:
- Create/open/recent vaults.
- Browse folders and notes.
- Create, rename, move, delete notes and folders.
- Basic editor based on raw Markdown source.
- Reliable autosave and save-state indicator.
- Optional: two-pane layout (folder list beside the editor) on wide windows. May move to M3 if M2 runs long.

Scope decisions (owner, 2026-11-15); the rules are in `docs/05-domain-and-filesystem.md`:
- Encoding and line endings are handled transparently, with no settings ("Encoding and line endings").
- Names follow one portable rule set on both platforms ("Note and folder names").
- Autosave is the primary persistence mechanism; lifecycle flushes are best-effort ("Autosave").
- Rename, move, and delete account for open notes ("Open notes and lifecycle operations").
- External-change detection is best-effort, with Keep mine / Load from disk ("External changes").
- Deleting a note or folder is permanent, after an explicit confirmation that states what will be destroyed. There is no trash in M2: an app-managed trash outside the vault needs copy-then-delete across drives for external Windows vaults. A recoverable trash is M8 work.
- The editor is a plain text field; the editor package decision stays with M3 (D-06).

Acceptance:
- Create and edit a note, close/reopen app, confirm content persists on both platforms.
- No network or account required.

Status: **accepted by the owner (2026-11-15).**

Validation status (2026-11-15):
- **Windows:** `integration_test/note_lifecycle_test.dart` passes on Windows desktop (debug). It drives the whole app over real storage: create a vault and a note, edit, autosave, start the app again over the same directories, find the text; then folder, rename, move, and delete. Debug and release builds succeed.
- **Android:** the release APK builds, and the owner ran the integration tests (`flutter test integration_test -d <android-device-id>`) and confirmed that they all pass.
- **Outstanding: physical arm64 device.** Android validation so far is not on a physical arm64 device. This is the same open item as in M1: before relying on Android storage or Git in later milestones, repeat the integration tests (and the M1 `git2dart` smoke test) on a physical arm64 device.
- **Not automated on either platform:** a real process restart (the test starts a new app instance in the same process), the Windows exit-request flush, the Android pause flush with a real soft keyboard, and editing a large note. These belong to the manual checklist in `docs/10-testing-quality.md`.
- The optional two-pane layout was not built; the browser and editor use push navigation on both platforms. It is now part of the responsive shell in M3.5.

Estimate: 1–2 weeks.

## M3 — Markdown experience

**Goal:** make notes pleasant to read and to write, in three modes over the same unchanged Markdown source.

Status: **accepted by the owner (2026-11-16).** Decisions are recorded in ADR-008; the spike results are in `docs/spikes/M3-markdown-rendering-and-editing.md`.

Modes (definitions in "Editor modes" in `docs/07-ui-ux.md`):
- **Source:** raw Markdown editing, with light syntax styling.
- **Reading:** rendered Markdown, read-only.
- **Live Preview:** formatting rendered inline while editing. In M3 this means inline styling with de-emphasized markers; the spike showed that hiding markers and rendering blocks while editing needs an editor of our own, which is later work.

Platform behavior:
- Android switches between an editing screen (Source or Live Preview) and a Reading screen with one control.
- Windows switches modes in place. Side-by-side source and preview is a desktop goal that arrives with the split panels of M3.5; M3 may ship a simple fixed side-by-side on wide windows only if it costs little.

M3 keeps the M2 visual style. Themes, typography, and the workspace layout are M3.5; M3 must only make every renderer style come from one place so that M3.5 can restyle it without touching the renderer's logic.

Slices, in order. Each is a runnable increment:

1. **M3.0 — Spike and decisions. Done (2026-11-16).** Code in `spikes/markdown_spike/`, results in `docs/spikes/M3-markdown-rendering-and-editing.md`. Not covered by the spike and left for the manual checklist: a real soft keyboard and IME, mouse and touch selection, a physical arm64 device.
2. **Markdown model.** A `markdown` feature with a parser adapter that turns source text into an app-owned document model (blocks and inlines), independent of Flutter. It is the model that M4 reuses for wiki links, headings, and tags. Beside it, a small line scanner that works on raw text and knows source offsets, because the parser's nodes have none. Fixture-driven unit tests hold the two to the same answers. Large notes are parsed off the UI isolate.
3. **Reading mode.** A renderer from the document model to Flutter widgets: headings, paragraphs, emphasis, strong, strikethrough, inline code, nested ordered and unordered lists, task lists (read-only), block quotes, fenced code blocks, tables, thematic breaks, links. Images show their alt text as a placeholder; image loading is M10. Raw HTML is shown as literal text. Text is selectable. Long notes build lazily.
4. **Mode switching.** Per-note mode with a visible control, a keyboard shortcut on Windows, and the edit/read switch on Android. Scroll position is kept approximately when switching. Unsaved text, autosave, and the external-change notices of M2 behave the same in every mode.
5. **External links.** HTTP(S) and `mailto:` links open through the platform handler behind a small port; every other scheme is inert and explained. Relative links and wiki links are M4.
6. **Source mode styling.** Headings, emphasis, code, links, and markers are styled in the source editor without changing a character, using the line scanner. Only a window of lines around the caret is styled, so typing stays fast in large notes. This styling pass is the foundation of Live Preview.
7. **Live Preview.** Inline formatting and heading sizes render in the editable text; syntax markers are de-emphasized away from the caret line and fully visible on it. Markers are not hidden (D-14).

Not in M3: hidden markers and block-level rendering while editing (clickable checkboxes, rendered tables and code blocks). The spike showed these need an editor of our own with source-offset mapping. It is listed under the optional later milestones.

Deliverables:
- Source, Reading, and Live Preview modes on Windows and Android.
- An app-owned Markdown document model and parser adapter.
- A documented list of supported and unsupported Markdown syntax.
- External link handling with a scheme allow-list.
- A Markdown fixture set under `test/fixtures/markdown/` used by model, renderer, and editor tests.

Acceptance:
- The fixture set renders in Reading mode on both platforms and matches the recorded expectations (widget tests over the document model and rendered structure, not pixel goldens).
- Rendering, switching modes, and opening a note in any mode never change the file: bytes on disk are identical unless the user edits text. This is tested for LF, CRLF, mixed endings, and a byte-order mark.
- Text typed in Live Preview and in Source produces the same file.
- Undo/redo, selection, copy/paste, and IME composition work in Source and Live Preview on Windows and on Android with a soft keyboard (manual checklist where it cannot be automated).
- A large note (about 10,000 lines) opens and scrolls in Reading mode without blocking the UI while it is parsed, and styling adds little to the cost of typing in it. Typing in such a note is itself slow in the framework's text field; that limit is recorded in ADR-008 and is not M3 work.
- External links open in the platform browser; a `javascript:` or `file:` link does nothing harmful.
- Unsupported syntax degrades to readable literal text, never to an error or a blank note.

Out of scope for M3: wiki links and backlinks (M4), in-note find (M4), images and attachments (M10), LaTeX, diagrams, embedded HTML, a formatting toolbar, and any visual redesign (M3.5).

Validation status (2026-11-16):
- **Automated, host:** 333 unit and widget tests pass. They cover the parser adapter and the scanner on the shared fixtures, the Reading view's rendered structure, the link allow-list, and the editor modes. Fourteen kinds of file (LF, CRLF, mixed and lone-CR endings, byte-order mark, trailing whitespace, tabs, Cyrillic, CJK, emoji, combining marks) are opened and cycled through every mode with identical bytes and no write; the same edit in Source and in Live Preview gives the same file.
- **Windows:** `integration_test/markdown_modes_test.dart` passes on Windows desktop (debug) together with the M1 and M2 integration tests. It writes Markdown, reads it rendered, follows a web link through the allow-list and is refused a script link, restarts, keeps a CRLF file with a byte-order mark byte-identical in every mode and in its format after an edit, and opens, reads, and edits a 10,000-line note. Debug and release builds succeed.
- **Android:** all 34 integration tests, including `markdown_modes_test.dart`, pass on an emulator (API 37, x86_64, debug), and the release APK builds.
- **Large note, measured in the integration test (debug builds, one run):** on Windows, opening took about 0.5 s, switching to Reading about 0.6 s, and replacing the text about 0.6 s. On the Android emulator: about 0.9 s, 1.0 s, and 2.7 s.
- **Not validated:** a real soft keyboard and input method, mouse and touch selection, clipboard, the `url_launcher` adapter against a real browser and mail app, and a physical arm64 device. These are the editor checklist in `docs/10-testing-quality.md`; the arm64 item is the same open one as in M1 and M2.
- **Deviations from the plan:** a note opens in Live Preview on both platforms, and the mode is not remembered per note; both are left to M3.5 with the workspace. The mode control is the same on Windows and Android. Scroll position is carried from editing to Reading by scrolled fraction.

Estimate: 2–4 weeks after the spike, which removed the largest uncertainty by narrowing Live Preview to inline styling.

## M3.5 — Visual design system and workspace UX

**Goal:** give the app its own look and a workspace that uses the screen well, on top of working M3 features.

Status: **complete; accepted by the owner (2026-11-18).** All seven slices are accepted; every acceptance item below is covered by an automated test (see "Acceptance as validated"). Plan approved 2026-11-16. Scope, tokens, and the initial concept are in `docs/17-visual-design-and-workspace.md`; a static concept prototype is in `docs/design/workspace-concept.html`. The concept is a starting point for iteration, not a specification.

Adjustments the owner made when approving the plan (2026-11-16):
- **Branch:** all of M3.5 is built on one `m35-workspace` branch, with incremental commits per slice.
- **Icons and fonts:** `material_ui` does not ship Material Symbols (verified in 1.11.0: only the classic `MaterialIcons` font with its outlined variants), so the existing outlined icons are used, all reached through one `PlumoIcons` class so the set can be swapped later without touching features. Inter and JetBrains Mono are bundled together with their licenses (D-15).
- **Split view:** before choosing, prototype `multi_split_view` against a custom split widget. Compare nested horizontal and vertical splits, resizing, keyboard accessibility, persistence, and behavior on Windows and Android. The package is added only if the prototype favors it.
- **Document lifecycle:** one shared `NoteDocument` per note, handed out as reference-counted leases; every pane has its own text controller. The last release flushes before disposal, and a failed save keeps the document (and its unsaved text) alive instead of disposing it.
- **Layout persistence:** versioned JSON written atomically. A corrupt file or a newer version than the app understands falls back to a default layout without overwriting or losing the file silently.
- **Review checkpoints:** a visual checkpoint for the owner after each of slices 1, 2, and 3. WCAG AA contrast and 200% text scaling are tested, not only checked by eye.
- **Priority:** tabs, basic splits, resizing, and persistence come first. Advanced drag-and-drop and drag-to-split are optional.
- **Android** stays adapted to touch and a phone screen; it does not get the desktop workspace.

Progress:
- **Slice 1, tokens and themes:** accepted by the owner at its visual checkpoint (2026-11-16, when approving slice 2). Tokens in `lib/design/`, fonts bundled (ADR-009), light, dark, and system themes with the choice in Settings, existing screens restyled. Contrast and 200% text scale are covered by tests. The owner approved the slice 1 look (2026-11-16).
- **Slice 2, document typography:** accepted by the owner at its visual checkpoint (when approving slice 3). The Markdown renderer and the editor take every size from the tokens; Reading, Live Preview, and Source share one centered 720 px column. Fixed on the way: Reading centered short blocks instead of aligning them to the column's left edge. The owner approved slice 2 (2026-11-16).
- **Slice 3, responsive shell:** accepted by the owner (2026-11-17). Windows: one persistent workspace (sidebar with vault switcher and folder tree, the note beside it with a status bar; resizable and hideable sidebar, an overlay on narrow windows). Android: separate screens that open in the vault used last, a bottom action bar instead of floating buttons, and a formatting toolbar above the keyboard. Both: New note creates and opens `Untitled.md`, names are edited in place, and every way of leaving a note saves first and asks before dropping unsavable edits. Integration tests pass on Windows desktop. Owner review (2026-11-17) asked for a polish pass before acceptance; done in follow-up commits: the tree highlight is the selection and the destination of new entries (folder: inside, note: beside, nothing: vault root; click empty space to deselect), grouped sidebar file actions with a destination label, one primary New note action, a shared bottom strip for Settings and the status bar with larger targets, Tab and Shift+Tab indentation (four spaces) that no longer moves focus out of the editor (the cause of the Space problem in code blocks), workspace shortcuts that keep working after the focused editor closes, and consistent icons, tooltips, and Escape. A second review round (2026-11-17) followed: destination in the New note and New folder tooltips instead of a label, one Create a vault action, an icon-only floating New note on Android with New folder in the top bar, one context-menu component with icons, groups, and compact rows, 32 px desktop rows and controls, and hover on Settings. Validation (2026-11-17, after both rounds): 435 unit and widget tests; all 34 integration tests on Windows desktop and on an Android emulator (API 37, x86_64, debug); real-app screenshots from both. Not validated: a physical arm64 device and real IME composition with the new Tab handling.
- **Slice 4, tabs:** accepted by the owner (2026-11-17). The tab strip is the note header on Windows (no title row; unboxed tabs, subtle active state, one hairline, hidden with no tabs). One pane per tab stays alive, so mode, scroll, and undo survive switching; open notes are shared through reference-counted leases, and a failed save on the last release keeps the document and its text. Close, middle click, drag to reorder, rename from the active tab, a dot for unsaved edits, Rename/Close/Close others/Reopen in the tab menu, Ctrl+W, Ctrl+Tab, Ctrl+Shift+T. A "Notes open in" setting chooses the default mode. Fixed on the way: a short tab's centre was its close button; Android's floating buttons flew between pages and lost taps. Validation (2026-11-17): 457 unit and widget tests; all 34 integration tests on Windows desktop and the Android emulator; real-app screenshots. Not yet: tabs restored after a restart (slice 5); Android keeps separate screens without tabs.
- **Slice 5, splits and layout persistence:** accepted by the owner (2026-11-18). On Windows the main area is a tree of two-way splits whose leaves are tab groups, each with its own tab strip. Split right (Ctrl+\), Split down (Ctrl+Shift+\), and Source beside Reading open from the tab menu or the keyboard; a note may be open in two groups, sharing one document through its lease, each pane with its own caret, scroll, and mode. Dividers are a custom widget (ADR-010, accepted with the slice, after the multi_split_view spike): dragged, or moved with the arrow keys when focused, and announced as sliders. The layout (splits, ratios, tabs with their modes, active tab and group, sidebar) is saved per vault as versioned JSON in app support storage, never inside a vault: written atomically half a second after a change and when the app hides or exits; a damaged file is set aside and explained, a newer version is left untouched and not overwritten; notes that are gone are left out when restoring. Keyboard focus stays in the workspace when the focused control goes away. Fixed on the way: a narrow group's tabs were cut off hard against the mode controls (they now fade); the integration driver tapped Android pages before they settled. Validation (2026-11-18): 495 unit and widget tests; all 35 integration tests on Windows desktop, including the acceptance test (three tabs, split right and down, a dragged divider, restart, same layout); all integration tests twice on the Android emulator (API 37; the split test is skipped there); real-app screenshots of splits in light and dark. Not done: drag-to-split and moving tabs between groups (optional per the plan); Android keeps separate screens without splits.
- **Slice 6, menus, shortcuts, and the command palette:** accepted by the owner (2026-11-18), after its integration test was changed to mock the clipboard.
  - Workspace actions are commands: one list drives the keys, the menu hints, and the command palette (`Ctrl+Shift+P`). The shortcut map is settled (doc 17).
  - Menus have one look on desktop, the editor's right-click menu included; on touch they open as bottom sheets, and a long press opens them.
  - Copy path, Copy relative path, and Show in Explorer are in the tree and tab menus (owner request from slice 3). Show in Explorer goes through a file-manager adapter that only Windows has.
  - Fixed on the way: the palette jumped as its list changed.
  - Validation (2026-11-18):
    - 519 unit and widget tests.
    - 36 integration tests on Windows desktop, including the palette and Copy path (the clipboard is mocked in the test; the user's clipboard is never touched).
    - 34 integration tests on the Android emulator (2 Windows-only tests skipped).
    - Explorer opened with the file selected for a path with spaces.
    - Real-app screenshots on Windows and Android.
  - Not done (optional): drag a note to a folder, drag a tab to a pane. Quick open waits for slice 7.
- **Slice 7, search panel shell:** accepted by the owner (2026-11-18).
  - Titles only, as planned: the panel and its keyboard flow are in place for M4's engine.
  - Windows: a sidebar search panel (Ctrl+Shift+F) and quick open (Ctrl+O, Ctrl+P), both built on one title matcher; quick open reuses the command palette's card, now a shared quick pick.
  - Android: a full-screen search from the vault screen's top bar.
  - The rule for which entries are shown moved into the vaults domain so search applies it too.
  - Fixed on the way: quick open's folder column floated mid-row (a regression from making the palette card shared).
  - Validation (2026-11-18):
    - 533 unit and widget tests.
    - 37 integration tests on Windows desktop, including search from the panel.
    - 35 integration tests on the Android emulator, including search from the screen (2 Windows-only tests skipped).
    - Real-app screenshots on Windows and Android.
  - Not done: full-text search, in-note find, and an index (M4).

M3.5 is deliberately separate from M3: M3 changes what the editor can do, M3.5 changes how the whole app looks and how its panes are arranged. Neither blocks M4 technically; the owner chooses the order after M3.

Slices, in order:

1. **Design tokens and themes.** Color roles, typography scale, spacing, radii, elevation, and icon set as one token layer over `material_ui` theming; light and dark themes; follow the system setting with a manual override. Existing screens are restyled with no behavior change.
2. **Document typography.** Reading and Live Preview use the document type scale, a readable measure, and the code font. Markdown styles come from the tokens.
3. **Responsive shell.** Windows: collapsible sidebar with vault switcher, folder tree, and note list; main area; status bar. Android: single-column navigation with system back, an editing toolbar reachable above the keyboard, and the edit/read switch. Owner requirements (2026-11-16):
   - **Windows:** the vault list → vault browser → editor sequence of pushed screens goes away. One persistent workspace: the vault switcher and the folder tree in the sidebar, the selected note in the main area.
   - **Android:** separate screens stay, with as few navigation steps as possible. The app reopens the last opened vault instead of starting at the vault list.
   - **No name dialog on creation:** New note immediately creates `Untitled.md` in the current folder (`Untitled 2.md` and so on when taken) and opens it. The note can be renamed inline in the tree or browser. New folder does the same with an inline name field where practical.
   - **No popups that take control:** prefer inline editing and non-modal feedback. Dialogs remain only where a decision cannot be undone, such as confirming a permanent delete.
4. **Tabs.** The tab strip replaces the note-title header (no title row above it); unboxed tabs with a subtle active state and one bottom hairline, hidden when no tab is open (owner direction, `docs/refs/obsidian2.jpg`). Open notes as tabs on Windows; reorder, close, reopen; one document per note shared by all its tabs through reference-counted leases (the M2 rule that a path opens one document stays).
5. **Splits and resizable panels.** Horizontal and vertical splits, tab groups, drag handles with keyboard-accessible resizing; source beside preview for one note; layout restored on restart from versioned JSON. Starts with the split-view prototype comparison.
6. **Context menus, shortcuts, and drag-and-drop.** Right-click and long-press menus for notes, folders, and tabs; a documented shortcut map and a command palette. Drag a note to a folder or a tab to a pane is optional.
7. **Search panel shell.** The panel, its placement, and its keyboard flow. The search engine itself is M4; before M4 the panel filters note titles only.

Deliverables:
- A token-based design system with light and dark themes, documented in `docs/17-visual-design-and-workspace.md`.
- The responsive shell, tabs, splits, and resizable panels on Windows.
- Android navigation and editing UX suited to touch and the soft keyboard.
- Context menus and the shortcut map; drag-and-drop for notes and tabs if time allows.
- Layout state persisted in app support storage, never in a vault.

Acceptance:
- No widget outside the theme layer hardcodes a color, font size, radius, or spacing value.
- Light and dark themes meet WCAG AA contrast for body text and controls; state is never signaled by color alone.
- On Windows: open three notes in tabs, split the area horizontally and vertically, resize the panels, restart the app, and find the same layout.
- On Windows: every action in the note and folder menus is reachable by keyboard.
- On Android: create, edit, read, rename, move, and delete with touch only; controls stay reachable with the keyboard open; system back behaves predictably at every level.
- Rename, move, delete, autosave, and external-change handling behave exactly as in M2 with several tabs and panes open on the same note; the M2 and M3 tests still pass.
- Text scaling up to 200% does not clip or overlap controls.

Acceptance as validated (2026-11-18):
- No hardcoded design values: `test/design/token_usage_test.dart` scans every widget outside `lib/design/`.
- WCAG AA contrast in both themes: `test/design/contrast_test.dart`; states also differ by weight, icon, or text.
- Layout restored after a restart: `integration_test/workspace_layout_test.dart` on Windows.
- Menus by keyboard on Windows: the workspace widget test "a row menu is reachable with the keyboard alone"; tab-menu actions are also in the command palette.
- Touch-only flows and system back on Android: the integration suite on the emulator (create, edit, read, rename, move, delete, search).
- Shared documents across tabs and panes: lease and workspace tests; the M2 and M3 tests still pass.
- 200% text: `test/app/text_scale_test.dart`.

Out of scope for M3.5: the search engine and backlinks content (M4), graph view, user-defined themes or CSS, a plugin or layout-extension API, floating windows, and tablet-specific multi-pane layouts.

Estimate: 3–5 weeks. Splits with tab groups are the largest part; if the milestone runs long, tab groups and drag-to-split move out first, and tabs with a single two-way split stay.

## M4 — Wiki links, backlinks, and search

**Goal:** implement the basic knowledge-management value proposition. After M4, notes are a connected knowledge base rather than files in a browser.

Status: **plan approved by the owner (2026-11-19).** Slice 0 is done: ADR-011 and ADR-012 were accepted by the owner (2026-11-19); the spike results are in `docs/spikes/M4-index-and-search.md`. Slices 1 to 7 are built on the `m4-links-search` branch and accepted; ADR-013 was accepted on 2026-11-21. Slices 8 and 9 were accepted by the owner on 2026-11-21, so every slice of M4 is accepted. The branch was fast-forwarded into `master` and pushed on 2026-11-21.

Progress:
- **Slice 1, wiki-link model and following links in Reading** (2026-11-19).
  - The parser adapter reads `[[wiki links]]` into the document model. A separate locator finds the same links in the raw text with exact ranges for the link, target, heading, and label. A check compares the two readings; a note where they differ will never be rewritten.
  - `NoteLinkResolver` and heading anchors implement ADR-011 as pure domain code. `nameKey` is the one match key: lower case and Unicode NFC (not NFKC) through `unorm_dart`, approved by the owner on 2026-11-19. Sibling collisions and heading anchors use it too. Names, paths, and text are never normalized.
  - Reading draws wiki links. A resolved link opens its note: in the active group on Windows, as a new screen on Android (Back returns). An ambiguous link names its candidates and opens none. Missing, hidden, and invalid targets explain themselves. The picker, Create note, and scrolling to a heading are slice 2.
  - Until the index (slice 3), the notes are listed from the files on every tap.
  - Validation (2026-11-19):
    - 578 unit and widget tests. They cover every link and heading of the `links_vault` fixture with the real note catalog, 400 generated documents (over 1,000 links) on which parser and locator agree, a deliberate disagreement, and exact ranges with CRLF and non-ASCII text.
    - All 38 integration tests on Windows desktop (debug), including the new `wiki_links_test.dart`.
    - 36 integration tests on the Android emulator (API 37, x86_64, debug); 2 Windows-only tests skipped.
  - Not validated: a physical arm64 device; screen-reader behavior of links in Reading.
- **Slice 2, unresolved and ambiguous links, headings, and following from the editor** (2026-11-19, accepted by the owner).
  - Reading draws a link by where it leads: one note (solid underline), several (dotted), none (muted, dashed). The state never depends on color alone, and screen readers hear "several notes" or "no note yet".
  - An ambiguous link opens the app's menu at the link (a bottom sheet on touch) with every candidate; the user chooses. "Make this link specific" is left for slice 8, because it rewrites the note.
  - An unresolved link offers Create note in the same menu, beside the linking note or at the path the link names (`NoteService.createNoteAt`, which creates missing folders and reuses one that exists under the same name key). Nothing is created unless chosen.
  - A heading anchor opens the note at the heading: Reading scrolls it to the top; Source and Live Preview scroll to its line and place the caret without focusing the editor (no keyboard on Android). The caret is placed only when the locator finds as many headings as the parser. A missing heading opens the note at the top with a message.
  - Windows: Ctrl+click on a wiki link in Source or Live Preview follows it.
  - Validation (2026-11-19):
    - 605 unit and widget tests; the intermediate commits were also checked on their own.
    - All 38 integration tests on Windows desktop (debug); `wiki_links_test.dart` creates a missing note and opens a heading in the real app.
    - 36 integration tests on the Android emulator (API 37, x86_64, debug); 2 Windows-only tests skipped.
  - Not validated: a physical arm64 device; screen readers; Ctrl+click with a real mouse (covered by a widget test only); headings in very long notes on a slow phone.
- **Slice 3, vault index** (2026-11-19, accepted by the owner). Built as ADR-012 describes, with the clarifications recorded there.
  - **Store:** one SQLite database per vault under `indexes/<vault id>/` in app support storage: notes, headings, links, and an FTS5 table. Every key comes from `nameKey`; index lookups resolve exactly as `NoteLinkResolver` (tested on `links_vault` and Unicode cases). Dependencies added: `sqlite3` 3.9.1 and `crypto`.
  - **Indexer:** one serial queue for everything that writes the index. Change events from the vault storage (also inside its barrier) are applied by reading the files as they are now. A rebuild records itself, so an interrupted one is redone on the next open.
  - **Opening:** a new, damaged, outdated, or interrupted index is rebuilt. A dirty one is reconciled fully. Otherwise a quick reconciliation runs, then a full one (hashing every note, parsing only changed ones) and SQLite's integrity checks.
  - **Failures** never reach a save: a failed update marks the index dirty (a marker file survives a crash) and retries with a full reconciliation; a damaged database is deleted and rebuilt.
  - **Trust:** the index answers only when it is up to date, not rebuilding, and not dirty. Otherwise the app walks the folders, as it does when an index cannot start.
  - **Isolate:** each vault's indexer runs in a background isolate that owns the only connection and reads the vault with blocking calls; questions are answered during long operations.
  - **App:** link resolution, link looks, quick open, and title search use the index. App resume reconciles quickly. On Windows the status bar says "Updating index" and the palette offers "Rebuild search index". Removing a vault deletes its index and layout; orphans are swept on start.
  - **Fixed on the way:** registering the wiki-link syntax had made the Markdown parser step through text one character at a time (eight times slower on 2,000 notes); runs of words pass in one step again, with the same parse result. Full reconciliation parsed every note before comparing hashes. Asynchronous file reads were about a hundred times slower than blocking ones on Android; the index isolate now blocks.
  - **Timings** (profile builds, 2,000 generated notes, 6.0 MB; one run each; `integration_test/index_timings_test.dart`):

    | Step | Windows | Android emulator (x86_64) |
    |---|---|---|
    | First open (rebuild) | 2.4 s | 1.8 s |
    | Reopen: database and file states | 7 ms | 8 ms |
    | Quick reconciliation | 198 ms | 45 ms |
    | Full reconciliation | 812 ms | 339 ms |
    | Integrity check | 290 ms | 187 ms |
    | Explicit rebuild | 2.5 s | 1.9 s |
    | One save until indexed | 8 ms | 18 ms |

  - **Validation (2026-11-19):**
    - 682 unit and widget tests. Among them are deterministic tests that pause a rebuild at a chosen note (before or after reading it) while the app edits, creates, renames, deletes, and moves notes and folders. Each ends equal to a fresh rebuild, with the app's write completing during the pause. Further tests cover incremental updates equal to a rebuild, failure and corruption recovery, the real isolate, and vault removal. The intermediate commits were checked on their own.
    - All 66 integration tests on Windows desktop (debug), including the storage contract in blocking mode and `index_test.dart`. In one of three full runs, the rename step of `note_lifecycle_test.dart` timed out waiting for the name field. Investigated and fixed separately (see the next entry).
    - All 64 integration tests on the Android emulator (API 37, debug); 2 Windows-only tests skipped.
  - **Not validated:** a physical arm64 device; vaults much larger than 2,000 notes; a process killed during a rebuild (simulated in unit tests by an interrupted database); Android has no index status or rebuild command yet.
- **Intermittent rename timeout on Windows, investigated before slice 4** (2026-11-19). An application bug, triggered by the test environment, not by the index:
  - **Reproduced** alone (1 run in 10, and 1 in 14 with tracing) as well as in the full suite. The driver now prints the UI state when a wait gives up: focus, name fields, menus, dialogs, panes, and the listing.
  - **Cause:** the trace showed the name field losing focus to Flutter's root focus scope, which is where Flutter parks focus when the app window loses focus at the OS level (other windows come and go during test runs). `InlineNameField` took any loss of focus for the user leaving it and ended the edit: an unchanged name closed the field, and a typed name would have been applied. The trace shows the same field instance losing focus and only afterwards being disposed, so it was not rebuilt or replaced by a refresh; the run that failed first did so at the tab-title rename, not in the tree.
  - **Fix:** losing focus to the parked root scope no longer ends editing. When the window comes back, focus returning to the field continues the edit, and focus landing elsewhere in the app ends it as before. Users switching windows mid-rename are protected the same way.
  - **Regression tests** (`test/design/inline_name_field_test.dart`) drive Flutter's own window-focus path. Two of them fail without the fix.
  - **Validation after the fix (2026-11-19):** 687 unit and widget tests; `note_lifecycle_test.dart` alone 20 times in a row; the full Windows integration suite twice (66 tests each); the Android emulator suite once (64 tests, 2 Windows-only skipped). No failures.
- **Slice 4, backlinks** (2026-11-20, accepted by the owner).
  - **Index:** each link row now carries its target's kind and normalized key and its context: the plain text of its paragraph, heading, or table cell, shortened around it with the link's text marked. Schema and derivation version 2, so existing indexes are rebuilt.
  - **Query:** backlinks are found in the index by key and kept when the full lookup rules (the same as `NoteLinkResolver`) lead the link to the note. An ambiguous link is listed under each of its notes, naming the others. A `[[#Heading]]` link within a note is not a backlink (ADR-011, section 7). Nothing scans the files: while the index cannot answer, the view says the index is updating and asks again when it is idle.
  - **Windows:** a right-hand panel with the active note's backlinks, as doc 17 describes; resizable, hideable, saved with the layout (Ctrl+Shift+B).
  - **Android:** a Backlinks button on the note screen opens the same list in a bottom sheet. With very large text, the header's save indicator shows its icon only (words as tooltip and label), so the header fits at 200%.
  - **Validation (2026-11-20):**
    - 700 unit and widget tests. For every note of `links_vault`, the index's backlinks equal resolving every link with `NoteLinkResolver`; they stay equal through create, edit, move, rename, and delete; ambiguity appears and disappears with a second note of the same title; Unicode forms, heading links, the untrusted state, and link contexts are covered. The panel and the sheet are tested with the real indexer in-process. The intermediate commits were checked on their own.
    - All 67 integration tests on Windows desktop, including `backlinks_test.dart` (a backlink with context, gone after a rename of the target, back after an edit links the new name).
    - 65 integration tests on the Android emulator (API 37, debug); 2 Windows-only tests skipped.
  - **Not validated:** a physical arm64 device; screen readers on the panel and sheet; a note with thousands of backlinks (the list builds every row at once).
- **Slice 5, full-text search** (2026-11-20, accepted by the owner; Latin accents keep folding). Basic, as planned; ADR-012 "Search semantics" has the rules as built.
  - **Matching:** every word typed must occur in the title or the text, as a word or the start of one, ignoring case. Query words go through `nameKey`, and the full-text table holds titles and text in NFC (derived data only). The tokenizer splits words at combining marks, so without NFC a decomposed `é` would not match, and a decomposed `й` would read as `и`. Typed search syntax is never interpreted. Latin accents fold for search (`cafe` finds `café`), as decided in the spike; ё/е, й/и, and compatibility characters stay distinct. Derivation version 3.
  - **Order:** notes with every word in the title first, then the rest; within each, relevance then path, so results are deterministic.
  - **Snippets** (stretch, done simply): a few words around the first match on one line, matched words in bold. Jumping to the match is not done.
  - **App:** the sidebar panel (Windows) and the search screen (Android) show full-text results and run again whenever the index has caught up. While the index cannot answer they say it is updating; without an index, search is unavailable. Nothing scans the files. Quick open still matches titles.
  - **Validation (2026-11-20):**
    - 715 unit and widget tests, among them: all words required, starts of words only, case, typed syntax, title matches first, ties by path, Cyrillic case and prefixes, ё/е and й/и kept apart, composed and decomposed text either way, compatibility characters, create/edit/rename/move/delete followed, an incremental index answering exactly like a rebuilt one, no answer while untrusted, and the panel and phone screen with the real index in-process. The intermediate commits were checked on their own.
    - All 67 integration tests on Windows desktop, including `search_test.dart` (title and text, case, Cyrillic, ё against е, all words required).
    - 65 integration tests on the Android emulator (API 37, debug); 2 Windows-only tests skipped.
  - **Not validated:** a physical arm64 device; search speed on vaults much larger than the 2,000-note timing vault; screen readers on the result rows.
- **Slice 6, find in note** (2026-11-20, accepted by the owner). As planned, without Replace.
  - **Matching** (`findInText`): ignores case and Unicode form through the same `nameKey` folding, applied per character with its combining marks, so offsets point into the note's own text and a match never starts or ends inside a character. Unlike search, accents are not folded: `cafe` does not find `café`. An empty query finds nothing.
  - **Bar:** `Ctrl+F` (a workspace command, so it also works from the tree, and in the palette) or "Find in note" in the note's menu (the way on Android). The query starts from a short one-line selection. `Enter`/`F3` next, `Shift+Enter`/`Shift+F3` previous, wrapping past either end; "n of m" or "No matches"; `Esc` closes and gives the keyboard back to the editor. The buttons keep the keyboard in the field.
  - **Source and Live Preview:** every match is highlighted in the field, the current one with a stronger background and an underline. The first match is the one at or after the caret. Moving to a match selects it and scrolls to it. Find only sets the selection: it never goes through the field's edit callback, so it never edits, saves, marks the note changed, or adds undo steps (tested: the file is not written, and one Undo still takes back the last real edit). Edits while the bar is open recount.
  - **Reading:** searches the text as shown (`readingTexts`, checked against what the renderer draws), so link addresses and markup are not found and a wiki link is found by its shown text. Matches are highlighted in the rendered text, links keep their taps and screen-reader labels, and moving to a match scrolls its top-level block into view. The bar stays open across modes and counts again in what the new mode shows.
  - **Placement:** find lives with the note pane (`features/notes`), not with index search, because it reads the open note's text and never the index.
  - **Validation (2026-11-20):**
    - 748 unit and widget tests, among them all three modes, empty query, no match, several matches, wrapping both ways, Cyrillic case, ё/е and й/и, composed and decomposed text, emoji, the selection as query, Escape, recount after an edit, no write or undo step, the phone menu, and Ctrl+F from the workspace tree. Every commit of the slice was checked on its own.
    - All 68 integration tests on Windows desktop, including `find_in_note_test.dart` (Live Preview and Reading counts, wrapping, Cyrillic, no match, empty query, the file not rewritten).
    - 66 integration tests on the Android emulator (API 37, debug), the same test through the note's menu; 2 Windows-only tests skipped.
  - **Not validated:** a physical arm64 device; screen readers announcing the match count; scrolling to the exact line of a match inside a very long Reading block (it scrolls to the block); find speed on very large notes with thousands of matches.
- **Slice 7, recoverable link updates** (2026-11-21, accepted by the owner with ADR-013). ADR-013 records the protocol; slice 8 will call it from rename and move.
  - **Plan and preview:** only the target ranges of the chosen links change, in the note's decoded text, encoded back in its own format; the new text is read again and must have the same links with the same headings and labels. Notes that are not UTF-8, whose links cannot be located exactly, or whose new target would change the link are left out with a reason. The preview lists each link before and after with its line.
  - **Journal:** one file per update under app support (`link_updates/<vault id>/`), written atomically before any note changes, holding each note's exact original bytes, the edits, and the hashes of the original and the updated bytes, behind a checksum. Damaged or unknown records are never acted on.
  - **Apply, finish, undo:** each note is checked and written in one exclusive step of the vault's write queue, and only from its original bytes to the updated ones or back. Missing or otherwise changed notes are left alone and reported; a failed write is reported per note and the rest go on. Because the decision comes from the bytes alone, every operation can be stopped anywhere and run again. Open notes are saved first or left out, and take the new text afterwards (or ask, when they have edits of their own).
  - **Recovery:** when a vault opens, a notice offers Finish, Undo, or Keep notes as they are for an interrupted update, Undo or Dismiss for one not yet dismissed, and Dismiss for an unreadable record; discarding original contents asks first. Interrupted or unreadable records block new updates. A vault with an undismissed update cannot be removed from the app.
  - **Revision after review (2026-11-21):** the journal's folder is synced with `fsync` on Android before any note is written, and a failed flush or sync stops every note write. Windows keeps the file flush and write-through rename but uses no directory sync, so its guarantee is scoped to crashes and termination, not power loss (ADR-013, section 10). Dismissing an unreadable record moves its exact bytes into a quarantine folder that the app never deletes, not even on vault removal; if that fails, the record stays active and keeps blocking updates and removal. Accepted with ADR-013 on 2026-11-21.
    - Validated: 848 unit and widget tests (directory-sync failures, quarantine failures, name collisions, vault removal), every commit on its own; 70 integration tests on Windows desktop; 68 on the Android emulator (2 Windows-only skipped), including the real directory `fsync`.
  - **Validation (2026-11-21):**
    - 824 unit and widget tests, among them: a crash injected at every named step of an apply, then recovery by finish and by undo, each recovery itself crashed at every one of its steps and run again (over 50 combinations each way), and once more with nothing left to do; an undo crashed at every step; byte-for-byte preservation with a byte-order mark, CRLF, mixed line endings, trailing whitespace, and non-ASCII text; external changes before, during, and after an update; per-note write failures; journal write failures before and after the notes; damaged, truncated, and unknown records; leftover temporary files; open notes; the notice and review on both layouts. Every commit of the slice was checked on its own.
    - All 69 integration tests on Windows desktop, including `link_update_recovery_test.dart` (an update interrupted on real files is found after a restart, finished, undone, and dismissed, with exact bytes).
    - 67 integration tests on the Android emulator (API 37, debug); 2 Windows-only tests skipped.
  - **Not validated:** a physical arm64 device; a real process kill or power cut (crashes are simulated at named steps; power loss is scoped out on Windows and depends on the device honoring `fsync` on Android); applying an update from the app, which slice 8 adds; very large notes in one update (planning runs on the UI isolate).
- **Slice 8, link updates on rename and move** (2026-11-21, accepted by the owner after two review rounds). ADR-011, section 8, as built.
  - **Affected links:** in the same exclusive step as the move, the app lists the vault's notes from its folders; planning lists them again and reads every note's current contents (the index is not used, since it can be behind the files). A link is affected when it led to a moved note alone before and does not lead to it now; its new target is the bare title when unique, else the shortest unique path suffix, else the full path, keeping a written `.md`; heading and label stay. Ambiguous, unresolved, and newly resolving links are not rewritten; a case-only rename breaks nothing.
  - **Offer:** a non-modal notice, above the panes on Windows and in every folder list and on the note screen on a phone: "Renamed "Plan" to "Roadmap". 3 links in 2 notes no longer lead to it." Update links plans again from the current files, shows the preview, applies through the journal (ADR-013), and reports per note; Leave changes nothing. Offers are saved before the move and come back after a restart, counted again from the current files.
  - **Open notes:** saved before planning, so the plan holds what the user sees; a note that cannot be saved or waits for a choice is left out and reported; afterwards open notes show the new text.
  - **Recovery:** an update applied after a rename is journaled like any other: Undo from the notice until dismissed, and an interrupted one is offered on the next open and blocks new updates until decided.
  - **Validation (2026-11-21):**
    - 876 unit and widget tests, among them: affected links and new forms (renames, title clashes, case-only renames, notes and folders moved, links inside the moved notes, ambiguous and unresolved links, case collisions); offers through the note service with the index's sources and without them; Leave; open notes with unsaved edits and with a pending choice; a note that cannot be written; an update interrupted after a rename, recovered, and blocking the next one; the offer, preview, report, and cancel on both layouts. Every commit of the slice was checked on its own.
    - All 71 integration tests on Windows desktop, including `link_updates_after_rename_test.dart` (offer, preview, exact bytes, Undo, Leave, with the real index).
    - 69 integration tests on the Android emulator (API 37, debug); 2 Windows-only tests skipped.
  - **Revision after review (2026-11-21):** planning no longer uses the index, so a link saved but not yet indexed is updated (a deterministic test holds the index behind and fails with the old path); offers survive restarts and follow notes moved again. The Android test driver now waits until a new vault is open, a race the new restart test exposed.
    - Validated: 892 unit and widget tests, every commit on its own; 72 integration tests on Windows desktop; 70 on the Android emulator (2 Windows-only skipped), clean in two full runs in a row. Two tests waited too little for a rename or move, which now lists the vault and saves its offer in the move's own step: the driver now waits until a new vault is open on Android, and `note_lifecycle_test.dart` until a moved file is in place. One earlier failure of `wiki_links_test.dart` on the emulator was not reproduced in three later runs; its output was not kept.
  - **Final adjustments (2026-11-21):** a rename or move whose offer cannot be saved is refused ("Nothing was moved") rather than kept in memory only. The vault is listed and read for link updates on a background isolate (`IsolateVaultScanner`, blocking reads as the index uses); the listing is still awaited inside the move's exclusive step, so app writes queue behind it (tested: a new note and an open note's save issued during the snapshot wait, are not in it, and are planned afterwards). The link resolvers are built on that isolate and the Android directory fsync runs on a short-lived one.
    - Performance on 5,001 notes, 250 linking to the renamed one (debug builds; `relocation_timings_test.dart`): Windows desktop rename 1.7 s, offer counted 3.6 s, preview 3.8 s, update 2.7 s, longest UI pause while scanning 90 ms against 84 ms for the same interaction without a scan; Android emulator 1.6 s, 2.8 s, 2.9 s, 12.0 s, 162 ms against 225 ms.
    - Validated: 895 unit and widget tests, every commit on its own; 73 integration tests on Windows desktop; 71 on the Android emulator (2 Windows-only skipped) in two clean runs in a row.
  - **Not validated:** a physical arm64 device; renames made by other programs (not offered; their links show as unresolved). Applying a large update is slow on Android (12 s for 250 notes on the emulator): notes are written one at a time on the UI isolate's async I/O, each with its own check, as ADR-013 requires.
- **Slice 9, `[[` suggestions** (2026-11-21, accepted by the owner). Scope approved by the owner on 2026-11-21: suggestions only; front matter moved to the metadata milestone.
  - **Where:** while the caret is in an unfinished or open link's target, as the link locator and the parser read the note if the link were closed there; never in code, escapes, embeds, Markdown links, or after `|` or `#`. Notes over 20,000 characters get none.
  - **What:** notes ranked by title as quick open ranks them, at most eight, with their folders. Title matching now compares as names are compared everywhere (`nameKey`), so composed and decomposed forms match, for quick open too.
  - **The link written** is decided against the vault's current files just before insertion, never the catalog alone (owner, 2026-11-21): the bare title when it leads to the note alone, else the shortest unique path, else the path from the root (`/Plan` for a root note whose title another note shares; link updates after a rename now use this too). A note gone or no longer nameable is explained and nothing is written; the edit is made only if the text and caret did not change meanwhile.
  - **Editing:** one undoable change through the editor's edit path, saved like typing; `]]` added only when the link is not closed; a following heading or label kept; text an input method was composing is replaced with the query and the new value has no composing range.
  - **Windows:** a list at the caret, `Up`/`Down`, `Enter` or `Tab`, `Esc` (closed until the caret leaves that link). **Android:** a strip above the keyboard in place of the formatting buttons. Clicking or tapping never takes focus from the editor.
  - **Validation (2026-11-21):**
    - 944 unit and widget tests, among them where suggestions apply and not (fences, code spans, escapes, embeds, Markdown links, separators, CRLF, Cyrillic, tables, size), insertion byte for byte, the owner's regression (a duplicate title on disk that the index, held behind, has not seen: the link leads to the chosen note alone where the index alone would have given an ambiguous title), both layouts' keys, clicks and taps, one undo step and the save, a composing range, and a note deleted before choosing. Every commit of the slice was checked on its own.
    - All 74 integration tests on Windows desktop, including `link_suggestions_test.dart` (a duplicate written by another program gives `[[/Plan]]`).
    - 72 integration tests on the Android emulator (API 37, debug), 2 Windows-only skipped, in two clean full runs in a row, including the same test through the strip.
  - **Not validated:** a real soft keyboard and input method (the composing case is covered through the test text input only); screen readers on the list and strip; a physical arm64 device.

**Priority (owner, 2026-11-19):** correctness of link resolution, indexing, and recovery comes before search features. Search ships deliberately basic; when time is short, search refinements (snippet polish, jumping to the match, ranking) give way first, never resolution, index consistency, or recovery.

Decisions the owner made when approving the plan (2026-11-19):
- **Note identity** is the note's normalized vault-relative path. The title (the file name without `.md`) is an attribute used for display and lookup. No identifiers are written into note files (D-08, ADR-011).
- **Title matching** ignores letter case. A link that matches more than one note is ambiguous and always asks the user to choose; the app never picks one.
- **Rename and move** offer to update the links they would break. Links are never rewritten silently.
- **Creating an unresolved target** puts the new note beside the note that holds the link, unless the link is path-qualified, which names the location.
- **Search engine:** SQLite FTS5 is preferred, subject to the spike in slice 0. No Drift (D-09, ADR-012).
- **Tags** are out of M4; D-07 stays open.

Additional requirements (owner, 2026-11-19):
1. Source positions of links are mapped precisely and tested; link rewriting is tested for safety. Wiki-link-like text inside code, escaped expressions, and embeds is never modified.
2. Heading-anchor resolution is defined, including duplicate headings and punctuation (ADR-011).
3. An index failure never blocks or fails a successful note write. The index is marked dirty and reconciled later.
4. Tests cover SQLite/FTS5 availability in Windows and Android release builds, Unicode and Cyrillic search, incremental-versus-rebuild consistency, and recovery from a corrupt index.
5. Removing a vault removes its per-vault index data (and its other app-managed data, such as the saved layout).

Added when the ADRs were accepted (owner, 2026-11-19):
6. **Recoverable link updates.** Before link updates ship, multi-note updates become recoverable: original contents preserved, interrupted or partial updates handled on the next open, a preview before applying, and failures reported. Per-note atomic writes alone are not enough. Path normalization is defined the same way on every platform (ADR-011, section 1a).
7. **Index consistency during rebuilds.** Changes made while a full rebuild or reconciliation runs are never lost; tests drive them at controlled points. Indexing never blocks a successful save. Reopening the database and the full integrity and reconciliation passes are timed and reported separately (ADR-012).

Slices, in order. Each is a runnable increment with incremental commits:

0. **Decisions and spike.** ADR-011 (link identity, syntax, resolution, heading anchors, rewriting). The D-09 spike: SQLite FTS5 through the `sqlite3` package against an in-memory index, on a generated vault, in Windows and Android release builds; results in `docs/spikes/M4-index-and-search.md` and ADR-012. A `links-vault` fixture. The owner reviews ADR-011, ADR-012, and the spike results before slice 1 starts.
1. **Wiki-link model and following links in Reading.** A wiki-link node in the document model and an exact source range for every link from the scanner; the parser and the scanner agree on every fixture. A pure resolver over the list of notes. Reading draws links and opens resolved ones.
2. **Unresolved and ambiguous links, and following from the editor.** Distinct style and Create note for unresolved links, a picker for ambiguous ones, Ctrl+click in Source and Live Preview on Windows, heading anchors per ADR-011.
3. **Vault index.** Every key in the index comes from `nameKey`, and a test requires the index and `NoteLinkResolver` to resolve alike. Per-vault index in app support storage, fed by change events from the serialized vault storage after successful writes; reconciliation on vault open and app resume; dirty marking when an update fails; rebuild command; corrupt or outdated index deleted and rebuilt; per-vault data removed with the vault; changes during a rebuild never lost (tested at controlled points); reopen, reconciliation, integrity, and rebuild timed separately. Quick open and link resolution use the index. Key test: an index updated incrementally through create, edit, rename, move, and delete equals a full rebuild.
4. **Backlinks.** Right side panel on Windows (resizable, hideable, saved with the layout), a sheet on Android; each row shows the linking note and the line around the link; ambiguous links are listed under every candidate, marked as ambiguous.
5. **Full-text search (basic).** The search panel and the Android search screen query the index: every word must match, case ignored, prefixes count, titles rank first; a short snippet per result.
6. **In-note find.** Ctrl+F find bar per pane with next and previous and a match count, in Source, Live Preview, and Reading; on Android from the note menu. No replace.
7. **Recoverable link-update journal.** The machinery of requirement 6, with its own ADR: plan and preview of a multi-note update, a journal with the original contents written before any note changes, apply with per-note verification, and finish, undo, or keep for an interrupted update on the next open. Tested with failures injected after every step.
8. **Link updates on rename and move.** A non-modal notice offers to update the links a rename or move would break; the update goes through the preview and the journal of slice 7 and reports every note that could not be updated.
9. **`[[` suggestions in the editor** (scope approved by the owner, 2026-11-21). While the caret is in an unfinished link's target, notes are suggested by title; choosing one inserts the shortest target that leads to it alone, revalidated against the vault's current files just before insertion, never from the index alone. A popup at the caret on Windows, a strip above the keyboard on Android; one undoable edit; text being composed by an input method is never lost or doubled. Front matter moved to the metadata milestone.

Deliverables:
- `[[Wiki Links]]` parser/resolution.
- Unresolved-link UI and create-target action.
- Backlink index.
- Global full-text/title search.
- In-note find with next/previous.
- Index rebuild and incremental update path.

Acceptance:
- Link resolution works with duplicate filenames and missing targets according to documented policy.
- Backlinks/search update after create/edit/rename/move/delete and survive index rebuild.

Out of scope for M4: tags, front-matter interpretation and presentation (D-07; the metadata milestone), aliases, embeds, unlinked mentions, graph view, replace in find, regular-expression search, renaming headings with link updates, and a file watcher (reconciliation on open and resume is the correctness path).

Estimate: 3–4 weeks (the original 2–3 did not count the backlinks panel and link updates).

## M5 — Git backend technical spike

**Goal:** prove, or disprove, a Git backend that can carry Plumo's sync on Windows and Android without weakening its data-safety rules, and gather what the repository-layout and conflict-handling decisions need. M5 is a spike: it ends in decisions, not in a sync feature.

Status: **complete (2026-11-22).** All ten slices are done, and their results are in `docs/spikes/M5-git-backend.md`. The decisions were accepted by the owner on 2026-11-22:
- ADR-014: git2dart as the backend;
- ADR-015: the repository layout;
- ADR-018: conflict copies;
- ADR-017: M7 authentication, a side task.

The conflict requirements are canonical in `docs/16-conflict-resolution.md`, and the sync-record design for M6 is `docs/18-sync-record-and-recovery.md`. Nothing is implemented in Plumo, and its dependencies are unchanged.

**Acceptance as validated:**
- Every item holds, with two gaps carried into M6 and recorded in the spike report:
  - on the ARM64 translated release build, the full integration step (apply through Plumo's storage and the merge commit) ran only on Windows. ARM64 covered clone, push, fetch, interruption, refused pushes, and building the merge input;
  - kills during conflict-copy creation and resolution are M6 tests (ADR-018, "Validation").
- A physical arm64 device stays a pre-release requirement (M8).

Plan history: the plan was approved by the owner (2026-11-21). The owner approved the post-M4 assessment and set the constraints below, then approved this plan with one change: delete vs. edit is a conflict requiring resolution, and unresolved conflicts preferably keep the other version as a conflict copy (2026-11-21).

Constraints (owner, 2026-11-21):
1. **Isolated spike.** The work lives in `spikes/git_backend/`, a separate Flutter project like the earlier spikes (`spikes/` is excluded from analysis). Plumo's `pubspec.yaml` gains no Git dependency until a backend is accepted in an ADR. Where the spike needs Plumo code (storage, the link-update journal, relocation offers), it uses Plumo through a path dependency; the dependency points from the spike to Plumo, never back.
2. **No backend is assumed.** `git2dart` is a candidate, not the default. Its `Repository.status` omitted untracked files in M1 (`docs/spikes/M1-git2dart-android-smoke.md`); that is a mark against it until fixed and covered by regression tests. Rejecting every candidate is a valid outcome and reopens ADR-003.
3. **No repository layout is chosen in M5.** Three layouts are compared (below) and decided in an ADR after the spike.
4. **Git never bypasses Plumo's storage for note contents.** Merged or downloaded note contents reach the vault only through Plumo's serialized storage with atomic writes, in an exclusive step, so the index, open documents, and journals see every change. Git owns objects, refs, and transport; it does not check note files out into the vault behind Plumo's back.
5. **Conflict resolution is a user-facing requirement.** M5 checks that the backend can supply what the intended handling below needs; the UI itself is M6.
6. **Mandatory validation:** release builds on Windows x64 and an **arm64-only release build on the Android emulator's ARM64 translation** (an x86_64 Google APIs or Google Play image with `libndk_translation`; the APK carries no x86_64 code, and the probe proves the Dart VM runs as `android_arm64`), and TLS certificate verification left on and proven to reject bad certificates on both. **Revised by the owner (2026-11-22):** ARM64 translation replaces the physical arm64 device for M5. A physical arm64 device remains a **pre-release requirement** (M8), not a prerequisite for completing the spike. A true arm64-v8a system image was not used: on this x86_64 PC it runs only under full software emulation, and the owner declined the download.
7. **Export and backup stay out of M5.** They remain a separate consideration (ADR-007 requires export/import or sync before release).

### Backend candidates

Screened on paper first (slice 1); at most two go on to prototypes. Facts are checked against current package pages and repositories at screening time, not taken from this list.

- `git2dart`: libgit2 over FFI with prebuilt binaries; passed the M1 local smoke test on an x86_64 emulator; status bug open.
- `git_dart`: pure Dart; simpler packaging; maturity, protocol coverage, merge support, and performance unknown.
- A thin FFI binding of our own to libgit2 (or a maintained fork of an existing one): only the calls Plumo needs; more native build work, which `git2dart_binaries` currently does for us.
- A Rust Git implementation (such as gitoxide) through a Dart–Rust bridge: check push and merge support before going further.
- A bundled Git executable is not a candidate: it does not exist on Android.

Criteria: Windows x64 and Android arm64 release builds; HTTPS with a credential callback and verified TLS; fetch, push, merge base, and reading blobs and trees without a checkout; correct status; behavior with non-ASCII paths, CRLF bytes, and case-only renames; interoperability with repositories made by command-line Git; thread and isolate model; binary size; license; maintenance health and how fast a bug like the status bug could be fixed.

### Repository layouts to compare

- **A. Repository per vault:** `.git` inside the vault folder.
- **B. Repository outside the vault:** the vault is the working tree, the Git directory lives in app support (libgit2 and command-line Git both support a separate Git directory).
- **C. Shared workspace:** one repository whose top-level folders are vaults.

Compared on:
- **Windows UX:** opening an existing folder, folders that are already Git repositories (for example from obsidian-git), what the user sees in Explorer, how many remotes a user sets up per device.
- **Android constraints:** app-private storage, every vault already under `<documents>/Plumo/`, data lost on uninstall, metadata in app support (ADR-007).
- **External tooling:** whether command-line Git, other editors, and other sync tools still work on the folder, and whether they can damage Plumo's state.
- **Backup:** whether copying a vault folder carries its history; what is lost if app support is cleared.
- **Enabling and disabling sync:** turning sync on for an existing vault, off again without deleting history, moving a vault into or out of a workspace, removing a vault.
- Also: sharing one vault on its own, the blast radius of one failing sync, and the rule that app-managed metadata never lives inside a vault (is `.git` app metadata or portable user data?).

The spike proves each layout is feasible with the chosen backend (B: separate Git directory; C: two vaults in one repository, a conflict in one not blocking the other) and records the comparison. The ADR decides.

### Intended conflict handling (user-facing)

**Moved to `docs/16-conflict-resolution.md`, "User-facing conflict handling"** (M5 slice 9, 2026-11-22), with the owner's decisions of 2026-11-21 and 2026-11-22. That document is the canonical specification. The mechanisms are in ADR-018, and crash safety in `docs/18-sync-record-and-recovery.md`.

### Correctness criteria for the spike

Beyond the transport working at all:
- **Status:** untracked, modified, deleted, renamed, and staged files are reported correctly, in nested folders, with Cyrillic names, and with case-only renames on Windows; regression tests pass on both platforms.
- **Bytes:** note bytes round-trip exactly (CRLF, LF, mixed, byte-order mark); no line-ending conversion is configured or written into users' repositories.
- **Working-tree ownership:** merged and downloaded contents are written through Plumo's serialized storage and visible to the index and to open `NoteDocument`s; the commit is built from exactly the bytes Plumo wrote.
- **Interruption and recovery:** the process is killed at named points (after fetch, during merge, between note writes, after writing and before commit, after commit and before push, during push). On restart no note is lost or half-written, no side is lost, and the sync finishes or retries cleanly. A successful local merge followed by a failed push stays retryable.
- **Pending link-update journals (ADR-013):** a sync does not start while a vault has an unfinished link-update journal and says why; a half-applied link update is never committed; once the journal is finished or undone, sync proceeds.
- **Pending relocation offers:** after a sync changes files, pending offers are counted again from the current files; an offer whose notes were changed, moved, or deleted by the sync is never applied from a stale plan; an incoming remote rename does not by itself create a local offer (deferred to M8, below).
- **Failures are distinct and visible:** offline, timeout, authentication refused, TLS failure, non-fast-forward, and disk errors are told apart.
- **Conflict recovery:** for every conflict case of slice 5, including delete vs. edit both ways, both versions survive the conflict and each way of resolving it, with the process killed at each step; a conflict copy, where the prototype makes one, is not resolved to by any link and does not change any backlink count.
- **Credentials:** the spike's token comes from an environment variable or a git-ignored local file; it never appears in a URL, log, commit, fixture, or crash output.

Slices, in order. Each ends with its findings recorded in `docs/spikes/M5-git-backend.md`:

0. **Setup.** This plan reviewed by the owner. The spike project with its path dependency on Plumo. Local bare repositories for most tests; one private GitHub test repository for real HTTPS; a fine-grained test token kept outside the repository. A physical arm64 Android device available.
1. **Backend screening.** The candidates above against the criteria, on paper and with a minimal build check; at most two chosen for prototypes, the rest rejected with reasons.
2. **Local operations and status.** Init, open, add, commit, history, and the status matrix above on the prototypes. `git2dart`'s status bug is fixed (upstream, a fork, or a documented workaround) with regression tests, or `git2dart` is rejected.
3. **Repository layouts.** Feasibility of A, B, and C with the prototypes; the comparison recorded against the criteria above.
4. **Remote transport and TLS.** Clone, fetch, and push over HTTPS to the private test repository with a credential callback, on Windows and the ARM64-translated release build. TLS verification on, with negative tests (an expired, self-signed, and wrong-host certificate are rejected). Offline, timeout, and refused-authentication results.
   - **Attachment and sync architecture evaluation** (owner, 2026-11-22). Before Git is selected long-term, compare Git for the whole vault, Git + Git LFS, Git for Markdown with a separate content-addressed attachment layer, file-based sync (WebDAV or Syncthing-style), and a dedicated sync backend, on repository growth, first and incremental transfers, binary conflicts, deduplication, offline and lazy download, deletion and garbage collection, hosting quotas and portability, Windows and Android complexity, and fit with Plumo's storage and write pipeline. Establish what `git2dart` actually supports for LFS. Representative workloads: large images, repeated replacement, several devices with the same attachments. Attachments stay ordinary vault files; the storage abstraction stays provider-independent; no LFS or other backend dependency is added to Plumo. Slice 4 continues as a Git remote-operations prototype; no backend is selected until this evaluation is accepted.
5. **Divergence and conflict inputs.** From the backend, produce base, local, and remote contents and rename and delete information for: non-fast-forward, disjoint edits, overlapping edits, delete vs. edit both ways, rename vs. edit, rename vs. rename, add vs. add, several conflicting notes beside clean changes. Draft the backend side of the `MergeEngine` input contract (`docs/16-conflict-resolution.md`); no product merge rules yet. Prototype a conflict copy far enough to check that it syncs, is recognized from sync state, and stays out of link resolution and backlinks.
6. **Working-tree ownership.** Apply merged and downloaded contents through Plumo's serialized storage and atomic writes in one exclusive step; build the commit from those bytes; no checkout of note files. Check the interplay with open `NoteDocument`s (save before snapshot, reload or merge after).
7. **Interruption, recovery, and Plumo state.** A prototype durable sync record in app support; the kill-point matrix; idempotent re-runs; link-update journals and relocation offers as in the criteria above.
8. **Threading, performance, release builds.** Git calls off the UI isolate (likely one long-lived isolate that owns the repository, since FFI calls block and native handles cannot cross isolates); first commit, status, clone, and fetch timed on the 2,000- and 5,000-note vaults on both platforms; Windows x64 release builds, and Android arm64 release builds under the emulator's ARM64 translation; per-ABI APK or App Bundle size; license notices.
9. **Decisions.** ADR-014, the backend (or none, reopening ADR-003). ADR-015, the repository layout. The conflict-handling requirements above moved into `docs/16-conflict-resolution.md` with the owner's changes. The conflict-copy design and how the recovery guarantee is met, proposed for the owner's review in an ADR that covers at least the portable identity, the deterministic conflict ID, crash-safe and idempotent creation and resolution of the copy and its metadata, and the availability semantics for offline devices (owner, 2026-11-21). The sync-record design for M6. M6's scope adjusted and the overall estimate revised, as planned after M5.

Deliverables:
- `docs/spikes/M5-git-backend.md` with every slice's results, versions, timings, and what was not validated, including the attachment architecture evaluation and its recommendation.
- The spike project in `spikes/git_backend/`, with its tests; no change to Plumo's dependencies.
- ADR-014 (backend) and ADR-015 (repository layout), proposed for the owner's review.
- The conflict-handling requirements in `docs/16-conflict-resolution.md`.

Acceptance:
- On Windows x64 and the ARM64-translated Android release build: a real note is committed, pushed, changed remotely, fetched, and integrated, with TLS verification on and bad certificates rejected.
- Status is correct for the whole matrix above on both platforms; regression tests pass.
- Merged and downloaded note contents are applied only through Plumo's serialized, atomic storage, and the commit matches the bytes written.
- For each conflict case in slice 5 the backend supplies what the intended handling needs, or the gap is written down.
- The recovery guarantee holds in the prototype for every conflict case and every way of resolving it, delete vs. edit included; the conflict-copy design is proposed with its link and index rules. In the prototype, a second device that receives a copy through sync recognizes it and excludes it alike; two devices detecting one conflict end with one copy; a kill during creation or resolution leaves no orphaned copy or metadata.
- Every kill point leaves notes intact and the sync recoverable; link-update journals and relocation offers behave as in the criteria.
- The three layouts are compared on the stated criteria; the backend and layout are proposed in ADRs, or every backend is rejected with reasons.
- Limitations and remaining work are documented.

Risks and caveats:
- **arm64 on real hardware stays untested in M5.** Every slice of M3 and M4 lists a physical arm64 device as not validated, and M1 ran on an x86_64 emulator. Translation runs the real ARM64 libraries, but not on an ARM CPU: timing, memory ordering, and the vendor's own TLS and file-system behavior can still differ. A physical device is the pre-release check (M8).
- **TLS on Android.** A bundled OpenSSL may not find Android's system certificates. The fix must keep verification on; disabling it is never an acceptable workaround, even in the spike.
- **Blocking FFI and isolates.** Long native calls freeze the UI if made on its isolate; native handles cannot be sent between isolates.
- **Working-tree ownership may fight the library.** Some libraries assume a checkout; building commits from Plumo-written bytes may need lower-level calls. If no candidate allows it, that is a finding, not a reason to relax the constraint.
- **Rename detection is heuristic.** Git infers renames from similarity; rename vs. edit must fall back to keeping both files.
- **Line endings.** Windows notes may be CRLF and Android notes LF; the repository must not convert them, and merges must work on the bytes.
- **Case-only renames on Windows** and NFC versus NFD names between devices.
- **Repository size and APK size** with all ABIs (the M1 smoke APK was about 61 MB).
- **Provider limits:** GitHub rate limits and token scopes during tests; the real authorization model is M7.
- **Scope creep:** sync UI, account flow, export and backup, and the append rule are not M5.

Open decisions of the plan, and where they went (2026-11-22):
- Repository layout: **decided**, ADR-015 (layout 2a, bare Git directory outside the vault).
- Backend: **decided**, ADR-014 (git2dart).
- The conflict-copy design: **decided**, ADR-018:
  - names beside the original;
  - an immutable identity record, objects, and resolution events;
  - delete vs. edit keeps the edited version at its path;
  - discarded versions are recovered from conflict objects.
- `.git` inside a vault: **decided**. Nothing Git-related is in a vault, and a vault whose root holds a `.git` is refused (ADR-015, sections 1 and 7).
- Whether an incoming remote rename offers to update local links: **deferred to M8** (owner, 2026-11-28). In M6 it creates no offer, and sync never rewrites links (M6, decision 3; doc 18).
- Commit author identity and message format for app-made commits: **decided** (owner, 2026-11-28): `Plumo <sync@plumo.invalid>` and fixed messages (M6, decision 2). The default branch: **M7** (ADR-017, section 5; slice 4 found that the first branch pushed into an empty repository becomes GitHub's default).
- The first download into an empty folder: **always through Plumo's storage** (M5 constraint 4; ADR-015, section 4). The exact first-download flow is M6's.
- `.gitignore` or `.gitattributes` content: **none written by default.** Plumo pins what it needs in the repository's own configuration (ADR-014, section 5). Revisit only if M6 finds a need.

Out of scope for M5: sync UI and status in the app, account connection and OAuth (M7), repository creation through the GitHub API, the concurrent-append rule, export and backup, automatic sync.

Estimate: 2–4 weeks (was 1–3; the layout comparison, working-tree ownership, and recovery criteria were added).

## M6 — Sync and conflict handling with manual sync

**Goal:** safe, recoverable Git synchronization of a vault with a remote, with conflicts handled as `docs/16-conflict-resolution.md` specifies, without full account automation (M7).

Status: **built on the `m6-sync` branch (2026-11-29); awaiting the owner's review.** Slices 0 to 12 are done, and every acceptance item is covered (see "Acceptance as validated" below). Nothing is pushed or fast-forwarded into `master` until the owner has reviewed the milestone. Plan structure approved by the owner on 2026-11-28; scope revised at the end of M5 (2026-11-22).

**Prerequisites** (all met, 2026-11-28):
- **M5 complete,** with ADR-014, ADR-015, and ADR-018 accepted.
- **The metadata milestone,** in the owner's order: after M5, before the data-root milestone (2026-11-22).
- **The data-root milestone (ADR-016) complete** (owner, 2026-11-22). The sync subsystem registers its own area in the app data root, with prepare and validate through its provider abstraction, and never writes persistent provider data under the old storage arrangement.

**Decided inputs:**
- ADR-006: merge engine;
- ADR-013: journals;
- ADR-014: git2dart, ports, worker isolate, pinned configuration, error classification, TLS;
- ADR-015: layout, identity, relink, durability;
- ADR-016: sync area;
- ADR-018: conflict data;
- `docs/16-conflict-resolution.md`: the canonical requirements;
- `docs/18-sync-record-and-recovery.md`: the sync record.

**Owner's decisions for M6 (2026-11-28):**
1. **No user-facing Enable sync, and no local-only Git history, in M6.** The sync UI appears only for a vault that already has a binding. In M6 only test fixtures and integration harnesses create bindings. User setup (connecting an account and a remote, then enabling sync) is M7's.
2. **Commit identity:** `Plumo <sync@plumo.invalid>` as both author and committer of every commit Plumo makes. Messages have fixed formats and carry no user or device identifier:
   - `Plumo: enable sync` for the first commit of a vault;
   - `Plumo: sync` for this device's own changes, and for a sync step's result;
   - `Plumo: resolve conflict <first 12 hex of the conflict ID>` for a resolution.

   Git's own commit timestamps are written as libgit2 writes them, from the device clock. Nothing in M6 reads them for a decision; the later append rule may use them only as an ordering hint (doc 16, "Ordering policy for concurrent appends").
3. **Incoming remote renames create no link-update offer in M6;** whether they should is deferred to M8. Sync never rewrites links by itself: remote changes are applied as their Markdown bytes, unchanged, and the index is updated from the applied files. Pending offers are recounted and reported as doc 18 says.
4. **The three-way merge is a pure-Dart, line-based diff3** in the merge engine (ADR-006), with no package and no Git dependency.
   - `git merge-file` is a **test reference** for host-only tests, not a compatibility requirement: where the two differ, doc 16 and these rules decide, and the difference is written down in the test.
   - Bytes are exact: lines are split after each LF and keep their terminators (CRLF, LF, a missing final newline), and a byte-order mark is part of the first line. Nothing is normalized.
   - **Front matter is never parsed and re-serialized for a merge.** It merges as text like any other line. The merged result is then checked under ADR-019 (doc 16, "Front matter"), and an invalid result becomes a conflict.
5. **Adjacent changes:** two change hunks conflict when they overlap, or when they touch directly with no unchanged base line between them. Hunks separated by at least one unchanged base line merge.

**Clarifications (owner, 2026-11-28):**
- **Cancellation, transport timeouts, and deadlines** are three separate things (ADR-014, section 4). M5 established that a running libgit2 call generally cannot be interrupted.
  - **Cancellation of fetch** goes through libgit2's transfer-progress callback, which git2dart exposes: the callback throws, git2dart returns libgit2's error value, and libgit2 stops at that callback (found in slice 2, 2026-11-28). Slice 2 tests this separately from the timeouts, on a local remote large enough to report progress: a cancelled fetch leaves the vault branch and remote-tracking refs unchanged, and a retry completes. Phases that make no callback cannot be cancelled; slice 2 measures and documents which they are.
  - **Push cannot be cancelled once it starts** (owner, 2026-11-28). git2dart does not wire libgit2's push-transfer callback, and M6 adds no raw push binding or hand-built callback structure for it. A push can be cancelled only before the native operation starts; from then on Cancel is disabled, and the UI says that the upload cannot be stopped. Sideband progress is never used for cancellation.
  - **Uncertain push outcomes** (owner, 2026-11-28). Once a push has started, a transport failure can leave unknown whether the remote took the update. The adapter reports that outcome as uncertain, never as failed. The binding records the push as uncertain, with the expected old tip and the intended commit, before anything else happens, and the next attempt fetches first:
    - the remote tip equals the intended commit: the push succeeded, and `lastPushed` is updated;
    - the remote tip is still the expected old tip: the push is retried;
    - anything else: a new sync step reconciles normally (doc 18, "Publishing").

    An uncertain push is never retried blindly.
  - **Transport timeouts:** slice 2 configures finite, nonzero timeouts for connection establishment and for server reads and writes, and tests that a remote that stops answering fails within them, on Windows, Linux, and Android. They are set once, process-wide, through libgit2's global options (`git_libgit2_opts`, the third direct libgit2 call, ADR-014, section 3): fixed values for the whole library, never per repository or per operation.
    - They bound waiting on the network only. They are not an overall deadline for an operation, and they do not guarantee that every running native operation is interrupted.
    - **The TLS handshake is measured explicitly** on both platforms against a server that stalls it. Whether these timeouts cover it is recorded from that test, never assumed.
    - **Credential callbacks never block** on the UI or on unbounded application work, because no transport timeout bounds them. They return credentials already held, or none (M6 ships no provider that holds a secret; M7's provider follows the same rule).
  - **No overall operation deadline** is promised in M6. One is added only where the implementation can enforce it.
  - Other operations are cancelled only between commands: staging in batches, never inside a status, commit, or ref update.
  - The UI says when a cancel takes effect only at the next step, and never reports a cancelled operation as done.
- **Ubuntu CI.** Slice 1 proves that libgit2 actually **loads and runs** in `flutter test` on the Ubuntu job: a test opens a repository through the adapter and checks libgit2's reported version (1.9.7), and the job's log shows that test ran, not skipped. Shipped Linux binaries alone are not proof. If it cannot load there, the Git adapter's tests become Windows-only only with the owner's approval.
- **Convergence** is defined by vault content and conflict state, never by commit hashes. Two devices have converged when, with no edits in between, both have synced and:
  - every synced path (Markdown notes and `.plumo/`) exists on both with byte-identical content;
  - their conflict state is the same: the same identity records, objects, and resolution events, so the same conflicts are unresolved and resolved.

  Commit IDs, commit order, and how many commits each device made may differ. Files that are not synced (attachments, until M10) are not part of the comparison.
- **The sync area and the data root.** The sync subsystem adds a seventh, durable area, `sync`, to both area layouts: the data root on Windows, and Android's support directory (the legacy layout). It is a new folder; **no existing Android path changes.** A data-root move copies and verifies it like every durable area. The one-time migration from the Roaming folder maps `sync` to itself; no installation has sync data there.
- **The spike is a reference, not production code.** Plumo's sync code is written for Plumo, to its layers and conventions, using the spike's findings. The spike's tests are the checklist of behaviors to cover, rewritten against Plumo's code. Its git_dart adapters, benchmarks, and probes stay in `spikes/git_backend/`. Tests that need command-line Git stay host-only.

**Found in slice 2 (2026-11-28):**
- **Windows ignored the transport timeouts.** git2dart_binaries' libgit2 uses WinHTTP on Windows, and upstream 1.9.7 sets WinHTTP's resolve, send, and receive timeouts to infinite. **Decided by the owner:** Plumo ships its own build of the same libgit2 with a narrow patch that passes the configured timeouts to WinHTTP (`native/libgit2-windows/`, ADR-014, section 8). Windows sync does not ship without it.
- **Android debug builds interrupt libgit2's sockets.** The Dart VM's sampling profiler makes every socket call fail with EINTR. **Decided by the owner:** on-device network tests run through `flutter drive --debug --no-enable-dart-profiling` (`tools/run_network_integration_tests.sh`); release builds are validated separately; no workaround in the app (doc 10, "Git network tests on a device").
- **Measured**, with both timeouts at 3 s, through the worker isolate (`PLUMO_TIMEOUT` lines of the transport tests). Windows: `flutter test` and the desktop app (debug), with the patched DLL. Android: API 37 x86_64 emulator, debug, profiler off.

  | Case | Windows, unpatched | Windows, patched | Android |
  |---|---|---|---|
  | Unreachable address (connect) | 21.1 s | 3.9 s | 3.0 s |
  | Server accepts, never answers | over 6 min | 3.9–4.0 s | 3.0 s |
  | Response starts, then stops | not measured | 3.9 s | 3.0 s |
  | Stalled TLS handshake | about 13 min | 3.9 s | 3.0 s |
  | Name that does not resolve (`.invalid`) | not measured | 3.7–3.9 s, the resolve timeout | 0.1 s, offline |
  | Upload the server stops reading (24 MB push) | not measured | 9.4–13.8 s, packing included | 7.3 s, packing included |
  | Self-signed certificate | not measured | 0.1–0.2 s, refused | 0.05 s, refused |

  - A true DNS stall (a resolver that never answers) was not reproduced. On this Windows machine, resolving `.invalid` itself ends at the resolve timeout, which shows that the resolve timeout is applied.
  - A timeout bounds each wait, not the operation: a transfer that keeps making slow progress is not cut off.
  - Linux runs the same unit tests in CI; its numbers are not yet measured (the branch is not pushed).

**Found in slice 3 (2026-11-28):**
- **A binding names the vault by its registry ID, not by its folder.** The registry already records each vault's folder, so a moved or relinked vault changes the registry, and the sync code holds no raw path (CLAUDE.md, "Important architecture cautions"). This is how ADR-015, section 6's "attached folder" is kept. A binding holds its ID, the registry vault, the stable vault ID, the remote URL, the first revision, `lastPushed`, and an uncertain push; the target `vaults/<vaultId>` follows from the stable ID.
- **Layout of the sync area:** `<sync>/<bindingId>.binding.json` beside `<sync>/<bindingId>.git`, the same folder name `sync` in both area layouts. The area is registered first, so a move stops sync's work before the indexes.
- **Validation reads only, on a short-lived isolate:** every binding must read, and its Git directory must open as a bare repository on its target with its recorded revisions. A missing Git directory is invalid, never "no sync data".

**Found in slice 4 (2026-11-28):**
- **What is synced:** anything under `.plumo/`, and Markdown notes (`.md`, any case) outside dot folders, with names Plumo can address. Everything else stays in the vault, untouched, and shows as a change that is never staged.
- **First upload:** refused when the remote already holds the vault's target; that is the reconnect flow (slice 11). The identity is written only after the remote has been checked, so a refused upload changes nothing in the vault. A bind that is refused before its binding is saved removes the Git directory it made, which holds nothing of the vault's.
- **First download:** the remote's `.plumo/vault.json` must carry the expected vault ID, or nothing is written. The folder must be empty, or hold only some of the remote's files byte for byte, which completes an interrupted download. `.plumo/` is written before the notes, in one exclusive storage step.
- The binding's first revision is the first revision of this device's history: the upload's, or the downloaded one.

**Found in slice 5 (2026-11-28):**
- **Readiness before any provider call:** the binding's registry vault must be registered, its folder present, carrying the binding's ID, and no other registered folder may carry that ID. Each failure is its own state (folder missing, not the synced vault, duplicated), and none reads anything as deleted.
- **Relink** points a binding at another registered vault, the moved or re-added folder: it must carry the binding's ID, be bound by no other binding, and not be duplicated. The preview lists synced paths added, changed, and missing against the binding's revision; more than half of the tracked notes missing needs explicit confirmation. Confirming is one atomic write of the binding.
- **The mass-deletion guard** counts Markdown notes only, never `.plumo/`; one note of one is more than half.
- **Make an independent copy** rewrites only that folder's `.plumo/vault.json`, with a new ID and every other field kept; a bound folder is relinked, never made independent.
- **History checks:** a history that does not open or cannot be read is corrupt; a recorded revision that is missing or not an ancestor of the target means the history was reset or replaced. A corrupt Git directory is renamed `<bindingId>.git.corrupt-<UTC time>`, never deleted, and the binding records that name, so the sync area stays valid until recovery (slice 11) gives it a new history. Setting aside again after a crash finds the same copy.

**Found in slice 6 (2026-11-28):**
- **This device's changes are recorded in one exclusive storage step,** after the journal check, so a half-applied link update is never recorded. The mass-deletion guard applies to them as to incoming deletions.
- **The result of a step:** when this device made no revision since the base, the result is the remote's own revision (a fast-forward, no new commit); otherwise a revision with both parents, built from the bytes on disk.
- **Before the record:** a note changed on both sides, or two histories without a common base, stop the step and change nothing, until the merge engine (slice 7), conflict data (slice 8), and reconnect (slice 11).
- **Publishing:** a refused push starts a new step from the remote, up to three times in one sync. An uncertain push is settled right after the next fetch, as the owner decided.
- **Open notes:** the step tells Plumo which files it wrote or restored, and each open note among them looks at its file again (`NoteService.checkOpenNotes`): one without unsaved edits reloads; one with unsaved edits keeps them and waits for the user's choice until slice 7 merges it.
- **Records in the data root:** `<bindingId>.record/` beside the binding; the sync area's validation reads each one, and an unreadable record blocks a move instead of being left behind.
- **Deviation:** recovery runs before every step and on demand, but nothing calls it at app start yet, because nothing in the app runs sync until its composition in slice 11; the hooks are wired to the real link-update journals, offers, and open notes there too. The tests drive them through fakes.

**Found in slice 7 (2026-11-28):**
- **The engine** finds each side's hunks with Myers' diff and joins hunks that overlap or touch into regions. A region one side changed takes that side's lines; one both sides changed to the same lines takes them once; any other region conflicts. Two additions at the same place conflict (the append rule is M8), and so does an identical change with more beside it on one side: conservative, under decision 5.
- **Bounded:** past 4,000 edit steps between two versions, they count as entirely different, which can only give a conflict, never a wrong merge. A 6,000-line rewrite on both sides stays within seconds.
- **`git merge-file`:** on 200 random cases, every result both merge cleanly is byte-identical. Git also merges hunks that touch, which M6 refuses.
- **Front matter:** a merged result is refused only when its block is malformed, or unclosed where an input had one, and is not exactly as one side wrote it; that case is a one-sided change, taken as written (doc 16).
- **In the step,** only a note both sides modified at the same path is merged, from its base, local, and remote versions in history. The same change on both sides needs no write. Every other change on both sides, and a merge that needs the user, still stops the step before its record, until conflict data (slice 8).
- **Open notes:** `NoteService.checkOpenNotes` takes a merge, and the composition passes `mergeUnsavedWithSync`, the same engine with the note's last known file as the base. A clean merge becomes the note's text, still unsaved, and autosave writes it. Without a result, the note waits for the existing keep-mine or load-from-disk choice until the resolution views (slice 10).

**Found in slice 8 (2026-11-28):**
- **Every change on both sides is now handled** in the step: merged, the same on both sides, a certain rename with an edit (both apply at the new name), or one of ADR-018's conflicts (both modified, add vs. add, delete vs. edit either way, an uncertain rename vs. an edit, rename vs. rename). Only combinations outside ADR-018's cases still stop the step, such as a rename onto a path the other side added.
- **Both renamed to the same name with different content** merges there from the base, or is a both-modified conflict at that name.
- **The files of a conflict are planned writes of the record** in ADR-018's order: objects, the identity record, the copy, then the placed version, with a renamed-away destination removed. A kill at any of them recovers to exactly one record and one copy.
- **A copy name already taken** by another file blocks the step before any write (owner, 2026-11-28; this replaces the slice 8 behavior, which left versions as objects that no record named). Nothing is written to the vault. A blocked sync record keeps the base, both versions, and the occupying file, lists the copy path as blocked, and is reported by every later sync and by recovery as "the conflict copy could not be created". Retrying once the name is free records the conflict as usual.
- **A receiving device** takes the other device's files as they are when an incoming record holds its own version. With one remote this arrives as a fast-forward in practice, so the rule is a safeguard.
- **Not covered yet:** copies of copies, more than two devices diverging at once, receiving devices in separate processes, and Windows path lengths (ADR-018, "Validation"); slice 12 takes up what can be tested before release.

**Found in slice 9 (2026-11-28):**
- **The index keeps the set of copies** from the identity records in `.plumo/conflicts/` (schema 4, so existing indexes rebuild). It reads them again on every change under that folder, and on each reconciliation and rebuild. Since a receiving device writes a record before its copy, the copy is marked before it is offered.
- **A copy stays indexed for search** and is left out of everything a link or a suggestion draws from: the note list (`[[` suggestions and quick open), candidates (link resolution), and link sources (backlinks, and the offers counted from them). The folder walk that stands in for the index, and that the link updater's scanner uses, leaves copies out too. Search marks a copy and puts it after the other notes.
- **Only a record makes a copy:** a file named like one without a record is an ordinary note, and becomes a copy when its record arrives.
- **Renaming, moving, and deleting** a file of an unresolved conflict, or a folder holding one, is refused with "Resolve the conflict first." through `NoteService.relocationGuard`. Deleting is offered as a resolution instead (slice 10).
- **Left to slice 10:** marking copies and conflicted notes in the tree, tabs, and search results. Wiring the guard into the app is slice 11's composition.

**Found in slice 10 (2026-11-28):**
- **Labels decided by the owner:** origin only on the detecting device, from its merge input, kept in its device-local sync report; "Version 1" and "Version 2" by hash everywhere else, and on the detecting device once a later report has replaced that one. No reflog, no provenance tracking, nothing new in synchronized data (ADR-018, section 2).
- **Resolving** runs under a record of kind resolution: this device's own changes first, then the objects of what it removes or overwrites, the event, and the file changes, as one revision with one parent, published by the next sync. The event's bytes are fixed in the record, so a re-run reuses them.
- **Two devices resolving one conflict differently:** the device that placed the other choice would otherwise see a one-sided change. Instead, every file the two events leave differently is recorded as a new conflict (ADR-018, section 7).
- **The views** (`conflict_views.dart`): the conflicts list with its reasons; the resolution view with both versions, no version preselected, and every choice (keep either, a merged result that starts empty or from a version, keep both under a name, keep the edit, accept the deletion after a confirmation); recently resolved (90 days, uncertain dates flagged) and all resolved, with restore as a new note or over the note after a confirmation; the badge and the banner. Widget tests cover them through a controller.
- **Left to slice 11's composition:** showing the badges in the tree, tabs, and search, the banner in the editor, and the views in the workspace, for bound vaults.

**Found in slice 11 (2026-11-29):**
- **Composition:** `SyncServices` attaches a `VaultSync` to each opened vault that has a binding. It shares the vault's one serialized storage with its notes, and queues startup recovery before anything else of the vault's sync. `NoteSyncHooks` connects the step to the vault's link-update journals, relocation offers, and open notes. Any journal of the vault blocks sync, and a store that cannot be read blocks too. A data-root move stops sync first.
- **Cancel** stops a step before or during its fetch. Once the native push starts, Cancel is shown as unavailable with the reason, and the push runs to its own end (owner, 2026-11-25). The status tells apart offline, connection, authentication, TLS, a refused push, and disk failures. It also shows "Committed locally, not yet synced", an uncertain push that the next sync checks first, and "An interrupted sync was completed".
- **A taken copy name** blocks the step before any write (owner, 2026-11-28). The status names the file, and Retry plans again once the name is free.
- **Marks:** one app-level controller above every route holds the open vault's conflict state. The tree and tabs show an icon, search results show the labelled badge, and the editor shows the banner. Conflict data marks a vault on every device, bound or not, and its conflicted files cannot be renamed, moved, or deleted.
- **Files that stay local:** the app lists only notes, and every note name it can hold is portable. So no listed file is ever "not synced". The sync panel counts the files that stay on this device (attachments and every other non-note file).
- **Joining histories:** when both devices made the same change, integration wrote nothing and left the target where it was. Every later push was then refused. Now the target moves anyway, with nothing written to the vault: to the remote's revision when this device has nothing of its own, otherwise to a two-parent result.
- **Reconnect sync without history** (ADR-015, section 4) runs for a binding whose history was lost, replaced, or set aside.
  - Whatever history is there is set aside, never deleted. A record of the old history is dropped, because its versions are in the old history and the vault.
  - This device's files are recorded as a new history's first commit (`Plumo: enable sync`) without touching a note.
  - They are integrated with the remote's under the usual record with no base. Identical files need nothing. Differing files are `noBase` conflicts with both versions. Files on one side only are kept for now and listed.
  - Nothing is published until the user has kept or removed each listed file. The binding holds the list as `reconnectReview`, and a sync waits until it is cleared.
  - Without a binding there is no remote address, so reconnecting a vault whose app data is gone needs M7's account setup.
- **Relink and independent copies in the app** (ADR-015, sections 3 and 3a): a vault that opens without a binding is offered Relink when a binding of its vault ID has lost its own folder. The offer shows what changed and says a mass deletion plainly before anything changes. A bound vault that another folder duplicates offers to make the other folder an independent copy.

**Deliverables:**
- **Scope: Markdown notes and `.plumo/` metadata only** (owner, 2026-11-22). Other files stay local, are never committed, and are clearly shown as not synced. Attachment synchronization is a later milestone (M10), under the requirements in the M5 attachment evaluation.
- **Dependencies:** git2dart and git2dart_binaries added to Plumo at exact versions (ADR-014, section 2), the first Git dependency; the Android INTERNET permission and ABI packaging excludes; license notices.
- **Sync subsystem behind ports** (ADR-014, section 1):
  - `HistoryReader`, the sync repository port, and transport;
  - one worker isolate per binding (section 4);
  - the three isolated direct libgit2 calls, with their regression tests (section 3);
  - tests covering the spike's status, layout, merge-input, apply, recovery, and TLS behaviors, written against Plumo's code.
- **Bindings and identity** (ADR-015):
  - the stable vault ID in `.plumo/vault.json`;
  - the binding and a bare Git directory in the sync area;
  - the first upload, or the first download into an empty folder through Plumo's storage, both started only by test fixtures in M6 (decision 1);
  - a vault holding `.git` refused, nested repositories reported.
- **Safety flows** (ADR-015):
  - the identity check before every Git call;
  - Relink vault;
  - duplicate identity (copy versus move);
  - the mass-deletion guard;
  - "Sync history on this device was reset", and Reconnect sync without history;
  - Git directory corruption set aside;
  - never pruning, never forcing.
- **Manual Sync and its states** (doc 18), for bound vaults:
  - preflight, local commit, fetch, merge input, the sync record, the exclusive apply step, the merge commit, compare-and-swap, the report, and push;
  - progress and cancellation (clarifications above);
  - distinct failures: offline, connection, authentication, TLS, refused push, disk;
  - "committed locally, not yet synced".
- **Merge engine:** the backend-independent input/output contract (drafted in M5 slice 5); the diff3 of decisions 4 and 5 for non-overlapping text edits; no speculative semantic rules.
- **Conflicts** (doc 16; ADR-018):
  - conflict data (identity records, objects, resolution events) and copies;
  - exclusions in the index, link resolver, suggestions, quick open, backlinks, and link updater;
  - the "in conflict" marking;
  - blocked renames;
  - the conflicts list;
  - the resolution view with every choice;
  - "Recently resolved conflicts" and restore.
- **Plumo state:**
  - link-update journals checked at each barrier;
  - relocation offers recounted and reported; no offer from an incoming rename (decision 3);
  - open notes saved before the snapshot, and reloaded or merged after (slice 6).
- **Recovery** on start, on the worker isolate: roll forward, or roll back and block; blocked records shown, with retry and restore.

**Implementation slices** (structure approved by the owner, 2026-11-28). Each is one short-lived branch, fast-forwarded to `master` when accepted, with one or more commits each:
0. **Plan and decisions** recorded: this section, and the documents it changes (doc 16, doc 18, ADR-014).
1. **Dependency and packaging.** Exact pins; the Android release INTERNET permission and ABI excludes; the Windows DLLs; license notices, checked in the app's licenses page and registered if the plugin does not. Ends with libgit2 loading and running on the Ubuntu CI job (clarifications), and Windows and Android release builds.
2. **Git adapter behind ports.** `HistoryReader`, the sync repository port, the remote transport, and a credential-provider interface with no provider that holds a secret. The three direct libgit2 calls in one file with their regression tests: status, compare-and-swap, and the timeout options, whose set and get, ABI, and effect are tested on Windows, Linux, and Android. Pinned repository configuration and the commit identity (decision 2). Error classification and the push-update-reference check. The worker isolate with serialized commands and batched staging. Finite, nonzero transport timeouts, the measured TLS handshake, non-blocking credential callbacks, fetch cancellation, cancelling a push before it starts, and push outcomes reported as succeeded, refused, or uncertain, each tested on its own (clarifications). Ends with the status matrix, layout 2a, merge-input, interruption, and TLS tests against Plumo's adapter.
3. **Sync area, bindings, and identity.** The `sync` area in both layouts with prepare and validate through the provider (clarifications); the binding store with atomic writes; `.plumo/vault.json` with unknown fields preserved; the identity check. Ends with area tests and a data-root move that carries sync data.
4. **Bindings from fixtures.** A vault with `.git` at its root refused; nested repositories reported; staging only Markdown notes and `.plumo/`, in batches with progress; the first upload, and the first download into an empty folder through Plumo's storage. The test fixture that binds a vault to a local bare remote, on Windows and in Android app-private storage. No user entry point (decision 1).
5. **Safety flows.** Missing folder and foreign identity; Relink with its preview; duplicate identity with Make an independent copy; the mass-deletion guard; a reset or replaced history detected from the binding's first commit and `lastPushed`; a corrupt Git directory set aside. Reconnect without history is slice 11, because it needs conflict data.
6. **The sync step and record, one-sided changes.** The provider-independent runner and the record store under the sync area; preflight (identity, duplicates, records, journals, open notes saved); local commit; fetch; a plan of one-sided changes; the mass-deletion guard before the record; the exclusive apply; the result and compare-and-swap; offers recounted and the report; a basic push, with an uncertain outcome recorded in the binding and reconciled by a fetch before any retry (clarifications); recovery on start on the worker; blocked records. Until slice 7, a step that finds changes on both sides of a note stops before the record and changes nothing. Open notes without unsaved edits reload. Ends with the 12-point crash matrix, the second-crash convergence, the external-edit rollback, and the journal and offer tests.
7. **Merge engine.** The `MergeInput` and `MergeResult` contract; tiers 0–3; the diff3 of decisions 4 and 5; the ADR-019 check of merged front matter; the same result whichever side is local. Wired into the sync step, including open notes with unsaved edits. Pure Dart, so it can be built beside slices 2–6. Ends with fixture tests, and host-only tests against `git merge-file`.
8. **Conflict data and copies.** Conflict IDs, copy names with truncation, identity records and objects, placement, every ADR-018 case (delete vs. edit both ways, rename vs. edit, rename vs. rename, add vs. add) and a taken copy path; all planned as touched paths of the record, in ADR-018's write order; a receiving device holding a copy back during apply until its record is written. Ends with a kill at every write of creation. The pure formats (IDs, names, records) can be built beside slices 2–6.
9. **Exclusions and blocked renames.** The index reads `.plumo/conflicts/`; copies are excluded from the link resolver, `[[` suggestions, quick open, backlinks, the link updater, and relocation offers, and grouped after ordinary search results; renames and moves of conflicted files and their folders refused. Checked on a receiving device that did not detect the conflict.
10. **Resolution and the conflict views.** Resolution as a record of `kind: resolution`; every choice and its event and objects; the conflicts list derived from the vault's data; the resolution view with labels by origin and no preselected version; badges and the note's banner; "Recently resolved conflicts" (90 days, uncertain dates flagged), "All resolved conflicts", and restore. Ends with every choice under a kill at every write, and two devices resolving differently.
11. **Push, failures, and status; reconnect without history.** A refused push starting a new step; `lastPushed` and "committed locally, not yet synced"; the six failure kinds; progress, Cancel for fetch, and a push shown as not cancellable once it starts; the Sync action and status for bound vaults; the report, including "an interrupted sync was completed"; non-synced files marked. Reconnect sync without history (ADR-015, section 4): the remote tip adopted, differing files as no-base conflicts, files on one side only listed to keep or remove. Widget tests through fixtures.
12. **Validation and acceptance.** Two-device convergence as defined above, whichever device syncs first; every doc 16 case on both devices; the real-kill matrix on the Windows release build; the full integration step on the ARM64 release build under the emulator's translation; real kills on Android where possible; the acceptance record with the limitations below.

**Acceptance:**
- **Two devices converge,** as defined in the clarifications, after sequential edits; non-overlapping concurrent changes merge; the vault content and conflict state are identical whichever device syncs first.
- **Every doc 16 conflict case** produces the specified files and data on both devices. Neither version is ever lost. One logical copy forms when both devices detect the conflict. A receiving device applies the exclusions.
- **Unrelated changes sync** while one note is in conflict.
- **Interruption leaves local notes intact:** offline, failure, a refused push, a cancelled fetch, a push cancelled before it starts, a push whose outcome is uncertain (recognized as done, retried, or reconciled after a fetch, never retried blindly), or a process kill at every sync-record point and at every write of conflict creation and resolution. A re-run converges; it duplicates nothing and loses nothing.
- **No sync starts beside an unfinished journal or record,** and offers are reported, never applied from a stale plan.
- **libgit2 loads and runs on every CI platform** that runs the adapter's tests, Ubuntu included (clarifications).
- **No transfer blocks without bound on any platform:** Windows ships the patched libgit2, and every stall case above ends near its timeout on Windows and Android (and on Linux, once measured).
- **Validated on both targets with local bare remotes:** Windows x64 release, and the ARM64 release build under the emulator's translation, including the full integration step that M5 validated only on Windows. Hosted tests are optional (below).
- **The acceptance record keeps these limitations** (owner, 2026-11-28):
  - ARM64 is validated under the x86_64 emulator's translation, not on ARM hardware; a physical arm64 device is the pre-release check (M8);
  - power loss is best effort, as doc 18 ("Durability and limits") says: real process termination is covered, power loss is not tested, and on Windows nothing beyond crash consistency is guaranteed.

**Acceptance as validated (2026-11-29), on the `m6-sync` branch, for the owner's review:**
- **Two devices converge.** `sync_convergence_test.dart` runs every doc 16 case on two fresh devices, once with each device syncing first. Both devices end with the same synced files and the same unresolved conflicts, and both orders end byte-identical. Sequential edits and merges are also covered in `sync_step_test.dart`.
- **Every doc 16 conflict case** produces its specified files and data on both devices (`sync_conflicts_test.dart`), and neither version is lost.
  - The record the other device receives is byte-identical, so one logical conflict forms.
  - A receiving device applies the exclusions (`conflict_exclusions_test.dart`) and marks the note and its copy (`workspace_conflicts_test.dart`).
- **Unrelated changes sync** while a note is in conflict: the both-modified cases in `sync_conflicts_test.dart` and `sync_convergence_test.dart`.
- **Interruption leaves local notes intact.** Each of these is tested on its own:
  - offline and failed transfers (`vault_sync_test.dart`, `sync_step_test.dart`);
  - a refused push starting a new step, up to three rounds;
  - a cancelled fetch, and Cancel unavailable once the push starts (`vault_sync_test.dart`, `sync_bar_test.dart`);
  - a push cancelled before it starts (`git_transport_test.dart`);
  - an uncertain push, recorded and settled by a fetch, never resent blindly;
  - a crash at every record point and at every write of conflict creation and resolution, in process (`sync_step_test.dart`, `sync_conflicts_test.dart`, `sync_resolution_test.dart`);
  - **real kills** (SIGKILL, and TerminateProcess on Windows) of a release build at every point of a sync step that writes conflict data, a merge, an addition, and a deletion, and at every point of a resolution (`integration_test/sync_kill_harness.dart`, doc 10). On the Windows x64 release build, 26 of 26 points pass (16 in the sync step, 10 in the resolution). On the ARM64 release build under the emulator's translation (ABI `android_arm64`), the same 26 of 26 pass.
  - After each kill, recovery and the next syncs converge, and nothing is lost, duplicated, or left behind.
- **No sync starts beside an unfinished journal or record,** and offers are reported, never applied from a stale plan: the journal and offer tests in `sync_step_test.dart`, and `note_sync_hooks_test.dart` over the real journals, offers, and open notes.
- **libgit2 loads and runs on every CI platform,** Ubuntu included: **not yet shown on CI** (owner, 2026-11-29). CI runs on pushes to `master` and on pull requests, and `m6-sync` has not been pushed. The Ubuntu step ("Prove libgit2 loads and runs on Linux") fails unless the probe prints `PLUMO_LIBGIT2_PROBE linux libgit2 1.9.7, bare repository: true`. It is checked on the first push of `master` after the fast-forward. Windows (host tests and the app) and Android (the probe in the integration suite) load it locally.
- **No transfer blocks without bound:** on Android, every stall case ends near its timeout (`integration_test_network/git_transport_test.dart`, slice 2). **On Windows, the patched libgit2 is deferred to M7 as a hard prerequisite for hosted sync** (owner, 2026-11-29; ADR-014, section 8). M6 reaches no hosted remote: `SyncServices` refuses every binding whose remote is not a repository on this device (`isRemoteOnThisDevice`, tested in `sync_services_test.dart`). Local remotes use no network transport.
- **TLS roots as ADR-014 says:** Android uses the CA bundle shipped in git2dart_binaries, now applied by the app (148 roots). A public HTTPS remote is trusted with it, and refused without it. Windows uses the operating system's store (`integration_test_network/tls_roots_test.dart`, run on both).
- **A blocked copy name** (owner, 2026-11-28) is device-local: its record is in the sync area, never in the vault or the remote. It survives a restart, and the step plans again once the name is freed (`sync_conflicts_test.dart`).
- **Validated on both targets with local bare remotes:** Windows x64 release, and the ARM64 release build under the emulator's translation. The kill harness's runs include the full integration step on both: apply through Plumo's storage, conflict creation, the merge commit, compare-and-swap, and push. M5 validated that step only on Windows.
- **Limitations kept** (owner, 2026-11-28):
  - ARM64 is validated under the x86_64 emulator's translation, not on ARM hardware; a physical arm64 device is the pre-release check (M8).
  - Power loss is best effort, as doc 18 ("Durability and limits") says: real process termination is covered, power loss is not tested, and on Windows nothing beyond crash consistency is guaranteed.
  - A kill during the native push itself is not among the named points: an interrupted push is the uncertain-push case, tested in process.
- **Not in M6, as planned:**
  - user setup (connecting an account and a remote, then enabling sync) is M7's;
  - reconnecting a vault whose binding is gone needs the remote address that setup provides;
  - hosted tests were optional and were not run.

**Remote and credential boundary for M6** (owner, 2026-11-22):
- **No user-facing credentials or remote configuration in M6.** There is no personal-access-token UI, no token persistence, and no manual remote URL in Plumo, not even temporarily. Connecting an account and a remote is M7's (ADR-017: GitHub device flow and repository provisioning).
- **Tests use local bare remotes:** two-device integration, merge, conflict, and recovery tests all run against them, on Windows and on Android (a bare remote in app-private storage). Only test fixtures and integration harnesses create bindings to them. The sync UI, the conflicts list, and the resolution views are exercised through those fixtures and widget tests.
- **Authentication stays behind the credential-provider interface:** the Git transport receives only a `CredentialCallback(remoteUrl) -> (user, secret)`, behind the sync provider's `credentialsFor(remote)` (ADR-014, section 1; ADR-017, section 8). Local bare remotes need none. M6 ships no provider that holds a secret; M7 adds `GitHubCredentialProvider`.
- **Hosted integration tests are optional and strictly test-only.**
  - A temporary developer token is supplied from outside: an environment variable, or a git-ignored secrets file, as in the M5 spike.
  - It is read only by test code, through a test credential provider. It is never in `lib/`, never persisted by Plumo, and never in URLs, logs, fixtures, or commits.
  - Disposable test data and TLS verification on, always.
- **Hosted tests do not block M6.** M5 already validated authenticated GitHub transport over HTTPS on both targets (slice 4). M6's acceptance rests on local bare remotes.
- **Consequence:** at the end of M6, a user cannot yet connect a remote from the app. The first user-visible remote sync arrives with M7.

Estimate: **5–8 weeks** (was 2–4). M5 turned "conflict detection and a basic resolution view" into the full ADR-018 design, the ADR-015 safety flows, and the doc 18 recovery protocol, each with its own tests. The spike's findings and tests reduce the risk, not the amount of product work.

## M7 — GitHub authorization and repository provisioning

**Goal:** remove manual Git configuration from the normal user journey. A user connects GitHub from inside Plumo, picks or creates a private repository, and syncs a vault over HTTPS, on Windows and Android, without a Git client, a personal access token, or a client secret.

Status: **built on the `m7-github` branch (2026-11-29); not accepted. Every M7 finding of the owner's manual testing is fixed, with the owner's later M7 decisions (Check now, one vault per remote on a device); see "Manual testing findings" below. The M7 workflows are covered end to end on both platforms by an automated suite over the composed app (2026-11-30). The two checks that stay manual, GitHub's real browser authorization and looking at the screens, passed on the release builds (owner, 2026-11-30); fast-forwarded to `master` and pushed (2026-11-30).** The owner reviewed it on 2026-11-29 and did not accept the milestone, for two reasons, neither of which the passing test suite covers:
1. **Android credential durability: closed (owner, 2026-11-29).** It violated the approved requirement that a rotated pair is persisted before it is handed out. Plumo's patched copy of flutter_secure_storage fixes it, with the unconfirmed-commit state the owner then asked for ("Android credential durability" below). The owner reviewed and accepted the fix: all four of its requirements are met by the implementation and tests. No further credential-storage changes are requested.
2. **Hosted validation against the real service: automated part accepted, manual part open.** The GitHub App is registered (client ID `Iv23lilTZC7cxw5yxRqI`, slug `plumonotes`, `https://github.com/apps/plumonotes`; both non-secret). The hosted automated suite passed against github.com, and the owner accepted it (2026-11-29; "Hosted validation" below). M7 stays unaccepted until the manual checklist on the Windows and Android release builds is complete.

Slices 0 to 10 are done (see "Acceptance as validated"). Plan approved by the owner (2026-11-29), its structure and all eight decisions, with the refinements below. Slices were built without per-slice approval. Nothing is pushed.

**Prerequisites:**
- **M6 complete** and fast-forwarded to `master`, with the Ubuntu libgit2 proof shown on CI after the first push (M6, "Acceptance as validated").
- **Hard prerequisite from M6** (owner, 2026-11-29): no hosted sync on Windows before Plumo's patched libgit2 (ADR-014, section 8) is validated against the hosted provider. Every stall case must end near its timeout, with TLS verification on. M6 allows only remotes on this device (`isRemoteOnThisDevice` in `SyncServices`). M7 widens that rule to the provider's remotes only after the validation passes: slice 1 builds the gate, and slice 8 widens the rule through it.
- **A registered GitHub App** (ADR-017, section 3) before the hosted end-to-end validation (slice 10). Registering it is the owner's action. Slices 1 to 9 do not need it: they run against a fake GitHub server and, for Git over HTTPS, a test-only token (decision 7).

**Decided inputs:**
- ADR-017: device flow, installation versus authorization, permissions, Git over HTTPS with the user token, default branch, tokens and storage, disconnect/revoke/uninstall, layering, the section 9 validations;
- ADR-014: git2dart, the worker isolate, TLS (section 7), the patched Windows DLL (section 8);
- ADR-015: one repository per vault, identity, relink, a branch per vault named `vaults/<vaultId>`;
- ADR-016: the sync area; credentials never in the data root;
- doc 18 and M6's sync step, record, recovery, and uncertain-push rules, unchanged.

**Owner's refinements (2026-11-29),** recorded in ADR-017 ("Owner decisions for M7"):
- Repositories are created with `private: true` sent explicitly, and the binding persists the repository's immutable numeric GitHub ID. Permissions are not broadened for organization creation without validating the minimum required set.
- Windows Credential Manager with `CRED_PERSIST_LOCAL_MACHINE`, the 2,560-byte blob limit accounted for, the complete token pair in one entry, and no file or plaintext fallback.
- Accounts are identified by the immutable numeric GitHub user ID.
- The device flow requests `offline_access`. No client secret or private key in the app. Refresh is serialized, a rotated pair is persisted together, and an interrupted rotation is Reconnect required.
- The DLL hash check looks at the binary actually loaded and gates hosted Windows sync only. It is a compatibility check, not a security boundary.
- Dedicated, disposable test credentials; no secret in Git or in logs.
- A local disconnect never claims to revoke Plumo's authorization on GitHub.
- A project-owned organization owns the GitHub App.

**Decisions (approved by the owner, 2026-11-29):**
1. **Remote layout default: one private repository per vault.** A repository is the only access boundary GitHub enforces (ADR-015, section 5), and on a new device the repository's name is what tells the user which vault it is (`.plumo/vault.json` carries no title). The data model keeps a shared remote with a branch per vault possible, but M7 has no UI for it. How a new device lists vaults on a shared remote stays open (ADR-015, "Later").
2. **Windows secure storage: Plumo's own small adapter over Credential Manager** (`CredWriteW`, `CredReadW`, `CredDeleteW`; generic credentials; `CRED_PERSIST_LOCAL_MACHINE`, so they never roam), through the existing `ffi` dependency. flutter_secure_storage_windows writes DPAPI-encrypted files into a folder the plugin chooses (since its 2.0.0; slice 4 confirms which), most likely the application support folder, where Plumo's legacy data and possibly its data root live; ADR-017 forbids that. A record (two tokens, two expiries, a generation) fits within Credential Manager's 2,560-byte limit, which is checked before every write; a larger record is refused, never split, and there is no file or plaintext fallback. **Android: flutter_secure_storage** (Keystore-backed), after the usual license and maintenance check in slice 4, with its files confirmed to be app-private and outside every vault and data-root area.
3. **One connected GitHub account per device in M7.** The record and the account reference are keyed by GitHub user ID, so more accounts can come later without a format change. Connecting another account first asks to disconnect the current one.
4. **Client ID and app slug as non-secret build configuration:** `--dart-define=PLUMO_GITHUB_CLIENT_ID=...` and `PLUMO_GITHUB_APP_SLUG=...`, read only in the composition root. A build without them shows "GitHub is not configured in this build" instead of Connect. The release build script supplies Plumo's values; a fork or test build supplies its own (ADR-017, open decision 3).
5. **The Windows gate is checked at runtime, not only at build time.** At startup the composition root hashes the `libgit2.dll` the process actually loaded (located from the loaded module) against the committed SHA-256 of Plumo's build. It is a compatibility check, not a security boundary. A mismatch or a missing hash refuses hosted remotes on that installation with a stated reason; local remotes keep working. Slice 1's validation of the patch is recorded in the acceptance; the check makes sure that what shipped is what was validated.
6. **git_dart is dropped from the ADR-017, section 9 validations.** ADR-014 did not adopt it; M7 validates git2dart only, and ADR-017 is amended to say so.
7. **Hosted test credentials stay test-only,** as in M6's boundary: a developer token from an environment variable or a git-ignored file, read only by test code, never in `lib/`, logs, URLs, fixtures, or commits. For the refresh tests against GitHub (slice 10), the harness keeps a device-flow refresh token in the same git-ignored file and writes back each rotated pair. A dedicated test GitHub account and installation, with disposable repositories.
8. **Sync stays manual** (D-10). Automatic sync is not in M7.

**Architecture:**

```text
UI: Connect GitHub, device-code screen, installation step, repository picker,
    Enable sync, account status, Disconnect
  -> SyncAccountController (view model)
    -> SyncAccounts (application): account states, connect, disconnect, enable sync
      -> SyncProvider port (ADR-017, section 8):
           connect / listRemotes / createRemote (optional) / prepare(remote) /
           credentialsFor(remote) / diagnose(failure) / disconnect
         -> GitHubProvider (adapter)
              DeviceFlow                 /login/device/code, /login/oauth/access_token
              GitHubApi                  /user, /user/installations[/{id}/repositories],
                                         POST /user/repos, POST /orgs/{org}/repos,
                                         contents of .plumo/vault.json
              GitHubCredentialProvider   serialized refresh, cross-process lock, crash marker
              HttpTransport              dart:io HttpClient, timeouts, redaction
           -> CredentialStore port -> Windows Credential Manager | Android secure storage
      -> SyncAccountStore (sync area): non-secret account references
    -> SyncServices / VaultSync / SyncStep (M6, changed only as below)
      -> RemoteTransport (git2dart worker): one Credential(user, secret) per transfer
HostedTransportGate (composition root): Windows DLL hash; hosted remotes allowed per platform
```

- **Credentials are made fresh before a transfer, then handed out at once.** M6's `CredentialProvider.credentialsFor` is synchronous and never waits (M6, clarifications), and the worker client resolves it once per transfer, on the caller's isolate, before the native call. So the provider gets an async `prepare(remote)` that the sync step awaits before its fetch and before its push. It refreshes when the access token expires within the margin (30 minutes of 8 hours, ADR-017, section 4), and `credentialsFor` then returns the held token. This replaces ADR-017, section 4, point 3 ("a fresh token per request"): within one transfer the token is fixed, and the margin keeps it valid. ADR-017 is amended.
- **A rejected token is refreshed once and the step re-run.** An authentication failure on fetch or push leads to one refresh and one new step (steps are repeatable, doc 18); a second rejection is Reconnect required. Today a push that fails on authentication is reported as uncertain. Where the adapter can prove that nothing was sent, a refused authentication becomes "not started"; otherwise it stays uncertain and the next fetch settles it, as in M6.
- **Which remotes sync reaches** (`remoteAllowed` in `SyncServices`): a repository on this device, as in M6, or `https://github.com/<owner>/<repo>.git` for a binding whose account is connected on this device, and only where the hosted gate allows this platform. Every other URL stays refused. No credential is ever in a URL (the Git adapter already refuses one).
- **The binding gains an account reference and the repository's ID** (provider, numeric GitHub user ID; numeric repository ID) in the sync area, never a secret. The login and the repository's full name are kept for display only. Existing bindings without one keep working against local remotes.
- **Account states,** per account and shown on every binding that uses it: Connected; Reconnect required (refresh token rejected, lost, or expired; a lost Android key; a pair lost by a crash during refresh); Not connected (disconnected on this device, or the data root came from another device); Not installed on this account; Repository not accessible (outside the installation, renamed, deleted); Permissions to approve; Organization requires single sign-on. Each pauses sync for its own bindings only. No account state changes local notes, local repositories, or bindings.
- **No widget performs HTTP, Git, or secure-storage calls.** Device-flow polling runs in the application layer as async I/O; Git stays on the worker.
- **Redaction:** one helper (ADR-017, section 6) for every log line, error, and `toString`, applied to the REST client and the Git adapter. Tests assert that no `gh[oupsr]_` token and no `Authorization` value appears in any failure message.

**Found in slice 1 (2026-11-29):**
- **The gate:** `checkHostedTransport()` (`loaded_libgit2.dart`) finds the `libgit2.dll` module the process loaded (`GetModuleHandleW`, `GetModuleFileNameW`), hashes it, and compares it with `plumoWindowsLibgit2Sha256`, which a test keeps equal to `native/libgit2-windows/libgit2.dll.sha256`. Other platforms are allowed without a check. Nothing user-facing changes until slice 8.
- **Flutter Driver does not run release builds,** so the release validation is an app entry point of its own, `integration_test_network/transport_release_harness.dart`, like the sync kill harness. With both timeouts at 3 s, through the worker:

  | Case | Windows x64 release, patched | Android, ARM64 release under translation |
  |---|---|---|
  | Gate | allowed (hash matches) | allowed |
  | Server accepts, never answers | 4.0 s | 3.1 s |
  | Stalled TLS handshake | 4.0 s | 3.2 s |
  | Unreachable address | 4.0 s | 3.0 s |
  | Response starts, then stops | 4.0 s | 3.1 s |
  | Name that does not resolve (`.invalid`) | 4.0 s | 0.03 s, offline |
  | Upload the server stops reading (24 MB) | 9.7 s, uncertain push | 11.2 s, uncertain push |
  | Self-signed certificate | refused as TLS | refused as TLS |
  | github.com over TLS, verification on, no credential | fetched (no such target) | fetched (no such target) |

- **Not yet validated:** an authenticated clone, fetch, and push on github.com, which needs the test credentials (decision 7; slice 10). WinHTTP's proxy behavior was not observable on this machine, which has no proxy; it is recorded as untested.

**Found in slices 2 to 9 (2026-11-29):**
- **REST client** (slice 2): `dart:io` with the platform's TLS, a timeout on connecting and on each request, and redirects never followed, so a token never reaches another host. `redactSecrets` takes tokens, `Authorization` values, secret fields of bodies, and URL user info out of every failure message, the Git adapter's included.
- **Device flow** (slice 3): the request carries `client_id` and `scope=offline_access` only. GitHub Apps do not use OAuth scopes: refresh tokens come from the app's "Expire user authorization tokens" setting. So a grant without a refresh token and both expiries is refused as an app configuration error, and nothing of it is kept; Plumo never holds a token that does not expire (ADR-017, section 1).
- **Windows credentials** (slice 4): Plumo's own adapter over Credential Manager, `CRED_PERSIST_LOCAL_MACHINE`, the 2,560-byte limit checked before every write. **Android:** flutter_secure_storage 11.2.0, pinned exactly, in its own namespace; only that adapter imports it.
- **Refresh** (slice 5): serialized in process and across processes (an OS file lock in the system's temporary folder, never the data root), the record read again under the lock, and the rotated pair persisted as one entry before it is handed out. Tested with two real processes and with a real kill between GitHub's answer and storing it.
- **The Dart AOT compiler crashed** (slice 5, found in slice 8's release build): Dart 3.14's `gen_snapshot` stopped with "linearscan.cc: unreachable code" on a switch that assigned a `final` local in each case inside `try`. The method is written with plain type tests instead, with a comment; release builds of both targets succeed.
- **RemoteAccess** (slice 6): the sync step's port for which bindings it attaches to and for each transfer's credentials. `LocalRemoteAccess` keeps M6's rule and is the default; the GitHub implementation adds `https://github.com/<owner>/<repo>.git` for a binding with a GitHub reference, only through the hosted-transport gate and a connected account. A binding holds a `HostedRemote`: provider, numeric account ID, immutable repository ID, display name.
- **Accounts** (slice 6): `accounts.json` in the sync area, validated and moved with it; never a secret. One connected account per device; connecting another disconnects the first on this device.
- **Set up** (slices 7 and 8): "Sync with GitHub" on a vault without a binding. The plan follows from the vault and the repository and is shown before anything runs: upload to a repository with no vault; reconnect without history when it holds this vault's ID; download another vault into an empty vault; refused otherwise, as is a public repository or one holding two vaults. A new device downloads into a new, empty vault the user created.
- **Refusals** (slice 9): after a fetch is refused even with fresh credentials, the repository is looked up through the REST API by its ID. A renamed or transferred repository is offered as "Use the new address" and followed only after the user agreed; a 404 means removed from Plumo's access, uninstalled, or deleted; a 403 means permissions to approve or single sign-on.
- **A push refused on authentication stays uncertain** (slice 9; a deviation from the plan's "not started where provable"): nothing in libgit2's report proves that no pack was sent, so M6's rule applies, and the next sync fetches first and settles it.

**Implementation slices** (one short-lived branch each, fast-forwarded when its checks pass):
0. **Plan and decisions recorded:** this section; ADR-017 amended (decision 6, the credential timing above, decision 4, the layout default); ADR-015, section 5 records the default; ADR-014, section 8 records the runtime gate. The 21 GitHub sources of ADR-017 are read again, and any change is recorded there.
1. **The hosted-transport gate (hard prerequisite).**
   - Windows: the patched DLL in the Windows x64 release build, its hash checked at build and at runtime (decision 5); M6's stall matrix (connect, silent server, partial response, stalled TLS handshake, unresolvable name, stalled upload) re-run on the release build, each case ending near its timeout; clone, fetch, and push against github.com over TLS with a test token, verification on; WinHTTP's proxy behavior (system proxy settings) observed and written down.
   - Android, on the ARM64 release build under translation: the shipped CA bundle trusts github.com's chain, and a self-signed server is refused; the stall matrix re-checked in release.
   - `HostedTransportGate` built and unit-tested. Nothing user-facing changes yet.
2. **HTTP client and GitHub REST adapter.** `dart:io` `HttpClient` with connection and idle timeouts, TLS verification never off; the redaction helper; error mapping for 401, 403 with `X-Accepted-GitHub-Permissions`, single-sign-on 403s, 404 and 301 for repositories, 422 for a taken name, and rate limits (403 or 429, with `Retry-After` or reset headers). A fake GitHub server (`HttpServer` on localhost) for tests. On Android the REST client uses Dart's trust store, not libgit2's bundle: both are checked against github.com, so a difference shows as a TLS state, not a generic failure.
3. **Device flow.** The device-code request with `client_id` and `scope=offline_access`; a token response without a refresh token and both expiries refused as an app configuration error, nothing stored. A provider-free state machine (requested, showing the code, polling, slowed down, approved, denied, expired, failed) with injected time; the exact verification-URI check; `interval` and `slow_down` honored; every documented error code, and an unknown one; Cancel; a new code for every attempt; `GET /user` and the confirmation. Tested against the fake server under fake time.
4. **Credential store.** The `CredentialStore` port; one record per account in one entry; the two-slot write with a pointer where the platform write is not atomic; the refresh-started marker. The Windows adapter (decision 2) and the Android adapter. Contract tests on a fake; the real adapters tested on Windows and Android through restart and app update. A lost Android key and a corrupt entry become Reconnect required, never a crash.
5. **GitHubCredentialProvider.** `prepare` and `credentialsFor`; refresh serialized in process (one in-flight future) and across processes (a per-account OS lock outside the data root, reusing the data-root lock primitive, then re-reading the generation); persistence before any new token is handed out; recovery from the crash marker; `bad_refresh_token` with and without a marker; refresh-token expiry. Tests: concurrent callers make one request; two processes make one request; a kill between the refresh response and persistence (in process, and a real kill on Windows) ends in Reconnect required with no data change.
6. **Accounts and Connect.** `SyncAccountStore` in the sync area, validated and moved with it like bindings; the binding's account reference; the account states; Connect GitHub with ADR-017's safeguards (the code only after Connect is pressed, the rule on the screen, the URI as text and opened in the system browser, the countdown, Cancel, the login confirmation); the installation step (open `github.com/apps/<slug>/installations/new`, then read the installations again on resume or on "I've installed it"); Disconnect on this device, whose confirmation says that Plumo's access on GitHub stays until it is revoked there, with the links to revoke on GitHub and to manage repository access. Widget tests through a fake provider.
7. **Repositories.** The picker from `/user/installations` and their repositories, never `/user/repos`. Creating a private (`private: true`, always sent), empty repository for the user or an organization, its numeric ID persisted: a name suggested from the vault title; a taken name; a policy refusal, never falling back to public; a check that the new repository is in the installation, with the installation link when it is not. Plumo's first push is `vaults/<vaultId>`, and `default_branch` is checked afterwards. Against the fake server; the hosted checks are slice 10's.
8. **Enable sync, the first user entry point.**
   - On a vault: Enable sync, choose or create a repository, and the first upload (M6's `SyncEnabler`, now with credentials).
   - On a new device: pick a repository, read its `.plumo/vault.json` through the REST API to show what it holds, choose a new empty vault, and the first download.
   - A vault whose binding is gone (app data lost; M6, "Not in M6"): pick its repository, and M6's reconnect without history runs.
   - `remoteAllowed` widened through the gate. The sync bar and panel show the account state.
9. **Hosted failures and recovery in the step.** `prepare` before fetch and push; one refresh and a re-run after an authentication failure; "not started" for a provably unsent push; Git 403s diagnosed through the REST API; a repository renamed (Plumo asks, never follows silently), deleted, or no longer accessible; uninstall and revoke shown as their states; rate limits waited out until their reset. Each failure leaves local notes, the record, and the binding as M6 requires, and the next sync converges.
10. **Validation and acceptance,** with the registered GitHub App, on the Windows x64 release build and the ARM64 release build under translation: every item of ADR-017, section 9 (git2dart only); two devices converging through a github.com repository, whichever syncs first, with a conflict on the way; a token expiring mid-session; revoke and uninstall seen and recovered from; a real kill during refresh; logs and failure messages scanned for tokens; the acceptance record with its limitations.

**Acceptance:**
- **On both platforms, a user can connect GitHub, create or pick a private repository, enable sync on a vault, download it on a second device, and sync both ways,** through the device flow and the installation step, without a Git client, a personal access token, or a client secret.
- **The device flow keeps ADR-017's safeguards:** only codes Plumo started, the exact verification URI, a countdown and Cancel, and the login confirmed before any repository is linked.
- **Credentials:** tokens only in platform secure storage, never in the vault, `.plumo/`, the data root, Git config, URLs, logs, errors, or the UI. One refresh at a time across callers and processes. A crash or kill during refresh leads to Reconnect required, with no change to notes, repositories, or bindings. Reconnecting as the same GitHub user resumes sync without re-linking.
- **Disconnect, revoke, and uninstall** are distinct and named, each leads to its own state, and none touches local data.
- **Provisioning:** a created repository is private and empty, needs no Administration permission, appears in an "Only select repositories" installation, and has `vaults/<vaultId>` as its default branch. An organization's refusal is explained, never worked around.
- **Hosted failures recover:** offline, timeouts, a TLS refusal, an expired or revoked token, a repository that left the installation, rate limits, and an uncertain push each leave local notes intact, and the next sync converges.
- **Windows hosted sync runs only with the validated DLL:** the stall matrix ends near its timeouts on the release build, TLS verification is on, and the runtime hash check refuses hosted remotes when the DLL is not Plumo's build.
- **Android TLS:** in release builds, the shipped CA bundle trusts github.com and refuses an untrusted certificate. Verification is never disabled anywhere.
- **No secret or token is embedded or logged:** no client secret exists; the client ID and app slug are the only GitHub values in the build; redaction tests cover the REST client and the Git adapter.
- **The acceptance record keeps the limitations:** ARM64 under translation (a physical device in M8); Android trusts only the bundled roots (user and enterprise roots later, ADR-014, section 7); proxies as observed in slice 1; manual sync only.

**Acceptance added after the owner's manual testing (2026-11-29).** The guiding principle: a user installs Plumo, imports an existing vault, edits it, and syncs it without having to understand Git, branches, repository bindings, or installation permissions.
- **Import:** on an empty installation of either platform, "Get a vault from GitHub" is offered at once; it lists vaults by name, creates a new vault under a name the user confirms (a name used here is refused explicitly, with a free one offered), and downloads into it. Nothing is ever downloaded into a vault or folder that holds a file.
- **Setup:** "Sync with GitHub" is one guided journey: Connect, then Give Plumo access if needed (continuing by itself once GitHub confirms), a new private repository by default with its name checked as typed and GitHub's refusal shown at the field, the plan in plain words, and a clear end. Success is reported only after the first push is confirmed; an uncertain push is settled by a fetch.
- **One vault per remote on a device:** two vaults on one device never bind to the same remote, known by its provider and immutable repository ID. Checked on import, setup, bind, relink, and before every sync; the vault already bound is offered to open; nothing is replaced or changed. The same remote on different devices stays valid.
- **Truthful status:** edits show as not synced at once; other apps' edits at the next check (on resume, after each step, and by Check now). Check now scans local files and fetches the remote's state without pushing, merging, or changing a note. Every status says when it was true; nothing says "Up to date".
- **Renames and file trees:** a genuine rename never triggers the mass-deletion confirmation, which still guards real deletions; the Windows tree and Android's folder screens follow every change, sync's included.
- **Provider independence:** sync defines the discovery and setup contracts; GitHub implements listing, creation, authentication, and access; nothing in `lib/features/sync` imports GitHub.

**Acceptance as validated (2026-11-29), on the `m7-github` branch, for the owner's review:**
- **Hosted validation, automated (accepted by the owner, 2026-11-29).** `test/hosted/github_hosted_test.dart` ran against github.com with the registered app and a dedicated test account (user ID 362712007), its refresh token from a device flow, kept in a file outside the repository and rotated by every run. Each check:

  | Check | Result |
  |---|---|
  | Rotation: a refresh issues a new pair, and the old refresh token is then refused | Passed |
  | `GET /user` with the user token | Passed |
  | A new private, empty repository joins the "Only select repositories" installation by itself | Passed |
  | The first push of `vaults/<id>`, user token through the credential callback | Passed |
  | The pushed branch exists and becomes the default branch, with no Administration permission | Passed, 876 ms after the push |
  | A second device fetches the pushed revision | Passed |
  | A wrong credential is refused as authentication | Passed |
  | A user-token 403 names the missing permission in `X-Accepted-GitHub-Permissions` (`repository_hooks=read`) | Passed |
  | An organization repository with Repository creation: write only | **Skipped:** no organization in the secrets file; not validated |
  | No token in any log line of the run | Passed |

  - **Found:** GitHub sets the default branch asynchronously. Read right after the first push, `default_branch` was still `main`, and the pushed branch a few seconds later. The test polls, bounded at 60 seconds, and fails with diagnostics on timeout. ADR-017, section 5 holds; Plumo never relies on the default branch for sync.
  - The runs left three disposable repositories, `plumonotestest/plumo-m7-test-*`, which Plumo cannot delete.
- **Hosted validation, manual: open, reduced (owner, 2026-11-30).** Everything a test can drive is automated in the end-to-end suite ("End-to-end suite" below). What stays manual, on the Windows x64 and Android release builds with the registered app:
  1. GitHub's real browser authorization: the device code approved on github.com, the installation chosen there, and revoking or uninstalling there;
  2. looking at the screens: the journey from an empty installation to a synced vault, the status card, the dialogs, and their wording, in light and dark, on a phone and on the desktop.
  The organization policy refusal stays optional.
- **The flow up to GitHub** is covered against a fake GitHub on this device and local bare remotes: Connect (`device_authorization_test.dart`, `connect_github_test.dart`), accounts and Disconnect (`github_accounts_test.dart`), the REST adapter (`github_api_test.dart`), the plan (`github_vault_setup_test.dart`), and upload, download on a second device with both syncing, reconnect of a vault whose binding was lost, and a moved repository (`sync_setup_test.dart`).
- **The device flow's safeguards:** a code only after GitHub issued it for this attempt; the verification page exactly GitHub's, or the attempt stops before anything is shown; the page as text and opened in the system browser; the rule on the screen; a countdown and Cancel, after which no poll is sent and a late approval is dropped; the account confirmed before anything is kept (`device_authorization_test.dart`, `connect_github_test.dart`).
- **Credentials:**
  - only in platform secure storage, as one entry per account: Credential Manager on Windows, persisted on this machine only, with the blob limit checked; the Android store (`windows_credential_manager_test.dart`, `credential_store_test.dart`, `integration_test/secure_store_test.dart` on Windows and on the emulator);
  - survive a restart on both targets and an app update on Android, in release builds, with no delay before the process ends (`credential_restart_harness.dart`);
  - survive a SIGKILL right after each successful save, rotation, recovery, and deletion, on both targets in release builds (`credential_durability_harness.dart`, "Android credential durability" below);
  - one refresh across callers and across two real processes; a kill between GitHub's answer and storing it ends in Reconnect required, with nothing else changed (`github_credential_provider_test.dart`);
  - never in the sync area (`github_accounts_test.dart` reads the file), never in failure messages (`redaction_test.dart`, the REST and Git adapters' tests), and no client secret or private key anywhere in `lib/` (`github_boundary_test.dart`).
- **Disconnect, revoke, and uninstall:** Disconnect on this device deletes only this device's credential, calls nothing on GitHub, and says so; revoke and uninstall show as Reconnect required and as "can no longer reach" through the diagnosis (`github_accounts_test.dart`). On GitHub itself: not validated (above).
- **Provisioning:** `private: true` and `auto_init: false` sent on every creation, a repository created public refused, clone URLs on another host or with user info refused, and a created repository checked to be in the installation (`github_api_test.dart`). The default branch on GitHub: not validated (above).
- **Hosted failures recover:** a blocked remote stops the step before its fetch with the vault and the remote unchanged; a refused credential is prepared again by force and the fetch runs once more; then the refusal is diagnosed (`sync_remote_access_test.dart`, `github_accounts_test.dart`). Offline, timeouts, TLS, and uncertain pushes keep M6's tested behavior.
- **Windows hosted sync only with the validated DLL:** on the Windows x64 release build every stall case ends near its timeout, TLS is verified, github.com is reached, and the gate allows Plumo's DLL. With git2dart_binaries' own DLL put in its place, the same build's gate refuses hosted sync (`transport_release_harness.dart`, 2026-11-29).
- **Android TLS:** on the ARM64 release build under translation, the shipped CA bundle trusts github.com, a self-signed server is refused, and the REST client's own trust store reaches api.github.com (`transport_release_harness.dart`).
- **Release builds** of the app start on Windows and build for Android.

**Found in slice 10 (2026-11-29):**
- **flutter_secure_storage wrote Android's shared preferences with `apply()`,** which reaches the disk asynchronously: a process that ended right after a "successful" write lost it. The restart harness, exiting at once, found no record on every launch. This violated ADR-017's "persist the new record and confirm the write", and the owner did not accept M7 with it.

**Android credential durability** (owner, 2026-11-29; **accepted by the owner, 2026-11-29**, which closes this blocker): a narrow Plumo-owned patch of the pinned plugin, `third_party/flutter_secure_storage/` (`PLUMO.md` there; `plumo.patch` against the 11.2.0 archive). Its encryption, Keystore use, and stored format are unchanged; no new cryptography and no second format.
- Every write of stored values, and of the key and configuration metadata they depend on (the wrapped storage key, the app key, the key cipher's IV, the algorithm markers, key deletions, resets, recoveries), is a synchronous `commit()` that is checked; no `apply()` remains. Deletion is committed the same way.
- A failed commit is an error. `write` no longer deletes the stored value and retries, and `resetOnError` no longer turns a failure into `success("Data has been reset")`, which upstream did for a failed delete.
- The plugin already runs every call on its own worker `HandlerThread`, so the blocking commit stays off the UI thread.
- The backup migration (`migrateWithBackup`, off and never set by Plumo) is left as it is.
- **Validated:** `credential_durability_harness.dart` kills the release app (SIGKILL; TerminateProcess on Windows) right after each successful step: save, rotation, a refresh marker, recovery with the stored token, recovery ending in Reconnect required, and the deletion. It passes on the ARM64 release build under translation from cleared app data three times in a row, and on the Windows x64 release build. With upstream 11.2.0 it fails at its first step. `secure_store_commit_failure_test.dart` makes the app's `shared_prefs` folder read-only, so that Android's commit really fails: a save and a delete fail, with no token in the message. With upstream, the failed save was reported as success. The restart harness's two-second delay is removed, and restart and app update pass without it.
- **`commit() == false` is persistence unconfirmed, not proof that nothing was written** (owner, 2026-11-29). Android has already changed the process's in-memory preferences, and the file may or may not hold the change. So:
  - the patch reports it with a stable marker, also for a deletion made while handling another error, and never hides it behind that error;
  - `AndroidSecureStore` turns it into `SecureStoreUnconfirmed` and, for the rest of the process, refuses every read, write, and deletion through any instance;
  - the credential provider then hands out no token, not even one it read before, sends no further refresh, and deletes nothing, since the new pair may have landed;
  - a restart reloads from disk and the disk decides: a new pair that landed is used as it is; an old pair with its marker is an interrupted rotation, tried once, and refused means Reconnect required.

  Tested in the provider's unit tests (same process; after a restart with the new pair landed, or not), on the device in the same process (`secure_store_commit_failure_test.dart`, `secure_store_unconfirmed_rotation_test.dart`), and across a real restart (`credential_unconfirmed_harness.dart`).
- **The backup migration is permanently excluded:** it runs only with `migrateWithBackup` during a change of cipher algorithm; Plumo pins it off and the default algorithms, a test keeps it so, and the patch must extend to it before that ever changes (`PLUMO.md`).
- **Corruption recovery with `resetOnError`:** a stored value with corrupted ciphertext is reset to no record without a crash, and the reset is on disk after a restart; a corrupted wrapped app key resets the store's data and keys, and storing works again with a new key (`credential_corruption_harness.dart`, release, across restarts).
- **Process crashes, not power loss:** the kill tests show resilience against process termination at every step. They are not a guarantee against sudden power loss, which depends on Android's file system and the device (owner, 2026-11-29).
- **The GitHub sources were not re-read** (slice 0): docs.github.com is not reachable from the development environment.

**Manual testing findings (owner, 2026-11-29).** The owner's first manual tests on the release builds found workflow and provider-coupling problems, not only polish. The guiding principle (owner): *a user installs Plumo, imports an existing vault, edits it, and syncs it without having to understand Git, branches, repository bindings, or installation permissions.* Correctness and discoverability come before visual polish.

The owner's direction:
- authentication, remote discovery, and synchronization are separate steps;
- GitHub's OAuth, installations, and repository APIs stay inside its provider adapter, and core sync stays provider-independent;
- live local dirty-state detection now, with no misleading status deferred to later;
- a proper import of an existing remote vault, above all on an empty Android installation.

Each finding was investigated in the code and reproduced where possible. "Reproduced" means a test failed before its fix; each reproduction is now a test in the fix's commit.

| ID | Pri | Finding | Root cause | Evidence | Placement |
|---|---|---|---|---|---|
| F1 | P0 | Setting up sync on an existing vault fails after promising a download | `GitHubVaultSetup.plan` offers Download whenever the vault has no `.plumo/vault.json`, without checking that it is empty. The dialog then says the vault "is empty", and the run is refused with "This vault is not empty". The data stays safe: the refusal comes after the fetch, before any write. | Reproduced: the plan returned `SetupDownload` for a vault with notes; now `sync_setup_plan_test.dart` | M7 |
| F2 | P0 | Setup can say "Sync is set up" when nothing reached GitHub | `GitHubVaultSetup._enabled` maps every `SyncEnabled` to `SetupDone` and ignores its `push`. A first push that was refused or never started is reported as success. Only the next sync fails. | Read in the code; not reproduced, since a local remote cannot refuse a push | M7 |
| F3 | P0 | The status says "Up to date" after local edits | `SyncIdle` knows only the last outcome and whether a recorded revision is unpublished. Nothing tracks writes since the last sync, so edits stay invisible until the next manual sync. "Committed locally" is also Git vocabulary. | Read in the code (`vault_sync.dart`, `sync_status.dart`) | M7 |
| F4 | P1 | No way to import an existing remote vault | There is no entry point. The only path is to invent a new empty vault, then Sync with GitHub, then choose its repository and Download. That path is undiscoverable, above all on an empty Android installation, and the local vault does not get the remote vault's name. | The flow as built | M7 |
| F5 | P1 | Provider coupling in the setup flow | The engine is provider-independent (`github_boundary_test.dart`). The provider-neutral decision is not: upload, download, reconnect, or refuse, from "which vault IDs does this remote hold". It lives in `GitHubVaultSetup`, over GitHub REST. `setUpSync` chains Connect, the installation, the repository picker, and the setup in one UI function. Sync's own status strings name GitHub ("Reconnect GitHub to sync"). | Read in the code | M7, narrowly (below) |
| F6 | P1 | A repository-name collision seems to do nothing | GitHub's 422 is caught, and its message ("name already exists on this account") is shown. But it appears as small muted text at the top of the dialog. The name field is not marked, and the button just becomes enabled again. On Android the keyboard can push the text out of view. | Partly: `repository_picker_test.dart` shows the message is set. Not reproduced against github.com | M7 |
| F7 | P1 | Creating a note from a wiki link does not show it in the tree | The tree (`FolderTreeController`) and Android's folder screen (`VaultBrowserViewModel`) refresh only after their own actions. `followWikiLink`'s `onCreated` refreshes only the note's links. The same cause hides files that sync writes: a first download, or notes arriving from another device, until a manual refresh. An import looks failed. Neither listens to `SerializedVaultStorage.changes`. | Read in the code | M7, because sync depends on it |
| F8 | P1 | Renames ask to confirm a mass deletion | `massDeletionOf` sees only deleted paths. A rename is a deletion plus an addition, and nothing matches content. Renaming a folder that holds most notes, or a note in a vault of one or two notes, crosses "more than half". | Reproduced: `SyncNeedsConfirmation(MassDeletion(3 of 4))` after a folder rename; now `sync_rename_guard_test.dart` | M7 |
| F9 | P1 | The sync journey asks the user to understand installations and repository access | After Connect, the user must install the app on GitHub from Settings. If they don't, the picker says "Plumo is not installed on any GitHub account yet". Words such as "installation", "repository access", "sync history", and "Relink" are visible. | The flow as built | M7 for the flow and words, M8 for layout polish |
| F10 | P2 | The sync status layout | The status, its action, and its problems are spread over the sync bar, the panel, and snackbars. There is no single place that says "all synced / N notes not synced yet / can't sync: do this". | The owner's test | Words and states with F3 in M7; visual layout in M8 |
| F11 | P3 | The local reflog records the machine's Git identity | libgit2 takes the reflog signature from the user's global Git config. Commits use Plumo's identity and the reflog is never pushed, so nothing leaves the device. | The sync area on this machine | M8 |

**Not found:** with the information on hand, no failure of the first upload of an existing vault into a new, empty repository. The hosted suite passed it, and this machine's app data shows the owner's `gitvault` set up and pushed seven times. If the owner saw a failure that F1 and F2 do not explain, its exact message is needed. The earlier vault `test` is in the previous data root (`%APPDATA%`), not in the current one, and was not checked.

**As fixed (2026-11-29).** The owner approved F1, F2, F7, F8, and F5's discovery port, then F4 on it, with F3 kept as an M7 requirement. Each fix is its own commit, with its tests:

| ID | Commit | What changed | Tests |
|---|---|---|---|
| F1 | `M7: Never offer a download into a vault that holds files` | A download is planned only into a vault that holds no file at all, hidden, synced or not; otherwise refused, changing nothing. The engine's byte-for-byte completion of an interrupted download stays as the last safety and never overwrites. | `sync_setup_plan_test.dart` |
| F2 | `M7: Report sync set up only after the first push is confirmed` | `SyncEnabled.published`: the push succeeded, or an uncertain push was settled at once by a fetch (the owner's rule of 2026-11-28). Otherwise `SetupNotPublished` says what happened; the binding is kept and the next sync sends or settles it. | `sync_enabler_test.dart` ("the first push"), `sync_setup_plan_test.dart` |
| F8 | `M7: Stop counting genuine renames as mass deletions` | A deleted note counts as renamed only when its exact bytes reappear at a newly added note, matched one to one; similar content and surplus identical notes still count. Applies to local and incoming changes; Relink's preview is unchanged (ADR-015, section 3). | `sync_rename_guard_test.dart`, `sync_safety_test.dart` |
| F7 | `M7: Refresh the tree and folder screens from storage changes` | The Windows tree and Android's folder screen follow the vault storage's change stream, sync's writes included, refreshing only listings a change alters, never overlapping. | `listing_refresh_test.dart` |
| F5 | `M7: Move setup behind a provider-neutral discovery port` | Sync defines `RemoteDirectory` (locations, contents, first-transfer access) and `SyncSetup` (plan and run); GitHub implements the port as `GitHubRemoteDirectory`, and setup now passes the hosted-transport gate. Sync's words take the provider's name; no GitHub import in `lib/features/sync` (ADR-017, section 8). | `sync_setup_plan_test.dart`, `github_remote_directory_test.dart`, `github_boundary_test.dart` |
| F4 | `M7: Import a vault that exists on GitHub as a new vault` | "Get a vault from GitHub": Android's empty vault list and below its vaults; Windows' empty workspace and vault switcher. It lists vaults by name (already-synced ones shown, not offered), creates a new vault, opens it, and downloads. A name used here is refused explicitly with a free one offered, never reused or changed silently; nothing is downloaded into an existing vault or folder. | `vault_import_test.dart`, `import_vault_test.dart` |
| F3 | `M7: Show edits no sync has taken as not synced, live` | A write to a synced path shows "Changes not synced yet" at once, without Git; an exact check on the worker runs on attach, after every step, after folder deletions and moves, and when the app returns to the foreground. | `local_changes_test.dart`, `sync_bar_test.dart` |

- **Limitation of F3:** an edit made by another app while Plumo stays in the foreground shows at the next check, not at once; there is no file watcher.
**Later M7 decisions (owner, 2026-11-29),** implemented without per-fix approval:

| Item | Commit | What changed | Tests |
|---|---|---|---|
| One vault per remote | `M7: Never bind two vaults on one device to the same remote` | `remoteKeyOf`: provider and immutable repository ID (a remote on this device by its path), never name or URL. `BindingSharesRemote` in readiness stops every sync and provider call of both bindings, with nothing changed; bind, setup (`SetupAlreadyHere`), import (`ImportAlreadyHere`), and relink refuse. "Open that vault" works in both layouts (`VaultListViewModel.requestOpen`). ADR-015 records the rule. | `sync_shared_remote_test.dart` |
| Check now and times | `M7: Add Check now, and say when every status was true` | `SyncStep.check`: the same gates as a sync, then a local scan and a fetch of the target; never a push, merge, record, settled uncertain push, or vault write. `SyncTimes` (`times.json` beside the report) keeps the last sync and check across restarts. Statuses: "Synced at 10:42", "In sync, checked at 15:05", "Changes not synced yet" with when it last synced, "New changes are waiting", "Changes here and on the server"; absolute local times, never relative. | `sync_check_test.dart`, `sync_bar_test.dart` |
| F6 and F9 | `M7: Guide sync setup in one dialog, with access and name checks` | The journey above in one dialog; `GitHubAccessStep` (watches for the installation); Connect in Settings and import end with it. Names checked as typed, ignoring case and for refused characters; Create disabled while a name cannot work; a free name offered; GitHub's refusal at the field. The old picker is gone. | `set_up_sync_test.dart`, `import_vault_test.dart` |
| Status card (F10, the M7 part) | `M7: Redesign the sync status as one clear card` | One state by icon, colour, and words; the time line always visible; a live region; Sync now prominent when something waits; conflicts as a prominent action; Settings speaks of access, not installations. | `sync_bar_test.dart`, `sync_panel_test.dart` |

- **Not validated:** none of these, or of F1 to F8's fixes, has been run by hand on release builds yet. The full suite passes (2025 tests, 6 skipped), with `flutter analyze` clean.
- **Limitation of Check now:** it fetches the vault's target into the sync history, which a later sync would fetch anyway; it never changes notes, bindings, or the remote.

**Reopening an existing folder (owner, 2026-11-30):**

| Item | Commit | What changed | Tests |
|---|---|---|---|
| Reopen on import | `M7: Reopen a vault folder already on this device on import` | Before creating a vault, import looks at a folder of the chosen name that is not in Plumo's list. If its identity is the remote vault's, **Reopen** puts it back as it is and relinks its earlier binding, or runs Reconnect; nothing is downloaded or overwritten. If it cannot be verified, the choices are **Open existing folder** (as it is, not synced), **Choose another name** (free among vaults and folders), or **Cancel**. A removed vault's binding still counts: no other vault may bind to its remote, and getting it again finds its folder by identity and offers Reopen (the owner's regression test). ADR-015 records it. | `vault_reopen_test.dart`, `vault_service_test.dart` |
| Removing deletes nothing | `M7: Say plainly that removing a vault deletes nothing` | One dialog for both layouts: nothing is deleted, here or where it is synced, and how the vault comes back. The button says "Remove from list". | `vault_list_page_test.dart` |
| First sync's time | `M7: Record the time of a first upload or download` | Found by the suite: right after setup the status said "Synced earlier". Setup now records its time. | `sync_setup_test.dart`, `sync_check_test.dart` |

**End-to-end suite (owner, 2026-11-30).** `integration_test/m7_sync_e2e_test.dart` runs the app as `main` composes it (`composePlumo`), over temporary folders and an in-memory secure store, driven through its navigation and dialogs, with real storage and real Git to local bare repositories. `FakeGitHubWorld` plays GitHub's device flow, installations, and REST API, including repository creation, renames, and access removed; another device is the sync engine on its own folder. The only seam is `GitHubEndpoints.gitOnThisDevice`, never set for github.com.

| Scenario | Windows desktop | Android emulator (ARM64 under translation) |
|---|---|---|
| Connect, a new private repository, upload; the other device downloads; Check now finds its change and changes nothing; Sync now brings it and the tree follows; an edit shows as not synced at once and reaches the other device; a conflict keeps both versions | Passed (twice) | Passed (twice) |
| Import on an empty installation; removing keeps every file; getting it again reopens the folder with a local edit intact, its earlier binding relinked | Passed (twice) | Passed (twice) |
| An import name used here, with a free one offered; a repository another vault here syncs with offers that vault, and nothing is bound | Passed (twice) | Passed (twice) |
| Access given on GitHub continues by itself; a renamed repository is followed only after consent; lost access says so and keeps every note | Passed (twice) | Passed (twice) |

- **Found by the suite:** the missing time after setup (fixed above), and that a vanished local remote reads as "offline" while GitHub's answer is "not found": the world leaves an empty folder at an old address so that Git answers as GitHub does.
- **Not covered by the suite:** GitHub's real browser pages, TLS to github.com (covered by the release harnesses), and how the screens look.
- The full unit and widget suite passes (2031 tests, 6 skipped), with `flutter analyze` clean.

**Moved to M8 (owner, 2026-11-29):** configurable automatic sync, sync on close or in the background (not promised), the full status and navigation redesign (F10), and the local Git identity (F11); see M8.

**Limitations kept:** ARM64 under translation, not hardware (M8); Android trusts only the bundled roots; WinHTTP behind a proxy not tested (no proxy here); manual sync only.

**Risks:**
- GitHub's documentation and behavior may differ from ADR-017's reading of 2026-11-22 (Repository creation: write for user tokens, automatic access to created repositories, refresh without a secret for device-flow tokens). Slice 0 reads the sources again; slices 7 and 10 test the behavior; ADR-017 names the fallback for each.
- The hosted end-to-end validation waits for the GitHub App registration (owner).
- Credential Manager through FFI is new native code in Plumo: small, but tested on Windows only.
- Corporate proxies and TLS-inspecting networks are supported only as far as WinHTTP supports them by itself on Windows.

Estimate: 3–5 weeks (was 1–3). M6 showed that each failure path needs its own state and test; the hosted gate, secure storage on two platforms, and refresh under concurrency and crashes are each such paths.

## M8 — Hardening and daily-use polish

**Goal:** make the app dependable enough to use as the primary notes app.

Deliverables:
- Crash/process-death recovery tests.
- **Physical arm64 Android device validation before release** (owner, 2026-11-22): release builds of Plumo, sync, and storage on real ARM hardware, which M5 replaced with the emulator's ARM64 translation.
- Large vault performance review.
- Keyboard/touch/accessibility polish.
- **Configurable automatic sync** (owner, 2026-11-29): on app open and resume, after local edits (debounced), and periodically while Plumo is in the foreground; each on or off in Settings, with manual Sync and Check now kept. It uses the same step, gates, and status as a manual sync, and never confirms a mass deletion or resolves a conflict on its own.
- **No promise of sync on close or in the background** (owner, 2026-11-29), above all on Android, which may end the process at any time: the status and the documentation say that changes are sent the next time Plumo syncs; nothing claims they were sent on close.
- **The full sync status and navigation redesign (F10)** (owner, 2026-11-29), building on M7's status card: one place for every vault's sync state, its history of outcomes, and its actions, across both layouts; free to change navigation, layouts, dialogs, and flows, keeping the provider-independent architecture and the data-safety guarantees.
- **The local Git identity (F11):** the sync history's reflog uses Plumo's identity, not the machine's global Git configuration.
- Robust errors for permission loss, revoked auth, offline state, conflict, disk full.
- Backups/recovery strategy for destructive operations and interrupted conflict resolution, including a recoverable trash for deleted notes and folders (deletion is permanent until then).
- Conservative concurrent-append auto-merge for the strict safe case described in `docs/16-conflict-resolution.md`.
- Deterministic output regardless of which device initiates a merge.
- **Recovery data and durability:**
  - the trash and whether to offer an explicit, previewed cleanup of conflict recovery data (ADR-018, section 8; nothing is collected automatically before then);
  - a review of `writeFileAtomically` for directory flushes on Android (doc 18, "Durability and limits");
  - real process-kill tests on Android.
- **Whether an incoming remote rename offers to update local links** that still point to the old name (deferred from M6 by the owner, 2026-11-28). Until then sync never rewrites links (M6, decision 3).
- Android trust store for libgit2, if user-installed or enterprise roots become a requirement (ADR-014, section 7). TLS verification stays on in any change.
- Settings polish. The themes themselves are M3.5.
- Documentation and release packaging, including MSIX behavior of the app data root if Plumo is packaged that way (ADR-016).
- Portable mode (ADR-016, section 6): an explicit marker beside the executable, `data\` beside it as the root, an error state when it is not writable, and no trace on the machine. Deferred here by the owner (2026-11-22).
- **Data-root validations left open at its acceptance (2026-11-28):**
  - destination checks on real network shares, removable drives, and FAT32 or exFAT volumes;
  - a move meeting a real full disk and a real permission failure (only injected error codes so far);
  - a power-loss test on Android, and a written statement for Windows, where nothing beyond crash consistency is guaranteed (doc 10);
  - real process-kill tests of a move on Android;
  - Change data location performed by hand in the release app, to a second drive and back.

Acceptance:
- The end-to-end workflows are reliable on Windows and Android.
- Automatic sync, when on, keeps an edited vault in step without a manual Sync, says when it last ran, and stops with the same states as a manual sync; turning it off returns to manual sync only.
- Nothing claims that changes were sent on close or in the background.
- Known limitations are written down.

Estimate: 2–4 weeks initially, with ongoing polish afterward.

## Metadata milestone — front matter and tags (D-07)

**Goal:** decide and implement how notes carry metadata, without making any metadata required. Split out of M4 by the owner (2026-11-21). Tags are P1 (FR-13), so it comes before the first release. Order (owner, 2026-11-22): after M5, before the data-root milestone, which precedes M6.

Status: **complete; accepted by the owner (2026-11-28) on Windows and Android.** ADR-019 decides D-07 and is accepted. Built on the `metadata-front-matter-tags` branch:
- seven slices: splitting the block, reading `tags`, inline tags, the new reading, the tag index, presentation, finding by tag;
- three review fixes: no tag colored inside HTML, Ctrl+click on tags in the editor, Find in the properties block.

The front-matter merge rule is recorded in doc 16 and implemented in M6. Verification is in `docs/10-testing-quality.md`, "Metadata checklist", including the accessibility checks that are still outstanding.

Acceptance as validated:
- Notes without metadata: unchanged reading, covered by the existing suite. A `#word` at a line start is now a tag, as decided.
- Round trip: notes with front matter, a BOM and CRLF, malformed and front-matter-only blocks are never written by showing them in any mode. A body edit keeps the block byte for byte, in widget tests and in `integration_test/metadata_smoke_test.dart` on Windows. Malformed front matter is shown raw with a note.
- Headings, backlinks, search, and link updates: before/after tests pin each change from the old reading. Every range is in UTF-16 code units, with supplementary-character and decomposed-accent cases.

Known limitations:
- There is no file watcher (M4): the index sees a note changed outside Plumo when the vault opens or the app resumes.
- A `[[link]]` in front matter is not updated by a rename (ADR-019, section 6).
- Tags open with Ctrl+click in the editor on desktop only. On Android they open from Reading.
- Live Preview shows the block's text and no problem notes.

Deliverables:
- **D-07 decided first, in an ADR:** front matter (delimiters `---` and `...`, YAML subset, a byte-order mark and CRLF, malformed blocks), inline tags, or both; title and tag precedence; date format; unknown fields preserved byte for byte.
- **Interpretation:** a front-matter block is no longer read as Markdown. Today it shows as a rule and a heading, and that heading counts for heading anchors and search. Decide whether links inside it count as links (today they do, ADR-011, section 2), and what that means for backlinks and link updates.
- **Presentation** in Reading, Source, and Live Preview, such as a muted properties block.
- **Index:** a derivation-version change and rebuild for the new reading of headings, links, and search text.
- **Sync and conflicts:** how front-matter edits merge (`docs/16-conflict-resolution.md`).
- **Tags** (FR-13): parsing, an index of tags, and a way to find notes by tag.

Acceptance:
- Notes without metadata are unaffected and stay valid.
- Front matter round-trips unchanged unless the user edits it; malformed front matter is shown, never lost.
- Heading anchors, backlinks, search, and link updates follow the decided rules; tests cover the change from today's reading.

Before this milestone, a front-matter block showed as a rule plus a heading, and that heading counted for heading links and search.

Estimate: 1–2 weeks (set at the end of M5, 2026-11-22), including the D-07 ADR.

## Data-root milestone — configurable application data root (ADR-016)

**Goal:** move every piece of Plumo's device-local data on Windows into one configurable, self-identifying app data root before any sync data exists, so that it never has to be rescued from the old storage arrangement. Implements ADR-016 (accepted 2026-11-22).

**Order (owner, 2026-11-22):** after the metadata milestone and before M6. **A hard prerequisite of M6:** sync integration must not create persistent provider data under the old storage arrangement (`getApplicationSupportDirectory()`, the Roaming folder on Windows).

Status: **complete; accepted by the owner (2026-11-28).** All ten slices are built on the `data-root` branch and accepted. Specification approved 2026-11-22; built 2026-11-28. Its prerequisites, M5 and the metadata milestone, are complete, and M6 may now begin. The implementation plan for M6 is reviewed with the owner before any of it starts.

Validation at acceptance (2026-11-28):
- 1551 unit and widget tests; analyzer clean.
- Windows: the whole integration suite on Windows desktop (76), and the Windows and Android release builds.
- Real process kills on Windows at every persisted step of a move, during recovery, and at random moments of a copy (doc 10).
- **Android baseline failure:** on the Android emulator (API 37), the whole integration suite passes except `metadata_smoke_test`. It fails the same way on `master` before the data-root work: on the phone layout it looks for the desktop panel's `SearchResultRow`. It is a test written for the Windows layout, to be fixed on its own, not a data-root regression.

Not validated, carried to M8 (listed there):
- real network, removable, and FAT32 or exFAT drives;
- real disk-full and permission failures (injected error codes so far);
- power loss: not tested, and on Windows not guaranteed beyond a crash;
- real process kills on Android;
- a change of data location performed by hand in the release app;
- MSIX packaging and portable mode.

Implementation slices (owner, 2026-11-28), one or more commits each:
1. Bootstrap and marker model: formats, versions, root ID, move states, atomic writes, torn or newer files refused.
2. Windows known folders resolved without creating anything; the resolver takes them as inputs.
3. Instance and root locks, with two-process tests.
4. Data-root manager and area registration (group, prepare, validate) for the six existing stores; Android registers the same areas over its support directory.
5. Startup protocol in the composition root, and the startup and recovery states.
6. Copy and verify: destination checks, SHA-256 manifest before and after, migration leases.
7. The move state machine, with the read-only verification phase and rollback.
8. Setup without a bootstrap, reinstall recovery, Browse for existing data folder, and the Roaming migration.
9. Change data location in Settings, and retired-root cleanup.
10. Kill-point, power-loss, and two-instance tests; Windows integration tests and the Android suite.

Estimate revised to 2–3 weeks: slices 5, 7, and 10 each carry real crash-safety work.

Decisions for the implementation (owner, 2026-11-28):
- **Known folders on Windows** are looked up through the shell's known-folder API (`SHGetKnownFolderPath`) over `dart:ffi`, with `package:ffi`, which is already a transitive dependency, and never with a flag that creates the folder. Environment variables are not used: they can be overridden and can disagree with redirected folders.
- **Area layout in the root:** one folder per area: `vaults/registry.json`, `settings/settings.json`, `workspace/`, `indexes/`, `links/journals/`, and `links/offers/`. Root-to-root moves copy paths unchanged, so the checksum comparison is like for like. Only the one-time migration from the legacy Roaming layout uses a fixed mapping from old paths to new ones.
- **Read-only verification phase:** a full-screen "Checking moved data" view that opens no editor, so no write is possible by construction, instead of the normal app with every write gated.

Clarifications found while building slice 6, copy and verify (2026-11-28):
- **Links refuse the move.** A symbolic link or junction anywhere in the source stops the copy rather than being skipped or followed. Plumo never creates one, and following it could copy, or later delete, data outside the root.
- **The default root is the one folder allowed inside the bootstrap's folder.** Any other destination inside `%LOCALAPPDATA%\Plumo`, the folder itself, or a folder holding it is refused (ADR-016, section 3).
- **Path length.** The destination is refused if any copied path, plus room for names subsystems add later (SQLite's `-journal`, an atomic write's temporary suffix), would reach Windows' `MAX_PATH`. `dart:io` handles long paths, but native code such as SQLite may not.
- **Empty destination.** A folder that holds only an empty `plumo.lock` counts as empty, because lock files are never deleted and a move that was given up leaves one.
- **Comparisons see through junctions.** The destination is compared with the source, vaults, the program folder, and the bootstrap folder both as given and resolved, case-insensitively.
- **The leases are proof for cleanup.** The destination's lease is written before anything else in it and removed only after everything else, so a destination holding any part of a copy always names its move. A failed copy removes only what it created, then the destination's lease, then the source's. If anything cannot be removed, both leases stay and neither root is opened normally until a later discard finishes. After a crash, discard deletes the destination's content only when its lease names the move.
- **Locked files.** On Windows, `File.openRead` on a range another handle has locked neither fails nor ends, so manifests and copies read through `RandomAccessFile`, whose reads fail with the lock violation.

Clarifications found while building slice 7, the move state machine (2026-11-28):
- **The bootstrap is the move's record, written before each step's work.** Its root in use and the move's state always agree: `copying` and `rollingBack` name the source; `switched` and `complete` name the destination. A root equal to `%LOCALAPPDATA%\Plumo\Data` is recorded as the default, any other by its path. Every step reads the bootstrap first and goes on from what it records, so a step that runs again after a crash, or twice, ends in the same place.
- **An interrupted copy is rolled back, not resumed.** At the next start, `copying` and `rollingBack` both discard the copy (only when the destination's lease proves it is the copy), remove the leases, and record no move. The user sees that the move was undone and can start it again.
- **A switched destination that cannot be verified is rolled back.** If the destination is gone, carries another marker, or lacks the move's lease, the source, never written since the copy, is used again. Such a destination is left as it is. Another move's lease in it, or a record from a newer Plumo, stops startup instead.
- **Completion.** After every area passes, the bootstrap records `complete`, and the source's marker is retired. The source is then deleted in this order: its content, its lease, its marker, its lock file, its folder. Then the destination's lease goes, and last the bootstrap drops the move. Only that last write declares the move finished. Anything that cannot be deleted keeps `complete` and the remaining leases, and every start retries. Retrying when idle, with growing intervals, is slice 9's.
- **A retired root that cannot be proven to be the source** (another marker, or no marker but other files) is left as it is, and the move ends; ADR-016, section 7.
- **A recovery that cannot finish**, because a root is busy or missing, the source is no longer the original, or the copy cannot be deleted yet, keeps the record and the leases and shows "Plumo is finishing moving its data" with Try again. Nothing is opened normally until it finishes.
- **The restart** is the startup protocol run again after the switch: it takes the locks again, finds `switched`, and opens the destination read-only for verification. How the app restarts after "Change data location" is slice 9's.

Clarifications found while building slice 8, setup without a bootstrap (2026-11-28):
- **Roaming data is no longer used by itself.** Without a bootstrap, startup shows setup whenever the Roaming folder holds earlier data. "Keep using the earlier data as it is for now" uses it in place for that run only and writes nothing; it is ADR-016, section 8's fallback when the move fails, and setup offers the move again at the next start.
- **The Roaming move is an ordinary move.** It uses the same copy, verification, state machine, and recovery as any other move. The differences:
  - **Layout:** it copies onto the data-root layout with the fixed mapping, and the copy is validated by the areas in that layout.
  - **Bootstrap:** while the Roaming folder is in use, the bootstrap records it in the mode `legacy`. Undoing the move removes the bootstrap, since there was none before it.
  - **Lock:** the Roaming folder has no marker, so its lock is taken without one. Its fixed place and the move's lease are the proof that it is the source.
  - **Cleanup:** only Plumo's own areas, then the lease and the lock file, are deleted there. Other files in the folder stay, and so does the folder if it still holds anything.
- **Adopting an existing folder** is checked in this order: its place, then its records read-only, then its lock, then its records again under the lock, then the read-only verification phase. The bootstrap is written only after every area passes, and only if none was written meanwhile. A folder that cannot be used gets nothing written into it, not even a lock file.
- **A new data folder** at a chosen place passes the same destination checks as a move's destination: empty or new, local, not one of Plumo's own folders, short enough paths, enough space, and a probe write.
- **A Roaming folder holding a lease without a bootstrap** is reported as in the middle of a move and is not offered.

Clarifications found while building slice 9, Change data location (2026-11-28):
- **Settings → Data location** shows the folder in use and offers Change location, on Windows only, and not while the earlier version's data is used as it is. The chosen folder is checked first, reading only, against the same destination checks as any move, with the vault folders from the registry. A refused folder is explained, and nothing closes. Otherwise a confirmation says what will happen, and nothing starts until the user confirms.
- **The move runs over the running app's stores.** The gate removes the app, so that nothing it holds open is in use. The move then prepares the app's areas, which closes them: the dedicated mode of ADR-016, section 7, inside the running process. After that it is `RootMover.start`, unchanged.
- **The restart is the startup protocol run again:** the read-only verification phase on the new folder, then the app built anew over new stores. A move that did not happen also runs it again, so the app comes back over fresh stores on the untouched original and says why. Relaunching the process was not needed: every handle the old stores held is closed by preparing them.
- **Progress and results** are said in plain words: closing, copying with a file count, checking, switching; then moved, moved with the old folder still to remove, moved with the old folder left as it is, undone, or not moved with the reason. A result arising from the user's own move is shown before the app opens again. A cleanup still pending at a later start opens the app at once.
- **Cleanup retries while Plumo runs** (made idle-aware in slice 10, below): 30 seconds after the move, then twice as long after each failed attempt, up to 30 minutes, skipping a turn while a move is in progress. They stop only when the cleanup is finished; every start tries as well. Settings says while the old folder is still to be removed, and says so if it was left as it is because it could not be proven to be the source. Nothing is abandoned silently.

Slice 10, kill-point, two-instance, and integration tests (2026-11-28; the owner's conditions for accepting slice 9):
- **In-process restart:** kept, and shown equivalent to ADR-016's restart protocol. Doc 10 ("What the data-root move is proven against") lists what is proven and how.
  - **Locks:** the instance lock stays held throughout, so no other start can slip in. Both root locks are taken again before verification.
  - **Stores and background work:** preparing closes every store, and their gates wait for writes in flight. The gate first removes the app and waits for storage work in flight. The app's lifecycle listener now ends with its app. Every old store refuses writes.
  - **Verification:** read-only stores, as after a relaunch.
  - **Open handles:** completing the move deletes the whole original. On Windows that is only possible with no handle open into it.

  A relaunch after the switch ends in the same state.
- **Real process kills** at every persisted step (26), during recovery, and at random moments of a copy. They found two faults, both fixed: a lease write killed before its rename left its temporary file, in the original (where the next move would have copied it) or in the destination (where it made the copy unprovable). Removing a lease, and discarding a copy, now remove such files first. Startup removes leftover bootstrap temporaries under the instance lock.
- **Cleanup runs only when Plumo is idle:** no pointer or key input for 20 seconds, and no storage work in flight (note saves, vault writes, app-data writes). While busy, the retrier makes no attempt and checks again after 15 seconds, without growing its waits.
- **Simulated crashes, real kills, and power loss are kept apart.** Power loss is not tested and, on Windows, not guaranteed beyond a crash (doc 10).
- **Integration test** `integration_test/data_root_test.dart` goes through the real startup gate:
  - on Windows: setup, then a change of location with the real stores and read-only verification;
  - on Android: the support directory exactly as before, across restarts.
- **Android regression (emulator, API 37):** the whole integration suite passes except `metadata_smoke_test`. It fails the same way on `master`, before any data-root work: on the phone layout its search results are not shown as the desktop panel's `SearchResultRow`, which the test looks for. That is a test written for the Windows layout, not a data-root regression; it is left for a fix of its own.

Scope:
- **Windows data-root resolver and fixed bootstrap.**
  - `%LOCALAPPDATA%\Plumo\bootstrap.json` holds only what ADR-016, section 3, allows, and is never part of a data root.
  - The resolver runs first in the composition root, before any store opens, and follows the startup protocol below: the instance lock, then the bootstrap and any recorded move, then the root lock, the marker (`plumo-data.json`, root ID), and the migration lease.
  - It resolves known folders without creating anything, because `path_provider` creates folders silently.
- **Default and custom root at initial setup.**
  - On first launch the setup screen below lets the user use an existing data folder, move data from an earlier version, or set up the default `%LOCALAPPDATA%\Plumo\Data` or a custom local folder.
  - The destination checks of ADR-016, section 7 apply: writable, enough space, not inside a vault, the executable's folder, or the bootstrap's folder; network shares refused; removable drives and FAT32 or exFAT warned about.
  - "Change data location" in Settings uses the migration below.
- **First launch without a bootstrap: fresh installation, reinstall, or upgrade** (owner, 2026-11-22). After a Windows reinstall the bootstrap on C: is gone while a custom root on another drive survives, so a missing bootstrap does not prove a fresh installation. Plumo never initializes an empty store just because no bootstrap exists. It looks for what it can find, without creating anything:
  - a marked root at the default location (`%LOCALAPPDATA%\Plumo\Data`);
  - legacy data in the Roaming folder (`%APPDATA%\io.github.artemsuvorov\Plumo`).

  It then shows one setup screen with these choices:
  - **Use an existing Plumo data folder:** offered first, and preselected when a candidate was found. It always includes **Browse for existing data folder**, because a custom root on D: or another drive cannot be found automatically. A browsed or found folder is adopted only after its marker, format version, state, location, and contents are validated (ADR-016, section 5), including the read-only verification phase. Only then is a new bootstrap written that points at it.
  - **Move data from an earlier version** (when Roaming data was found): the verified migration below.
  - **Set up a new data folder:** the default or a chosen local folder. Always an explicit choice, never the result of a missing file.

  Nothing in the found or picked folders is changed before the user's choice and the checks.
- **Subsystem areas.** Every store that today writes under app support gets its area and registers it with the data-root manager, with its group (durable, rebuildable, logs), **prepare**, and **validate**:
  - vault registry;
  - settings;
  - workspace layouts;
  - indexes (rebuildable);
  - link-update journals;
  - link offers.

  Stored data refers to the root's contents by relative path only.
- **Migration from the existing Roaming folder** (`%APPDATA%\io.github.artemsuvorov\Plumo`), as ADR-016, section 8, describes, through the same mechanism as any root change.
- **Transactional migration:**
  - destination checks;
  - every area prepared;
  - copy with SHA-256 verification of every file;
  - subsystem-owned validation;
  - atomic bootstrap switch;
  - a restart into a **read-only verification phase** (no editing, autosave, index writes, or any other write) until every subsystem passes;
  - then completion.
- **Single-instance locking and the startup protocol** (ADR-016, section 4): every instance takes the instance lock beside the bootstrap before reading or opening any application data, then the root lock of each root it touches. A move persists its state in the bootstrap and a migration lease in both roots. Any instance that finds a move incomplete enters migration recovery or reports busy, and never opens the source or destination normally.
- **prepare (snapshot consistency, owner 2026-11-22)** means, for each subsystem:
  1. **stop new writes:** its write entry points are closed;
  2. **flush pending writes:** queued saves, journal entries, and timers run to completion or are written out;
  3. **checkpoint SQLite:** `wal_checkpoint(TRUNCATE)`, then close, so each database is one complete file;
  4. **no background work:** indexing, reconciliation, scanners, retired-root cleanup, and any other background operation that could modify its area are stopped and not restarted.

  A root change runs in a dedicated startup mode in which no background work is scheduled at all. Its subsystems are opened only to prepare them. As a final check, the source's file list, sizes, and SHA-256 hashes are recorded before the copy and compared after it; any difference aborts the copy and keeps the original in use.
- **Exclusive ownership of the source until the destination has passed validation** comes from the startup protocol, not from a lock spanning the restart, because operating-system locks end with their process. Before the restart, the move's state and both leases are written and flushed. The next instance takes the instance and root locks again and continues the move in the read-only verification phase. No instance, and no background task, opens the source normally while the move is incomplete, so the source stays a valid rollback target.
- **Recovery at every stage:**
  - a crash or power loss before the switch resumes or rolls back with the original untouched;
  - a failure in the verification phase switches back to the original;
  - the bootstrap's recorded state decides on the next start.
- **Recovery states** for a missing, unexpected, read-only, full, or locked root, and an unreadable bootstrap (ADR-016, section 5). Never a silent initialization.
- **Automatic cleanup** of the retired root after successful verification: only a folder whose marker says `retired`, retried later when files are locked or a drive is offline, at most one retired root at a time, and the user never asked to delete anything.
- **User-facing text** says only that Plumo is moving or checking its data, never folder structure, subsystem names, or sync terms.
- **Android:** the root stays `getApplicationSupportDirectory()`. No user choice and no path change; vaults stay where they are. The same area registration runs there, so Android passes the same subsystem checks.

Out of scope:
- **Portable mode:** deferred to M8 (ADR-016, section 6); the resolver only has to leave room for it.
- **Sync:** there is no sync subsystem yet, and there is **no Git-specific or provider-specific logic** in this milestone. M6's sync subsystem registers its own area and implements prepare and validate through its provider abstraction (ADR-015).
- Logs: an area is reserved, but there is no logging feature.
- MSIX packaging behavior (M8).

Dependencies:
- ADR-016 (accepted), ADR-007 (amended by it), ADR-012 and ADR-013 (indexes and journals become areas, unchanged in format).
- The metadata milestone precedes it. Nothing in it depends on M5's outcome, but M6 depends on it.

Acceptance:
- On Windows, a new installation creates the bootstrap and, after the user confirms, the default or a chosen root. An existing installation moves its Roaming data through the verified migration, and the Roaming copy is removed automatically only after the new root has passed the read-only verification.
- Every byte of every durable file survives a root change (checksums), and every subsystem validates the new root before editing is enabled.
- **Process termination (guaranteed and tested):** the process killed or crashing at every named migration stage leaves Plumo starting on a valid root, with no data lost and either the original or the verified new root in use. Stages: during prepare, before, during, and after the copy, at the switch, in the read-only verification phase, and during cleanup. Tested at named points, as for ADR-013.
- **Power loss and operating-system crashes (best effort, limits documented):** Plumo flushes every file and the bootstrap before each state change. Whether a flushed write or rename survives a power cut on Windows depends on the drive and its cache (ADR-013, section 10). What is guaranteed even then: the original root is never modified before completion and never deleted before verification; and a torn or missing bootstrap or marker leads to a recovery state (locate, or explicitly start a new root), never to a silent empty store. Simulated by truncating or removing the most recent write (bootstrap, temporary bootstrap, marker), not by real power cuts.
- **Snapshot consistency:** a subsystem with a queued save, an open SQLite database in WAL mode, or a background task at the moment of a move is prepared as defined above, and the copy equals the prepared source (hash comparison before and after). A test that writes to the source during the copy shows the move aborting with the original in use.
- **Reinstall recovery:** with no bootstrap but an existing data folder on another drive, Plumo offers to use it, validates it read-only, and writes a new bootstrap only then. Its vaults, settings, and other data are intact afterwards. With no bootstrap, a default-location root, or legacy Roaming data present, Plumo never creates an empty store without the user choosing "Set up a new data folder". A `retired` folder is refused, and its successor is named.
- An unavailable drive, a folder without a marker or with another root's ID, a read-only or full root, an unreadable bootstrap, and a corrupted file each lead to the documented recovery or error state. None leads to a new empty root without the user's explicit choice.
- A second Plumo instance cannot open a root in use. While a move is incomplete, including the gap across its restart, any instance either enters migration recovery or reports busy, and none opens the source or destination normally. Tested with two processes started at controlled points.
- **Browse for existing data folder** on the setup and recovery screens adopts a valid folder anywhere on a local drive, and refuses one with a missing or unreadable marker, a newer format version, the `retired` state, an unfinished move's lease, a lock held by another instance, a network location, or contents that fail validation.
- Permission problems (a destination without write access, files that cannot be read in the source) stop the move with the original in use.
- Cleanup retries until it finishes, deletes nothing that is not a marked retired root, and never leaves more than one retired root.
- Android: the full unit, widget, and integration suites pass on the emulator with app-private storage unchanged; no Android path differs from before.
- Windows release build; `flutter analyze`, `flutter test`, and the Windows integration tests pass.

Risks and caveats:
- **Exclusive access on Windows:** antivirus, search indexers, and backup tools hold files open, which can block the copy (retry and report) or cleanup (retry later).
- **Durability on Windows** is scoped to crashes and termination; power loss depends on the drive honoring flushes (as in ADR-013, section 10). Recovery must not assume a flushed rename survived.
- **Free-space checks** can race with other programs filling the drive: the copy must handle a full disk mid-way and keep the original in use.
- **Path length:** a custom root deep in the file system plus subsystem paths may exceed 260 characters; the destination check must account for it.
- **SQLite in WAL mode:** prepare must checkpoint and close, or the copy is incomplete.
- **Startup time:** resolution, marker checks, and validation run before the first frame of the editor; keep them fast, with a visible state when a check takes longer.
- **Test isolation:** tests must never touch the developer's real `%LOCALAPPDATA%` or Roaming folder; the resolver takes its known folders as inputs.

Estimate: 1–2 weeks.

## Optional later milestones

- M9: automatic/background sync after manual sync is stable.
- M10: image/attachment support and attachment sync: a content-addressed layer beside Git, meeting the owner's requirements in the M5 attachment evaluation (`docs/spikes/M5-git-backend.md`): a model independent of LFS, real bytes in the vault, objects uploaded before commits, GC safety, streaming and atomic materialization, and GitHub LFS weighed against a deletable store.
- M11: graph visualization.
- M12: Linux/macOS support.
- M13: alternative sync provider or custom backend; reuse the app-level merge engine when the backend can provide a common base.
- M14: full Live Preview: an editor of our own that hides markers and renders checkboxes, tables, and code blocks while editing. Needs its own spike and estimate.

## Overall planning range

**Revised at the end of M5 (2026-11-22).** M0–M5 are complete, and M5 resolved the largest remaining uncertainties:
- a Git backend that works on Windows and ARM64 Android release builds, with TLS verified;
- the repository layout;
- the conflict design;
- crash recovery, including real process kills.

**Remaining work to a first daily-usable release, at 10–20 hours a week:**

| Milestone | Estimate |
|---|---|
| Metadata (D-07, front matter, tags) | 1–2 weeks |
| Data root (ADR-016) | 1–2 weeks |
| M6: sync and conflicts with manual sync | 5–8 weeks |
| M7: GitHub authorization and provisioning | 1–3 weeks |
| M8: hardening and daily-use polish, including the physical arm64 device | 2–4 weeks |
| **Total** | **about 10–19 weeks, roughly 3–5 months** |

**The order is fixed** (owner, 2026-11-22): metadata, then the data root, then M6, M7, and M8.

**Main risks to the range:**
- the size of M6's conflict UI;
- the three-way text merge (a library or an own implementation, not yet chosen);
- GitHub policy details in M7;
- what the physical arm64 device finds in M8.

Optional milestones (M9 and later) are not included.

AI coding assistance can reduce boilerplate and iteration time, but should not be treated as a reason to compress validation of filesystem, Git, authentication, and failure behavior. Revise the estimate after M6, where the remaining risk concentrates.
