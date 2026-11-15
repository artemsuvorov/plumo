# 03 — User Workflows

This document describes intended behavior from the user's perspective. It is not a mandate for exact screen layouts.

## 1. First launch

```text
Launch
  -> Welcome / Recent vaults
    -> Create vault | Open existing vault
```

The user must be able to start locally without signing in. Do not require a remote account to create or use a vault.

## 2. Create a vault

1. User chooses “Create vault”.
2. User provides a name and location (or chooses an app-managed location where appropriate).
3. Application creates the directory/metadata needed for a vault.
4. Application opens the empty vault with a clear “Create your first note” affordance.
5. Sync setup is optional and can be deferred.

Vaults are created under the app documents directory (`<documents>/Plumo/<name>/`; see ADR-007). On Android this is app-private storage and is the only vault location: the files are not visible to other apps and are deleted on uninstall until export/import or sync exists.

## 3. Open an existing vault

1. User chooses “Open vault”.
2. Windows: choose a directory using a native directory picker.
3. Android: not applicable in the MVP. Vaults exist only in app-private storage; opening an outside folder would be a later import/export feature (ADR-007).
4. Application validates that the chosen directory can be enumerated/read and, where relevant, written.
5. Application registers the vault and opens it.
6. If the folder later disappears or becomes unreadable (moved, deleted, drive removed), show an unavailable/repair state instead of treating the vault as empty.

## 4. Everyday note workflow

```text
Open vault
  -> Browse folders / search
    -> Open note
      -> Edit Markdown source
        -> Autosave locally
          -> Preview/render updates
```

The editor should never wait for network synchronization. Local save status and sync status are distinct.

Recommended states:
- Saving…
- Saved
- Save failed (with retry/recovery detail)
- Not synced / Local changes pending
- Syncing…
- Synced
- Sync needs attention

## 5. Internal link workflow

A user writes `[[Project Ideas]]` in a note. The app parses the link, resolves it using a documented vault-wide lookup policy, provides an autocomplete/suggestion list while typing where practical, and opens the destination when clicked.

If no destination exists, show an unresolved-link state and offer to create the target note. Do not silently create files simply because a user typed a partial link.

## 6. Backlink workflow

When viewing a note, show notes that link to it. Backlinks are derived from the current Markdown contents. Reindex on note changes and rebuild on startup or when the index is missing/corrupt.

## 7. Search workflow

- Global search is available from a consistent navigation affordance and keyboard shortcut on desktop.
- Search returns matching notes, snippets, and useful context (title/path).
- Results can be filtered by vault or, eventually, tags.
- In-note search is a separate lightweight editor function with next/previous navigation.
- Search results should not require network access.

## 8. Enable synchronization

```text
Vault settings / Sync action
  -> Enable Sync
    -> Select provider (initially GitHub)
      -> Sign in in external browser
        -> Return to app
          -> Create new remote workspace OR connect existing one
            -> Choose scope / destination
              -> Initial upload or download/merge
                -> Synced
```

The application should explain whether remote content will be added, downloaded, or merged before destructive/ambiguous first-sync operations. A newly created empty remote is the simplest first-sync case.

## 9. Routine synchronization

Manual sync is sufficient initially:

1. User presses Sync.
2. App validates authentication and local/remote state.
3. App fetches remote changes.
4. App integrates non-conflicting changes.
5. App commits local changes using the app's configured identity.
6. App pushes local commits.
7. App reports success, no changes, conflict, authentication failure, or network failure.

The exact safe ordering and Git operation sequence must be designed and tested; this outline is a user workflow, not an instruction to blindly execute shell commands.

Automatic sync may later be triggered on app launch/resume, after a debounce period following edits, or on a platform-appropriate schedule. It must not cause unexpected blocking or data loss.

## 10. Conflict workflow

For a conflict, preserve all versions and offer a human-readable comparison. At minimum:
- Keep local version.
- Keep remote version.
- Open a merge/side-by-side editor.
- Save a merged result.

Never silently choose a winner for simultaneous changes to the same note. A simple conflict UI is acceptable; real-time collaboration is not required.

## 11. Multiple vaults and shared sync workspace

The owner is interested in one remote Git repository containing several vaults as separate folders, to reduce setup friction. Model this explicitly as a **sync workspace** that can contain one or more vault roots. The UX should allow:
- Create a new remote workspace.
- Connect to an existing workspace/repository.
- Add a local vault to an existing workspace.
- Choose which remote subdirectory corresponds to a local vault, if that mapping model is supported.

Do not silently mix unrelated vaults or imply that one repository per vault is the only possible arrangement. See the unresolved design decision in `12-open-decisions.md`.
