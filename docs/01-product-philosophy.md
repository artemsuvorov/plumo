# 01 — Product Philosophy

## 1. Local-first, not cloud-dependent

A vault must remain usable without an account, network connection, or synchronization provider. Creating, opening, reading, editing, renaming, and deleting notes should work locally.

Network access is an enhancement for replication and backup, not a prerequisite for the basic product.

## 2. Markdown-first and file ownership

Markdown files are the canonical representation of note content. The user should be able to inspect, copy, back up, edit, and migrate them without this application.

The app may maintain indexes, caches, settings, and derived metadata in a local database. Such data must be disposable/rebuildable. Never make the database the only storage location for note bodies.

Use common Markdown syntax as the baseline. App-specific conventions such as `[[Wiki Links]]` are acceptable when they remain plain text and degrade reasonably in other editors.

## 3. Built-in synchronization is a primary product feature

Synchronization should be a first-class feature in the app, not a tutorial that tells the user to install another utility. The ideal onboarding flow is:

```text
Create/open vault
  -> Enable Sync
    -> Sign in to a supported provider
      -> Create or select a remote sync workspace
        -> Initial sync
          -> Sync status is visible in the app
```

Manual synchronization via a single button is sufficient initially. Automatic sync can be added once reliability, retry behavior, and background execution constraints are understood.

## 4. Friendly UI over exposing implementation details

Use concepts familiar to note-taking users: vault, note, folder, link, tag, search, sync, account, conflict. Avoid making users understand Git branches, rebases, remotes, commits, or object databases for ordinary workflows.

Advanced details may be available in diagnostics or settings, but should not be required for normal use.

## 5. Offline editing and eventual consistency

Users can edit on one device while offline and sync later. The system should preserve work and explain when remote changes cannot be merged automatically.

The initial consistency model is eventual consistency, not live collaborative editing.

## 6. Focused scope

The project should implement the subset of Obsidian-like functionality that provides high daily value:
- Markdown source editing and rendered preview.
- Vaults and folders.
- Internal links and backlinks.
- External links.
- Search across notes and within a note.
- Tags.
- Reliable local persistence and sync.

Graph visualization is optional. Plugin architecture, real-time collaboration, canvas-like workspaces, advanced databases, and a broad community ecosystem are not required.

## 7. Maintainable engineering, not speculative enterprise architecture

The code should be decoupled and easy to test, but avoid premature generalization. Abstract real boundaries (platform filesystem, remote sync, authentication, search index, Markdown parsing) where substitution or testing justifies it. Do not build an elaborate plugin system or a generic framework for hypothetical providers.

## 8. Rapid iteration

Deliver a working application in small increments. A feature is not “done” when its classes compile; it is done when an end-to-end workflow works on the target platform and has tests for critical behavior.

Prefer a thin vertical slice over a large horizontal foundation. Validate risky assumptions with spikes before building dependent features.
