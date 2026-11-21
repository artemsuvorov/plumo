# 17 — Visual Design System and Workspace UX

This document is the design brief for milestone M3.5 (`docs/09-milestones.md`). It records the direction the owner set, an initial concept proposed for iteration, and the rules the implementation must follow. The concept values (exact colors, sizes) are a starting point: change them freely while iterating. The rules (tokens, contrast, no hardcoded values) are meant to hold.

A static prototype of the concept is in `docs/design/workspace-concept.html`. Open it in a browser; it has a light/dark switch and shows the Windows workspace and two Android screens. It is an HTML drawing, not Flutter code, and nothing in the app is generated from it.

## Direction

References (`docs/refs/`), each for one quality only:

| Reference | Take | Leave |
|---|---|---|
| Obsidian (`obsidian.jpg`, `obsidian2.jpg` for tabs) | Workspace architecture: tabs, tab groups, horizontal and vertical splits, panes the user arranges. | Its density of chrome: a toolbar row per pane, an icon ribbon, saturated accent borders. |
| Linear (`linear.jpg`) | Polish and compactness: quiet sidebar, tight rows, small controls, one accent, hairline separators. | Issue-tracker metaphors. |
| Craft (`setapp.jpg`) | Document presentation: generous type, a readable measure, calm page. | Decorative backdrops, cover images, per-document styling. |

Target: modern, understated, slightly rounded, excellent readability, restrained color, efficient use of space.

Avoid: stacks of cards, gradients, heavy shadows, stock Material look (floating action buttons, large app bars, ripple-heavy tiles, tonal purple surfaces), more than one accent color.

## Principles

1. **The note is the interface.** Chrome is quiet and recedes; the document has the contrast and the space.
2. **Separate by tone and hairlines, not boxes.** Sidebar, tab bar, and editor differ by a step of background tone or a 1 px line. Cards are for floating things only: menus, dialogs, the command palette.
3. **One accent, used sparingly.** Selection, focus, the active tab marker, links. Never large filled areas.
4. **Compact on desktop, comfortable on touch.** The same components have two densities; they are not two designs.
5. **Document type and interface type are different scales.** The interface is small and dense; the document is large and airy.
6. **Everything comes from tokens.** No widget names a color, size, radius, or duration directly.

## Design tokens (initial concept)

Tokens are semantic roles. They are implemented in `lib/design/` (slice 1); the tables below match the code.

### Color roles

| Role | Light | Dark | Use |
|---|---|---|---|
| `canvas` | `#FCFCFB` | `#17171A` | Editor and document background |
| `chrome` | `#F5F5F3` | `#1C1C20` | Sidebar, tab bar, status bar |
| `raised` | `#FFFFFF` | `#232328` | Menus, dialogs, palette |
| `hover` | `#ECECE9` | `#26262C` | Row and control hover |
| `selected` | `#E6E4F5` | `#2D2A3D` | Selected row, active item |
| `border` | `#E4E4E0` | `#2B2B31` | Hairlines between areas (decorative) |
| `controlBorder` | `#85858D` | `#76767F` | Outlines that identify a control, such as a text field |
| `text` | `#1E1E22` | `#E7E7EA` | Primary text |
| `textMuted` | `#63636B` | `#A0A0AA` | Secondary text, inactive tabs |
| `textFaint` | `#8E8E96` | `#6F6F7A` | Hints, syntax markers, metadata |
| `accent` | `#6A4BC4` | `#B49CF2` | Links, focus ring, active marker |
| `onAccent` | `#FCFCFB` | `#17171A` | Text on an accent fill (filled buttons) |
| `danger` | `#C0392B` | `#F0857A` | Destructive actions, failed saves |
| `warning` | `#8F6000` | `#E3B341` | Changed on disk, conflicts |
| `success` | `#2E7D4F` | `#6CC495` | Saved, up to date |
| `codeBg` | `#F1F1EE` | `#202025` | Code blocks and inline code |

The accent is a muted plum, a nod to the name. It is the only hue in the interface besides the three status colors, which always appear with an icon or a word.

Contrast is measured by `test/design/contrast_test.dart` for both themes. Every pair the app draws meets WCAG AA: `text` and `textMuted` on every background (4.5:1); `accent` and the three status colors on `canvas`, `chrome`, and `raised` (4.5:1); `onAccent` on `accent`; and `controlBorder` and the focus ring against the backgrounds (3:1 for non-text). `textFaint` (about 3:1) is for non-essential text only; hints and placeholders use `textMuted`.

