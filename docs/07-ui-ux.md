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
3. **Note editor:** Markdown source editing, optional preview or split mode.
4. **Search:** global results and in-note find.
5. **Backlinks / outline:** contextual navigation around the current note.
6. **Settings:** appearance, editor behavior, vault settings, account and sync configuration.

Do not implement all panes immediately. Begin with a simple Windows two-pane layout and Android navigation appropriate to the same feature model.

## Editor experience

MVP should make Markdown pleasant to edit rather than attempting a full rich-text block editor.

Candidate interaction models:
- source editor with syntax highlighting and Markdown shortcuts
- preview mode
- optional split source/preview on desktop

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
