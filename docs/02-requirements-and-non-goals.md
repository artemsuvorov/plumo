# 02 — Requirements and Non-Goals

## Priority definitions

- **P0 — MVP requirement:** needed for the first genuinely usable release.
- **P1 — important follow-up:** valuable but should not block the first local workflow.
- **P2 — optional/later:** only implement after core reliability is proven.
- **Out of scope:** do not spend time on it unless the owner explicitly reopens the decision.

## Functional requirements

| ID | Requirement | Priority | Notes |
|---|---|---:|---|
| FR-01 | Create a vault | P0 | A vault is a logical collection of notes rooted in a directory or document tree. |
| FR-02 | Open/reopen multiple vaults | P0 | Remember recent vaults and platform-specific access grants. |
| FR-03 | Create, read, update, rename, and delete notes | P0 | Notes are `.md` files. Confirm destructive operations where appropriate. |
| FR-04 | Create and organize folders | P0 | Preserve ordinary directory hierarchy. |
| FR-05 | Markdown source editing | P0 | Source text remains canonical. |
| FR-06 | Markdown preview/rendering (Reading mode) | P0 | Common Markdown; document unsupported extensions. Rendering never changes the file. |
| FR-21 | Live Preview editing | P1 | Inline rendered formatting while editing; stores exactly what Source mode would. M3. |
| FR-22 | Workspace: tabs, splits, resizable panels | P1 | Windows first; Android keeps single-column navigation. M3.5. |
| FR-23 | Light and dark themes | P1 | One token-based design system for both platforms. M3.5. |
| FR-07 | Save edits reliably | P0 | Debounced autosave plus explicit save state; avoid data loss on lifecycle changes. |
| FR-08 | External links | P0 | HTTP(S) links open using the platform handler; validate URI schemes. |
| FR-09 | Internal wiki links | P0 | Support `[[Note]]` and a documented resolution policy. |
| FR-10 | Backlinks | P0/P1 | Derived index; keep consistent after edits, rename, move, and delete. |
| FR-11 | Search across vault | P0 | Search title and note content; show useful excerpts. |
| FR-12 | Search within current note | P0 | Find next/previous, match count, clear highlight. |
| FR-13 | Tags | P1 | Prefer conventional Markdown-compatible representation, e.g. front matter and/or inline tags. |
| FR-14 | Built-in manual sync | P0 for synced MVP | A visible Sync action and understandable sync states. |
| FR-15 | GitHub account authorization | P0 for GitHub sync | Browser-based secure authorization; no embedded client secret. |
| FR-16 | Create/select remote repository/workspace | P0 for GitHub sync | Repository provisioning through provider API or connect existing remote. |
| FR-17 | Detect and report sync conflicts | P0 for safe Git sync | No silent data loss; user-readable resolution. |
| FR-18 | Automatic/background sync | P1 | Add only after manual sync is reliable and platform constraints are tested. |
| FR-19 | Graph view | P2 | Optional visualization derived from links. |
| FR-20 | Images/attachments | P1/P2 | Keep assets as ordinary files and define relative link handling before implementation. |

## Non-functional requirements

- **Reliability:** no silent note loss; atomic or recoverable writes where possible.
- **Portability:** user-created note content should remain plain Markdown and common assets.
- **Performance:** large vaults must not freeze the UI during indexing, parsing, or sync.
- **Security:** tokens stored in platform-secure storage; never log credentials; validate external URLs.
- **Privacy:** local notes remain local unless the user explicitly enables a remote provider.
- **Resilience:** app restart, process death, offline state, revoked access, and interrupted sync must be handled.
- **Testability:** domain and sync behavior should be testable without rendering Flutter widgets.
- **Accessibility:** text scaling, keyboard navigation on desktop, semantics, sufficient contrast, touch targets on mobile.

## Explicit non-goals for initial release

- Real-time multi-user editing, presence indicators, live cursors, CRDTs, or Operational Transformation.
- Plugin marketplace or arbitrary third-party plugin execution.
- A web-first product.
- A proprietary cloud note format.
- Notion-style relational databases or collaborative workspaces.
- Full Obsidian feature parity (Canvas, Dataview, community plugin compatibility, etc.).
- Complex team roles, enterprise SSO, admin console, or public sharing.

## MVP acceptance criteria

The MVP is not complete until all of the following are demonstrated:

1. On Windows, a user can create/open a vault, create folders and Markdown notes, edit, close, reopen, and retain content.
2. On Android, the user can create/open a vault and reliably read/write files through the chosen storage mechanism after app restart.
3. A note can link to another note and the destination can be opened from the link.
4. The application can find a note by title/content and find text within the open note.
5. Backlinks are correct after editing and renaming notes, or the known MVP limitations are explicit and tested.
6. A local vault remains fully usable with networking disabled.
7. The user can authorize a GitHub account, create or select a remote sync target, and complete an initial sync without installing a separate Git client.
8. A second device can clone/open the same sync target and receive the notes.
9. A non-overlapping concurrent change merges correctly; an overlapping conflict is detected and never silently discarded.
10. A failed or interrupted sync leaves local note content intact and reports an actionable state.
