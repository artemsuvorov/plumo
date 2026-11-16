# 17 — Visual Design System and Workspace UX

This document is the design brief for milestone M3.5 (`docs/09-milestones.md`). It records the direction the owner set, an initial concept proposed for iteration, and the rules the implementation must follow. The concept values (exact colors, sizes) are a starting point: change them freely while iterating. The rules (tokens, contrast, no hardcoded values) are meant to hold.

A static prototype of the concept is in `docs/design/workspace-concept.html`. Open it in a browser; it has a light/dark switch and shows the Windows workspace and two Android screens. It is an HTML drawing, not Flutter code, and nothing in the app is generated from it.

## Direction

References (`docs/refs/`), each for one quality only:

| Reference | Take | Leave |
|---|---|---|
| Obsidian (`obsidian.jpg`) | Workspace architecture: tabs, tab groups, horizontal and vertical splits, panes the user arranges. | Its density of chrome: a toolbar row per pane, an icon ribbon, saturated accent borders. |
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

Tokens are semantic roles. The values are the first proposal.

### Color roles

| Role | Light | Dark | Use |
|---|---|---|---|
| `canvas` | `#FCFCFB` | `#17171A` | Editor and document background |
| `chrome` | `#F5F5F3` | `#1C1C20` | Sidebar, tab bar, status bar |
| `raised` | `#FFFFFF` | `#232328` | Menus, dialogs, palette |
| `hover` | `#ECECE9` | `#26262C` | Row and control hover |
| `selected` | `#E6E4F5` | `#2D2A3D` | Selected row, active item |
| `border` | `#E4E4E0` | `#2B2B31` | Hairlines and control outlines |
| `text` | `#1E1E22` | `#E7E7EA` | Primary text |
| `textMuted` | `#63636B` | `#A0A0AA` | Secondary text, inactive tabs |
| `textFaint` | `#8E8E96` | `#6F6F7A` | Hints, syntax markers, metadata |
| `accent` | `#6A4BC4` | `#B49CF2` | Links, focus ring, active marker |
| `danger` | `#C0392B` | `#F0857A` | Destructive actions, failed saves |
| `warning` | `#9A6700` | `#E3B341` | Changed on disk, conflicts |
| `success` | `#2E7D4F` | `#6CC495` | Saved, up to date |
| `codeBg` | `#F1F1EE` | `#202025` | Code blocks and inline code |

The accent is a muted plum, a nod to the name. It is the only hue in the interface besides the three status colors, which always appear with an icon or a word.

Contrast: `text` on `canvas` and `textMuted` on `chrome` must meet WCAG AA (4.5:1); `textFaint` is for non-essential text only. Verify the final values with a contrast checker during M3.5; the table above has not been measured.

### Typography

| Token | Font | Size / line height | Weight | Use |
|---|---|---|---|---|
| `ui.small` | Inter | 12 / 16 | 400 | Status bar, metadata |
| `ui.body` | Inter | 13 / 20 | 400 | Rows, tabs, menus (desktop) |
| `ui.bodyTouch` | Inter | 15 / 22 | 400 | Rows and menus (Android) |
| `ui.label` | Inter | 11 / 16, wide tracking | 600 | Section labels |
| `ui.title` | Inter | 14 / 20 | 600 | Dialog and panel titles |
| `doc.body` | Inter | 16 / 26 | 400 | Document text |
| `doc.h1` | Inter | 28 / 36 | 700 | |
| `doc.h2` | Inter | 22 / 30 | 650 | |
| `doc.h3` | Inter | 18 / 26 | 600 | |
| `doc.h4`–`h6` | Inter | 16 / 26 | 600 | h5 and h6 use `textMuted` |
| `doc.code` | JetBrains Mono | 14 / 22 | 400 | Code blocks, inline code, Source mode |

- Document measure: at most 720 logical pixels wide, centered in its pane, with 24 px side padding on narrow panes.
- Paragraph spacing 12; a heading has 28 above and 8 below; list items 4 apart.
- Respect the system text scale; sizes above are at scale 1.0.
- Font choice is D-15 in `docs/12-open-decisions.md`: bundling fonts makes Windows and Android identical at the cost of a few megabytes. A serif document font is a possible later option, not part of the first pass.

### Spacing, shape, elevation, motion

- **Spacing scale:** 2, 4, 8, 12, 16, 24, 32, 48. Nothing in between.
- **Radii:** 4 (rows, chips, inline code), 6 (buttons, inputs, tabs), 8 (menus, code blocks), 12 (dialogs, palette, sheets). "Slightly rounded": nothing is a pill except toggles.
- **Control heights:** desktop 28 (rows, buttons, tabs 32); touch 48 for rows and at least 44 for any target.
- **Borders:** 1 px `border`. Focus ring: 2 px `accent` with a 1 px gap, always visible for keyboard focus.
- **Elevation:** two levels only. Flat for everything in the layout; one soft shadow for floating surfaces.
- **Motion:** 120 ms for hover and selection, 180 ms for panels and sheets, standard easing. No motion when the system asks for reduced motion.

