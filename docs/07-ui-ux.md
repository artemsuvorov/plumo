# 07 — UI/UX Direction

## Desired feel

The app should feel like a focused, polished personal knowledge tool, taking inspiration from the clarity and utility of Obsidian and the approachable organization of Notion. It should not imitate either product pixel-for-pixel or inherit feature complexity that is outside scope.

Prioritize:
- low-friction note creation and navigation
- clean typography and readable Markdown
- calm visual hierarchy
- clear save/sync status
- fast search
- minimal modal friction
- predictable behavior across Windows and Android

Use a cohesive design system (spacing, typography, color roles, surfaces, icons, interaction states). Do not style every platform identically at the expense of usability.

The visual direction, the design tokens, and the workspace model (tabs, splits, panels) are in `docs/17-visual-design-and-workspace.md` and are built in M3.5. In short: Obsidian for workspace flexibility, Linear for compact and polished controls, Craft for document typography; modern, understated, slightly rounded, restrained in color, and economical with space. Avoid stacks of cards, gradients, and stock Material styling.

## Platform-aware composition

Share domain logic and most components, but use responsive/adaptive layouts:

### Windows
- Persistent navigation pane / folder tree.
- Main editor/preview area.
- Optional right-side backlinks/outline pane.
- Tabs or recent-note navigation may be useful.
- Keyboard shortcuts for new note, search, save, navigation, and in-note find.
- Context menus and drag/drop can be added after core functionality works.

### Android
- Single-column primary navigation with clear back behavior.
- Folder browsing and note list suited to touch.
- Editor controls reachable with keyboard open.
- Avoid assuming hover, right-click, or large-screen dimensions.
- Sync status should remain visible but not consume disproportionate screen space.
- Support system back navigation and activity/process recreation.

On larger Android screens/tablets, adaptive multi-pane layouts can be considered later.

## Main application areas

1. **Vault switcher / home:** recent vaults, create/open, sync state.
2. **Vault browser:** folder list/tree and notes.
3. **Note editor:** Source, Reading, and Live Preview modes; split source and preview on desktop.
4. **Search:** global results and in-note find.
5. **Backlinks / outline:** contextual navigation around the current note.
6. **Settings:** appearance, editor behavior, vault settings, account and sync configuration.

Do not implement all panes immediately. The workspace shell (sidebar, tabs, splits, resizable panels) is M3.5 work; until then the M2 push navigation stays.

## Editor experience

MVP should make Markdown pleasant to edit rather than attempting a full rich-text block editor.

### Editor modes

A note is shown in one of three modes (M3). All three work on the same source text and the same open document, so autosave, save state, and external-change notices do not depend on the mode.

- **Source:** the raw Markdown, every character visible, with light syntax styling. The mode of record: anything can be edited here.
- **Reading:** rendered Markdown, read-only, selectable. Links can be followed.
- **Live Preview:** editable text with formatting rendered inline. Syntax markers are de-emphasized or hidden away from the caret and visible on the line being edited. What is typed here is stored exactly as it would be in Source.

Rules:
- Switching modes never changes the file and never loses unsaved text, the undo history, or (approximately) the scroll position.
- The mode is remembered per note for the session; the default mode for new and reopened notes is a setting (initially Live Preview once it exists, Source before that).
- Windows: one control in the note header and a keyboard shortcut cycle edit and read. Source beside Reading for the same note is done with a split panel (M3.5).
- Android: an editing screen (Source or Live Preview) and a Reading screen, with one clearly visible control to switch. Opening a note from the browser shows Reading when the note has content and editing when it is empty.
- Syntax that Reading or Live Preview does not support is shown as literal text.

Preserve the source exactly unless the user edits it. Rendering should not rewrite the note. Ensure text selection, cursor behavior, soft keyboard behavior, undo/redo, and large-note performance are tested.

## Sync UX

Use plain language:
- Not connected
- Changes saved locally
- Syncing…
- Up to date
- Offline — will sync later
- Sign-in required
- Conflict needs attention

Provide a manual Sync action. Do not display Git internals in the primary UI. Advanced diagnostics may show remote name, branch, last sync, commit hash, and raw error detail.

## Accessibility and usability

- Respect OS text scaling where practical.
- Use semantic labels for controls.
- Provide adequate contrast in light and dark themes.
- Keyboard navigation must be considered on Windows.
- Touch controls must have appropriate target sizes on Android.
- Do not rely on color alone to indicate save/sync state.
- Ensure external links are recognizable and opened safely.