Changes from the first proposal, made when measuring: the light `warning` was darkened from `#9A6700` (4.46:1 on `chrome`) to `#8F6000`; `controlBorder` was added because the hairline `border` (about 1.3:1) cannot identify a control; `onAccent` names the text color on filled accent buttons.

### Typography

| Token | Font | Size / line height | Weight | Use |
|---|---|---|---|---|
| `ui.small` | Inter | 12 / 16 | 400 | Status bar, metadata |
| `ui.body` | Inter | 13 / 20 | 400 | Rows, tabs, menus (desktop) |
| `ui.bodyTouch` | Inter | 15 / 22 | 400 | Rows and menus (Android) |
| `ui.label` | Inter | 11 / 16, wide tracking | 600 | Section labels |
| `ui.title` | Inter | 14 / 20 | 600 | Dialog, panel, and bar titles (desktop) |
| `ui.titleTouch` | Inter | 17 / 24 | 600 | The same on Android |
| `doc.body` | Inter | 16 / 26 | 400 | Document text |
| `doc.h1` | Inter | 28 / 36 | 700 | |
| `doc.h2` | Inter | 22 / 30 | 600 | 650 in the concept; the bundled static fonts step by 100 |
| `doc.h3` | Inter | 18 / 26 | 600 | |
| `doc.h4`–`h6` | Inter | 16 / 26 | 600 | h5 and h6 use `textMuted` |
| `doc.code` | JetBrains Mono | 14 / 22 | 400 | Code blocks, inline code, Source mode |

- Document measure: at most 720 logical pixels wide (`documentMeasure`), centered in its pane, with 24 px side padding on narrow panes. Every block starts at the column's left edge. Reading, Live Preview, and Source use the same column, and the whole pane scrolls, not only the column.
- Paragraph spacing 12; a heading has 28 above and 8 below; list items 4 apart. Implemented in `MarkdownStyle` (slice 2) and covered by layout tests.
- In Live Preview, syntax markers on the caret line use `textMuted` and the others `textFaint`. Source mode uses `doc.code` throughout.
- Respect the system text scale; sizes above are at scale 1.0.
- Fonts are bundled (D-15, ADR-009): Inter 4.1 in regular, italic, medium, semibold, bold, and bold italic, and JetBrains Mono 2.304 in regular, italic, and bold; about 3.3 MB. Their SIL Open Font License texts are bundled beside them and shown on the licenses page (Settings, About, Licenses). A serif document font is a possible later option, not part of the first pass.

### Spacing, shape, elevation, motion

- **Spacing scale:** 2, 4, 8, 12, 16, 24, 32, 48. Nothing in between.
- **Radii:** 4 (rows, chips, inline code), 6 (buttons, inputs, tabs), 8 (menus, code blocks), 12 (dialogs, palette, sheets). "Slightly rounded": nothing is a pill except toggles.
- **Control heights:** desktop 32 for rows, buttons, menu rows, and tabs (28 in the first proposal; raised in the slice 3 review for mouse targets); touch 48 for rows and at least 44 for any target.
- **Borders:** 1 px `border`. Focus ring: 2 px `accent` with a 1 px gap, always visible for keyboard focus.
- **Elevation:** two levels only. Flat for everything in the layout; one soft shadow for floating surfaces.
- **Motion:** 120 ms for hover and selection, 180 ms for panels and sheets, standard easing. No motion when the system asks for reduced motion.

### Icons

Outline icons, 16 px on desktop and 20–24 px on touch, colored `textMuted` and `text` when active. One icon family for the whole app (D-15, ADR-009): the outlined variants of the Material Icons font that `material_ui` ships, reached only through `PlumoIcons`, so the set can be replaced in one file. Their stroke is not exactly the 1.5 px of the concept.

## Workspace model (Windows)

```text
+-----------+------------------------------------------+-----------+
| Sidebar   | Tab group A        | Tab group B         | Side      |
|           |  [tab][tab][+]     |  [tab][+]           | panel     |
| vault  v  |--------------------+---------------------| (outline, |
| search    |                    |                     | backlinks)|
| + new     |   note pane        |   note pane         |           |
| tree      |                    |                     |           |
|           |                    |---------------------|           |
|           |                    | Tab group C         |           |
+-----------+--------------------+---------------------+-----------+
| status bar: save state, sync state, words, mode                  |
+------------------------------------------------------------------+
```