### Icons

Outline icons with one stroke weight (1.5 px at 16 px), 16 px on desktop and 20–24 px on touch, colored `textMuted` and `text` when active. One icon family for the whole app (D-15).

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

- **Sidebar** (resizable, collapsible, 220–360 px): vault switcher, search field, new-note button, folder tree with notes. It replaces the pushed vault browser on wide windows.
- **Main area:** a tree of splits whose leaves are tab groups. A split is horizontal or vertical and has a draggable divider. A tab group shows one note at a time.
- **Tabs:** 32 px high, title plus a dot when unsaved; close on hover or middle click; reorder by dragging; drag to another group or to a pane edge to create a split.
- **Note pane:** a thin header (breadcrumb path, mode switch, overflow menu) and the document. No toolbar row per pane beyond that.
- **Side panel** (optional, right, resizable): outline in M3.5; backlinks arrive with M4.
- **Status bar** (24 px): save state in words with an icon, sync state later, word count, mode.
- **Command palette** and **quick open** are centered floating surfaces; the search panel occupies the sidebar.

Rules that protect M2 behavior:
- One `NoteDocument` per note path. Two tabs or panes on the same note share it, so edits appear in both and there is one autosave.
- Panes hold the document through reference-counted leases. Each pane has its own text controller, so caret, selection, and scroll are per pane while the text is shared. Releasing the last lease flushes the document; if that save fails, the document stays open with its unsaved text and the failure is shown, it is not disposed.
- Rename, move, and delete retarget or close every tab showing the affected notes, with the same unsaved-changes warnings as in M2.
- Layout (splits, tabs, sizes, active tab) is persisted per vault in app support storage, never in the vault, as versioned JSON written atomically. A note that no longer exists is dropped from the restored layout without an error. A corrupt file, or one written by a newer version of the app, is not overwritten silently: the app starts with a default layout and keeps the unreadable file aside.
- Divider resizing and tab switching are available from the keyboard.

Narrow windows (under about 720 px wide): the sidebar becomes an overlay and splits collapse to the active tab group.

## Android

Android keeps single-column navigation. It gets the same tokens and components at touch density, not the desktop workspace.

- **Vault browser:** a top bar with the vault name (tap to switch), search, and overflow; a list of folders and notes with 48 px rows; a single compact "new note" button in the bottom bar rather than a floating action button.
- **Note screen:** top bar with back, title, the edit/read switch, and overflow. Reading and editing are two states of this screen (M3).
- **Editing toolbar:** a single row above the keyboard with the most used actions (heading, bold, italic, list, checkbox, link, undo, redo); it scrolls horizontally and never covers the caret line.
- **Menus:** long-press opens a bottom sheet with the same actions as the desktop context menu.
- **Back:** always goes up one level: note to folder, folder to parent, root to vault list. An unsaved-changes prompt appears only when a save has failed.
- Recently opened notes replace tabs. Splits do not exist on phones; tablets are out of scope for M3.5.

## Interaction inventory

| Area | Windows | Android |
|---|---|---|
| Context menu | Right-click on notes, folders, tabs, and the editor | Long-press, bottom sheet |
| Drag-and-drop | Note to folder; tab reorder; tab to split | Not in M3.5 |
| Search panel | In the sidebar, `Ctrl+Shift+F`; titles only until M4 | Full-screen search from the top bar |
| Quick open | `Ctrl+O` or `Ctrl+P`, floating | The search screen |
| Shortcuts | Documented map, shown in menus | Hardware keyboard gets the same map where it applies |

Initial shortcut map (Windows): `Ctrl+N` new note, `Ctrl+O` quick open, `Ctrl+W` close tab, `Ctrl+Tab` next tab, `Ctrl+E` toggle edit and read, `Ctrl+\` split right, `Ctrl+B` toggle sidebar, `Ctrl+Shift+P` command palette, `Ctrl+S` save now, `F2` rename. Final bindings are settled during M3.5.

## Implementation notes

- Tokens are a small set of immutable Dart classes exposed through theme extensions, with `material_ui`'s theme configured from them, so existing Material widgets pick up the look and custom widgets read tokens directly.
- Custom widgets are expected for the tab bar, split view, tree rows, and status bar. Dialogs, menus, text fields, and scrolling keep using `material_ui` widgets, restyled.
- Before writing a split view, check whether a maintained package fits; a dependency needs the owner's approval as usual.
- Golden tests are optional and limited to a few token-driven components; behavior is covered by widget tests.

## Open points for iteration

- Accent hue and how warm the neutrals are.
- Whether the document font should differ from the interface font.
- Whether the side panel is in the first pass or waits for M4.
- Tab behavior on narrow windows.
