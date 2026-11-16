# 04 — Architecture

## Architectural intent

Use the development methodology in `docs/15-development-methodology.md` and the test policy in `docs/10-testing-quality.md` as companion guidance. The architecture should make important domain rules testable and isolate risky platform/external boundaries, but it must not grow abstractions solely to satisfy a diagram.

Keep the product local-first and testable, share most application logic between Windows and Android, and isolate the platform-specific parts that are genuinely different. Use a pragmatic layered architecture with feature-oriented organization. Do not add abstractions merely to satisfy a diagram.

Flutter's current architecture guidance recommends separation of UI and data layers, view/view-model separation, repositories, services, dependency injection, and unidirectional data flow. Treat these as useful guidance, not a requirement to reproduce a large enterprise architecture.

## High-level dependency direction

```text
Presentation (Flutter views/widgets)
        |
        v
Feature state / ViewModels / controllers
        |
        v
Application services / coordinators
        |
        v
Repositories and domain-facing ports
        |
        v
Infrastructure adapters
  - Windows filesystem
  - Android app-private storage (same local filesystem adapter)
  - Markdown parser/renderer
  - Local index database
  - Git implementation
  - Hosting provider API
  - OAuth and secure credential storage
```

Dependencies should point inward. Domain models and application rules must not depend on Flutter widgets, GitHub-specific DTOs, or concrete platform path types.

## Proposed feature areas

- `vaults`: vault discovery, creation, opening, recent vaults, registration.
- `notes`: note lifecycle, editor state, autosave, note metadata.
- `navigation`: folder tree, tabs/recent notes, internal link navigation.
- `markdown`: Markdown parsing/rendering, wiki-link syntax, URI policy.
- `links`: link resolution, backlinks, unresolved links, rename/move updates.
- `search`: indexing, querying, snippets, in-note find.
- `sync`: sync workspace, sync coordinator, revision/base tracking, merge engine, conflict state and recovery.
- `accounts`: provider auth, token refresh/revocation, secure storage.
- `settings`: theme, editor settings, per-vault preferences.
- `workspace`: tabs, tab groups, splits, panel sizes, and their persisted layout (M3.5). Layout state is app metadata and lives outside every vault.
- `design` (`lib/design/`): design tokens and themes shared by all features (M3.5). Feature widgets read tokens; they do not define colors, sizes, or radii.

Do not create all feature directories and interfaces before there is code that needs them. Start with the smallest sensible structure and evolve it.

## Main responsibilities

### Presentation

- Displays state and forwards user intent.
- Owns layout, interaction affordances, navigation, and platform-adaptive composition.
- Does not perform filesystem I/O, parse Git output, call provider APIs, or store credentials directly.

### View models / feature controllers

- Expose immutable or well-defined observable state to views.
- Handle user events and call application services/repositories.
- Map domain errors into actionable presentation states.
- Keep widget code thin.

### Application services / coordinators

Examples:
- `VaultService`: create/open/close/validate vaults.
- `NoteService`: note lifecycle and save coordination.
- `LinkIndexService`: update and query link/backlink index.
- `SearchService`: index and search orchestration.
- `SyncCoordinator`: orchestrate synchronization state machine.

Avoid creating a service for every trivial method. A coordinator should encapsulate a real multi-step workflow.

### Repositories

Repositories are the application-facing sources of truth for data access. They coordinate lower-level storage/index components and provide stable interfaces to the rest of the app.

Potential repositories:
- `VaultRepository`
- `NoteRepository`
- `SearchIndexRepository`
- `SyncWorkspaceRepository` (if persisted workspace configuration needs a repository)

### Infrastructure adapters

Concrete implementations for filesystem/document providers, SQLite, Git, GitHub REST API, OAuth callback handling, and secure credential storage. These are replaceable implementation details and should be tested independently.

## Key abstractions (conceptual, not a mandate for exact class names)

### File access

Vault content is accessed through a small capability-oriented `VaultStorage` interface that takes vault-relative paths, not raw `dart:io File` objects. Both platforms currently use real filesystem paths (Android vaults are app-private, see ADR-007), but the interface keeps path validation, atomic writes, and traversal prevention in one place and gives tests a seam. It covers operations such as:

- list children
- read file bytes/stream
- write file bytes/stream
- create directory
- rename/move
- delete
- stat/metadata
- retain/revalidate access grant

One `dart:io`-based adapter serves Windows and Android. Avoid designing a universal filesystem API with hundreds of methods.

### Markdown