- **Sidebar** (resizable, collapsible, 220–360 px): vault switcher, search field, new-note button, folder tree with notes. It replaces the pushed vault list and vault browser on Windows: the workspace is one persistent screen, and choosing a note shows it in the main area.
- **Creating and naming:** New note creates `Untitled.md` (or the next free `Untitled N.md`) in the current folder and opens it at once; there is no name dialog. Notes and folders are renamed inline in the tree (F2, or the context menu). New folder appears in the tree with an inline name field. Modal dialogs are kept for decisions that cannot be undone.
- **Main area:** a tree of splits whose leaves are tab groups. A split is horizontal or vertical and has a draggable divider. A tab group shows one note at a time.
- **Tabs:** 32 px high, title plus a dot when unsaved; close on hover or middle click; reorder by dragging; drag to another group or to a pane edge to create a split.
- **Tab strip (owner direction for slice 4, 2026-11-17; reference `obsidian2.jpg`):** the tab strip replaces the note-title header; there is no separate title row above or below the tabs. Tabs are not boxed: the active tab is marked by a subtle tone (and its close button), inactive tabs by muted text, with at most a faint separator between them, and one hairline under the whole strip. With no tabs open, the strip and its divider are hidden. The mode controls move into the strip's trailing end; renaming the note stays reachable from the tab (inline). As built (slice 4): clicking the active tab renames its note in place, clicking another tab activates it; each tab has its own close button (shown on the active and hovered tab) and a dot for unsaved edits ("Not saved" in the warning tone after a failed save, with a tooltip); middle click closes; dragging a tab along the strip reorders it; right-click offers Rename, Close, Close others, and Reopen closed tab. Ctrl+W closes the active tab, Ctrl+Tab and Ctrl+Shift+Tab (or Ctrl+PageDown and Ctrl+PageUp) cycle, Ctrl+Shift+T reopens the last closed one. Every tab keeps its pane alive, so mode, scroll, selection, and undo survive switching; a note is open in at most one tab. Settings cover the tabs without closing them. Since slice 5, tabs come back after a restart with the rest of the layout.
- **Note pane:** a thin header (breadcrumb path, mode switch, overflow menu) and the document. No toolbar row per pane beyond that.
- **Splits as built (slice 5):** the main area is a tree of two-way splits (side by side or stacked) whose leaves are tab groups, each with its own tab strip; ADR-010 has the split widget. Split right (Ctrl+\) and Split down (Ctrl+Shift+\) open the active note in a new group; Source beside Reading opens the note in Source on the left and Reading on the right. A note may be open in two groups (sharing one document, each pane with its own caret, scroll, and mode). Clicking anywhere in a group makes it active; new notes open there, and only its active tab has full text color. Closing a group's last tab gives its space to the other side. Dividers are dragged or, when focused, moved with the arrow keys; each side keeps at least 160 px. The layout (splits, ratios, tabs with their modes, active tab and group, sidebar width and visibility) is saved per vault half a second after a change and when the app hides or exits, and restored when the vault opens; notes that are gone are left out.
- **Side panel** (optional, right, resizable): outline in M3.5; backlinks arrive with M4.
- **Backlinks panel as built (M4 slice 4):** the right-hand panel shows the active note's backlinks from the vault's index: each source note's title and folder, and under it every link with the words around it, the link's text in bold. A link that may mean several notes is listed under each and marked "Ambiguous: may also mean ..." with an icon. It is hidden at first; Show backlinks at the end of the active group's tab strip, the palette, or Ctrl+Shift+B shows it, and its close button hides it. It resizes like the sidebar (220–480 px, dragging or arrow keys) and its width and visibility are saved with the layout. Narrow windows have no panel. On Android the note screen's Backlinks button opens the same list in a bottom sheet.
- **Status bar** (32 px, the same `BarStrip` as the sidebar's Settings footer, so the two line up): save state in words with an icon, sync state later, word count, mode. Until tabs and splits it sits under the note, which is the only pane.
- **Sidebar groups (slice 3 polish):** the header row holds the vault switcher and Hide sidebar; the files row holds one group of equal icon buttons: New note, New folder, Collapse all, Refresh. The New note and New folder tooltips name the destination ("New note in Projects"); there is no separate destination label, the tree highlight already shows the selection. With no vault open, the switcher menu only switches vaults; the empty state holds the one Create a vault action. The tree highlight is the selection, which is also the destination: a folder takes new entries inside, a note puts them beside it, nothing selected means the vault root; clicking empty space below the rows deselects. Empty states name the one primary action instead of repeating it. On Android, New note is the floating primary action and New folder an icon in the top bar.
- **Slice 3 as built:** the sidebar is 260 px by default and resizes between 220 and 360 by dragging its edge or with the arrow keys when the edge has focus; Ctrl+B hides it. The note header has a Close button. Switching notes or vaults, opening Settings, and closing the note all save first and ask before dropping edits that cannot be saved. Settings open in the main area. Since slice 5, the sidebar width and visibility are saved with the workspace layout.
- **Command palette** and **quick open** are centered floating surfaces; the search panel occupies the sidebar.
- **Slice 6 as built:**
  - **Command palette** (`Ctrl+Shift+P`): a floating card pinned near the top, so it does not move while its list grows or shrinks.
    - Type to filter: every word must start a word of the label, or appear in it, and word starts rank first.
    - Up and Down move the highlight, Enter runs the command, Escape closes the palette.
    - It lists only what can run now, each command with its shortcut.
  - **Desktop menus** share one look: the popup at the pointer, and the same card drawn in place for the editor.
    - Tab menu: Rename, splits, the location group, Close, Close others, Reopen. It shows the keys of the actions that have them.
    - Tree-row menus show no keys, because Ctrl+N and F2 act on the selection or the open note, not on the clicked row.
  - **Editor right-click menu:** the text actions the field offers at that moment (Cut, Copy, Paste, Select all, with keys), then Bold, Italic, and Link.
  - **Location group** in tree rows and tabs:
    - Copy path: the full system path.
    - Copy relative path: the path inside the vault.
    - Show in Explorer: opens Explorer with the entry selected. Offered only where the app has a file manager (Windows).
  - **Touch (slice 6):** every menu is a bottom sheet headed by the name it acts on. A long press on a vault, note, or folder row opens it, as the "more" button does. The editor keeps the platform's selection toolbar.
- **Slice 7 as built (titles only until M4):**
  - **Search panel** (`Ctrl+Shift+F`, the search button in the files bar, or the palette): it takes the place of the tree in the sidebar, with the keyboard in its field.
    - Typing lists the notes in every folder whose titles contain every word typed, ignoring case: exact titles first, then prefixes, then word starts.
    - Matched parts are bold and the folder is shown beside the title; a live line says how many match.
    - Up and Down move, Enter opens the highlighted note and keeps the panel, Escape clears the field and then closes the panel.
  - **Quick open** (`Ctrl+O` or `Ctrl+P`): the palette's card over all notes, folder at the end of each row; Enter opens the note in the active group.
  - **Android:** a search button in the vault screen's top bar opens a full-screen search over the whole vault; back returns to the results with the query kept.
  - The note list is walked from the files when the panel or screen opens and whenever the tree changes; nothing is stored. M4 replaces this with an index and full-text search.
- **Full-text search as built (M4 slice 5):** the search panel and the Android search screen ask the vault's index for notes whose title or text contains every word typed (as a word or its start), ignoring case and Unicode form. Notes with every word in the title come first, shown in semibold; the others follow. Each row shows the title and folder and, under them, a few words of the text around the match with the matched words in bold. The live line says how many notes match, or that the index is updating (the search runs again when it is ready), or that search is unavailable without an index. Nothing scans the files. Keyboard and back behave as in slice 7. Quick open still matches titles over the note list.

Rules that protect M2 behavior:
- One `NoteDocument` per note path. Two tabs or panes on the same note share it, so edits appear in both and there is one autosave.
- Panes hold the document through reference-counted leases. Each pane has its own text controller, so caret, selection, and scroll are per pane while the text is shared. Releasing the last lease flushes the document; if that save fails, the document stays open with its unsaved text and the failure is shown, it is not disposed.
- Rename, move, and delete retarget or close every tab showing the affected notes, with the same unsaved-changes warnings as in M2.
- Layout (splits, tabs, sizes, active tab) is persisted per vault in app support storage, never in the vault, as versioned JSON written atomically. A note that no longer exists is dropped from the restored layout without an error. A corrupt file, or one written by a newer version of the app, is not overwritten silently: the app starts with a default layout and keeps the unreadable file aside.
- Divider resizing and tab switching are available from the keyboard.

Narrow windows (under about 720 px wide): the sidebar becomes an overlay (a drawer that closes when a note is chosen) and splits collapse to the active tab group.

## Android

Android keeps single-column navigation. It gets the same tokens and components at touch density, not the desktop workspace.

- **Vault browser:** a top bar with the vault name (tap to switch), search, and overflow; a list of folders and notes with 48 px rows; one primary action, an icon-only floating New note button styled by the tokens (flat, small radius, accent); New folder is contextual, an icon in the top bar acting on the folder shown. Lists leave room under the last row so the button never covers it. The vault list works the same way: floating New vault, Open folder in the top bar. The app opens straight into the last opened vault; the vault list is reached through the vault name. New note creates `Untitled.md` and opens it; renaming is inline in the list.
- **Note screen:** top bar with back, title, the edit/read switch, and overflow. Reading and editing are two states of this screen (M3).
- **Editing toolbar:** a single row above the keyboard with the most used actions (heading, bold, italic, list, checkbox, link, undo, redo); it scrolls horizontally and never covers the caret line.
- **Menus:** long-press opens a bottom sheet with the same actions as the desktop context menu.
- **Back:** always goes up one level: note to folder, folder to parent, root to vault list. An unsaved-changes prompt appears only when a save has failed.
- Recently opened notes replace tabs. Splits do not exist on phones; tablets are out of scope for M3.5.

## Interaction inventory

| Area | Windows | Android |
|---|---|---|
| Context menu | Right-click on notes, folders, tabs, and the editor | Long-press, bottom sheet |
| Menu look | One `ContextMenu` component: interface text (`ui.body`), an icon per action, dividers between groups (create, change, delete), compact rows (row height), Delete in the danger color with its word and icon. Menus from the vault switcher share the row look through the menu theme. | The same component at touch density |
| Drag-and-drop | Note to folder; tab reorder; tab to split | Not in M3.5 |
| Search panel | In the sidebar, `Ctrl+Shift+F`; titles and text (M4) | Full-screen search from the top bar |
| Quick open | `Ctrl+O` or `Ctrl+P`, floating | The search screen |
| Shortcuts | Documented map, shown in menus | Hardware keyboard gets the same map where it applies |

Shortcut map (Windows), settled in slice 6. Every binding is a command in the workspace (`WorkspaceKeys` holds the keys), so the same list drives the keys, the hints in menus, and the command palette:

| Keys | Command |
|---|---|
| `Ctrl+Shift+P` | Command palette |
| `Ctrl+O` or `Ctrl+P` | Quick open: find a note by title |
| `Ctrl+Shift+F` | Search notes in the sidebar |
| `Ctrl+F` | Find in the open note (`Enter`/`F3` next, `Shift+Enter`/`Shift+F3` previous, `Esc` closes) |
| `Ctrl+N` / `Ctrl+Shift+N` | New note / New folder (in the selected folder) |
| `F2` | Rename the open note, or the selected entry |
| `Ctrl+S` | Save now |
| `Ctrl+E` | Switch between reading and editing |
| `Ctrl+W` | Close tab |
| `Ctrl+Tab` / `Ctrl+Shift+Tab` (or `Ctrl+PgDn` / `Ctrl+PgUp`) | Next / previous tab |
| `Ctrl+Shift+T` | Reopen closed tab |
| `Ctrl+\` / `Ctrl+Shift+\` | Split right / Split down |
| `Ctrl+B` | Show or hide the sidebar |
| `Ctrl+Shift+B` | Show or hide backlinks |
| `Ctrl+,` | Open settings |
| `Esc` | Leave Settings, an inline field, or a menu |
| `[[` in a note, then `Up`/`Down`, `Enter` or `Tab`, `Esc` | Suggest notes to link; choose one; write the link; close the list |
| Arrow keys | Move a focused divider |

In the editor: `Tab` / `Shift+Tab` indent and outdent; `Ctrl+X`, `Ctrl+C`, `Ctrl+V`, `Ctrl+A` as usual. A key does nothing when its command cannot run (no tab open, no vault).

## Implementation notes

- Tokens live in `lib/design/`: `PlumoColors`, `PlumoTypography`, and `PlumoDensity` are theme extensions; `Space`, `Radii`, `Strokes`, and `PlumoMotion` are constants; `buildPlumoTheme` configures `material_ui`'s component themes from them, so stock widgets pick up the look and custom widgets read tokens directly. Ripples are off; hover and press are tints, and keyboard focus draws a ring.
- Density follows the platform: compact on Windows, touch on Android.
- `test/design/token_usage_test.dart` fails when a file outside `lib/design/` writes a color, font size, radius, spacing value, or icon of its own. Files not yet converted are listed in the test with the slice that converts them.
- The theme choice (System, Light, Dark) is in Settings and stored in `settings.json` in app support storage: versioned JSON written atomically. A damaged file is renamed aside and the defaults are used; a file from a newer version is left untouched and changes are not saved for the session.
- Custom widgets are expected for the tab bar, split view, tree rows, and status bar. Dialogs, menus, text fields, and scrolling keep using `material_ui` widgets, restyled.
- Before writing a split view, check whether a maintained package fits; a dependency needs the owner's approval as usual.
- Golden tests are optional and limited to a few token-driven components; behavior is covered by widget tests.

## Open points for iteration

- Accent hue and how warm the neutrals are.
- Whether the document font should differ from the interface font.
- Whether the side panel is in the first pass or waits for M4.
- Tab behavior on narrow windows.