Separate source text from rendered output. Markdown parsing should produce a representation that can be traversed for headings, links, tags, and rendering. Wiki-link parsing/resolution should be an extension around the chosen Markdown parser rather than entangling file I/O with widgets.

The parser is used through an adapter that returns an app-owned document model (blocks and inlines). Parser package types do not appear in widgets, view models, or the index, so the renderer, the link index, and the outline share one model and the parser stays replaceable. The three editor modes (Source, Reading, Live Preview) are views of one `NoteDocument`; a mode never owns a second copy of the text.

### Indexing

Index is derived from note files. It should support incremental updates and a full rebuild. Use file identity/path plus content hashes or modification metadata to avoid unnecessary work, but never rely on timestamps alone for correctness.

### Synchronization and merging

Separate:
1. `SyncCoordinator`: high-level state machine and policy.
2. `SyncBackend` / backend adapter: retrieve remote changes, expose revision/base information where supported, and conditionally publish changes.
3. `MergeEngine`: backend-independent comparison of base/local/remote snapshots; returns a safe merged result or a conflict description.
4. `ConflictRecoveryService`: preserves versions and safely applies/resumes resolutions.
5. `GitRepositoryAdapter`: local Git repository operations for the first backend.
6. `RemoteHostingProvider`: provider API operations such as repository listing/creation and repository metadata.
7. `AuthenticationProvider`: user authorization and credential lifecycle.

Do not conflate Git transport with GitHub repository provisioning. A generic Git remote can be synchronized without GitHub; GitHub API calls are only needed for GitHub-specific management. Do not put append-merge rules in the editor or make them Git-only. See `docs/16-conflict-resolution.md`.

A safe three-way merge requires common-base content. Git can normally obtain that from commit history. A non-Git backend must expose version history or the app must retain the last successfully synchronized base snapshot. A current ETag alone is not sufficient to reconstruct a base.

## Suggested state model

Expose stable states rather than leaking implementation exceptions:

```text
VaultState: closed | opening | open | access_lost | error
SaveState: clean | dirty | saving | saved | failed
SyncState: disabled | unconfigured | idle | checking | fetching | merging
           | awaiting_resolution | committing | pushing | synced | auth_required
           | offline | failed
```

The exact enum/state representation can evolve. A state machine is preferable to scattered booleans once sync behavior becomes non-trivial.

## Local database policy

A local SQLite database is acceptable for:
- search index
- backlinks/link graph index
- recently opened notes
- cached metadata and UI preferences
- sync status/cache data

The database is not the canonical store for Markdown note bodies. It must be possible to delete/rebuild derived indexes without losing notes.

## Storage implementation requirements

These are requirements for the vault storage implementation (M1 onward), not optional guidance:

1. **Per-vault serialized write queue.** Every mutation of a vault's files (editor autosave, create/rename/move/delete, link rewrites, sync apply, conflict resolution) goes through a single serialized write queue owned by that vault. No component writes vault files directly. A sync snapshot takes a barrier on the queue so that no write can interleave with it.
2. **Application metadata lives outside the vault.** App-managed state (vault registry, access descriptors, indexes, sync base snapshots, conflict records, per-vault settings) is stored in app-owned storage keyed by the app-generated vault ID. The vault tree contains only user content (Markdown notes and assets); the app does not create a metadata directory inside it, so app state never appears in the synced files.
3. **Storage roots.** Vaults and Markdown files live under `getApplicationDocumentsDirectory()`; app-managed state lives under `getApplicationSupportDirectory()`. See ADR-007.

## Concurrency and responsiveness

- Never block the UI isolate with long Git operations, directory walks, or large indexing jobs.
- Use async I/O and isolates/native worker mechanisms where needed.
- Serialize writes to the same note or protect them with a clear concurrency policy.
- Ensure editor autosave and synchronization do not race and overwrite one another.
- Define a consistent snapshot/locking strategy before Git commit/push when files can change during sync.

## Error model

Use typed/domain-level failures for meaningful conditions: access revoked, file unavailable, duplicate name, parse/index error, authentication expired, remote unavailable, merge conflict, unsupported remote, disk full, and cancellation. Preserve underlying details for logs/diagnostics while presenting concise explanations to users.

## Avoid these patterns

- Calling `File(path)` directly from widgets or domain objects.
- Putting all logic in one global singleton.
- A giant `SyncService` that mixes OAuth, Git, GitHub REST, file writes, and UI state.
- A generic plugin framework for hypothetical storage/sync providers.
- Storing note contents only in SQLite.
- Letting Git-specific concepts become part of the note editor's public model.
