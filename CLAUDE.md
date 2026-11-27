# Agent Instructions — Local-first Notes

Read this file before working in the repository. Then read the specific documentation relevant to the task.

## What we are building

Plumo -- a focused, local-first Markdown knowledge-base application inspired by the useful parts of Obsidian and Notion. It is for personal use first, not an attempt to recreate either product. Initial targets are **Windows and Android**, using **one Flutter/Dart codebase** wherever practical.

The primary product promise is:

> My notes are ordinary Markdown files that I own, can use offline, can open with other tools, and can synchronize from inside this app without installing a separate sync client.

Core requirements: multiple vaults; folder hierarchy; Markdown source editing and rendering; external links; internal wiki links; backlinks; search across notes and within a note; tags; automatic saving; built-in synchronization. Graph view is optional and later. Real-time multi-user collaboration, plugin ecosystem, and web-first delivery are out of scope for the initial release.

## Product and engineering principles

1. **Local-first and offline-first.** Reading and editing local notes must work without network access or an account.
2. **Markdown files are the canonical note content.** Do not move note bodies into a proprietary database.
3. **Files remain portable.** A normal editor should be able to open the note files. Avoid proprietary syntax unless it is clearly optional and documented.
4. **Synchronization is built into the app.** Do not require the user to install Git, Dropbox, Syncthing, OneDrive, or another companion client.
5. **Git is an implementation choice, not the product vocabulary.** The user sees “Sync”, “Connect account”, and understandable conflict UI—not raw Git terminology by default.
6. **Keep UI, application logic, file access, authentication, and synchronization decoupled.** Widgets must not perform filesystem or Git operations directly.
7. **Prefer boring, proven solutions.** Reuse maintained libraries after checking platform support, license, maintenance, and limitations. Do not build frameworks or plugin systems prematurely.
8. **Ship vertical slices.** Every milestone should result in a runnable, testable increment. Prefer short feedback loops to speculative framework building.
9. **Test data safety and domain rules.** Add behavior-focused tests for domain invariants, file mutations, links, search, sync, conflicts, and failure recovery. Test platform adapters on their real targets.
10. **Keep abstractions useful, not generic for their own sake.** Introduce interfaces where a real platform boundary, test seam, or likely substitution exists.
11. **Do not implement real-time collaboration.** Basic concurrent-edit conflict detection and safe automatic merging of clearly compatible changes are enough for the foreseeable future.
12. **Conflict resolution is a first-class subsystem.** Never silently discard a version. Use conservative automatic merging for provably safe cases; preserve both sides and ask the user for ambiguous edits.

## Architecture direction

Use Flutter/Dart. Follow a pragmatic separation between presentation and data/application layers. Prefer feature-oriented organization, repositories/services, dependency injection, and unidirectional state updates. Do not add a large domain/use-case layer unless actual logic complexity warrants it.

Suggested conceptual flow:

```text
Flutter UI
  -> View models / feature controllers
    -> Application services
      -> Repositories / ports
        -> Platform adapters and infrastructure
           - Windows filesystem adapter
           - Android app-private storage (same dart:io adapter, see ADR-007)
           - Markdown parser / renderer adapter
           - Local search index
           - Git synchronization adapter
           - OAuth / credential adapters
```

The logical domain should not depend on Flutter widgets, `dart:io` concrete paths, GitHub APIs, or a particular Git library.

## Important architecture cautions

- Android vaults live exclusively in app-private storage (`docs/decisions/ADR-007-app-storage-locations.md`). User-selected SAF folders are not a vault location. Vaults and Markdown files go under `getApplicationDocumentsDirectory()`; app-managed metadata (registry, indexes, caches, sync state) goes under `getApplicationSupportDirectory()` and never inside a vault. Android Auto Backup is disabled on purpose; it is not a backup solution, and export/import or sync must exist before release.
- Even with real paths on both platforms, keep raw paths inside the storage adapter and composition root. Domain and UI code use vault IDs and relative vault paths.
- On Windows, normal filesystem paths are appropriate. Do not force Windows into an unnecessarily awkward abstraction, but do not let raw paths leak throughout the domain/UI.
- The Git backend is decided: `git2dart` 0.5.6 with `git2dart_binaries` 1.14.1 (libgit2 1.9.7), pinned at exact versions (`docs/decisions/ADR-014-git-backend.md`, accepted 2026-11-22). Only the Git adapter imports it, behind Plumo's own ports (`HistoryReader`, `SyncRepository`, a remote transport); no git2dart type crosses a port. Git calls run on one worker isolate per repository. libgit2's merge, checkout, stash, and rebase are not used: merging is ADR-006's engine, and contents reach the vault only through Plumo's storage. TLS verification stays on. `git_dart` is not adopted for the first release. Implementation is M6's.
- GitHub OAuth for a native app is a public-client security problem. Never ship a client secret. Use an external user-agent and a current provider-supported secure flow (PKCE where supported); validate the exact callback/redirect design separately for Windows and Android.
- The repository layout is decided (`docs/decisions/ADR-015-sync-repository-layout.md`, accepted 2026-11-22):
  - One Git repository per vault. Its Git directory is bare on disk, in the sync area of the app data root, never inside a vault. Plumo attaches the vault as the working tree in memory and always opens a repository by its Git directory.
  - Nothing Git-related is written into a vault. A vault with a `.git` is refused, and there is no `.git` pointer file in the first release.
  - The only exception to "no app data in a vault" is the narrow, versioned `.plumo/` sync metadata (such as `.plumo/vault.json`, the stable vault ID), written only when sync is enabled.
  - The identity check runs before every Git call. Copying a vault gives it a new ID, moving keeps it, and two folders with one ID are never synced silently.
  - Deleting more than half of the tracked notes needs confirmation.
  - Several vaults may share one remote with a branch per vault (`vaults/<vaultId>`). Whether that or one remote per vault is the default is decided in M7, because vaults in one remote share its access permissions.
- **Attachments are local-only until M10** (owner, 2026-11-22). M6 synchronizes Markdown notes and `.plumo/` metadata only. Every other file in a vault stays local, is never committed to Git, and is shown as not synced. Attachment sync is planned as a provider-independent, content-addressed layer beside Git. It is a proposed direction, not an accepted decision (D-11; the evaluation is in `docs/spikes/M5-git-backend.md`). Do not add Git LFS or any other attachment backend before M10.
- Git supports eventual synchronization and textual merges; it does not provide smooth real-time collaborative editing. Do not imply otherwise.
- Do not rely on Git's default merge behavior for every UX case. In particular, simultaneous appends at EOF can conflict; Git's `union` driver can combine lines but does not guarantee a useful order. Follow `docs/16-conflict-resolution.md`.
- Keep conflict policy separate from transport. Build a backend-independent merge contract around base/local/remote snapshots. Git can supply a common base from history; a non-Git backend must provide version history or the app must retain the last common snapshot. If no base is available, do not auto-merge divergent content.
- For safe concurrent appends, only merge when both versions preserve the base exactly as a prefix and the suffixes can be combined without ambiguity. Ordering must be deterministic across devices; timestamps are hints, not a globally reliable clock.
- Search indexes, backlink indexes, and caches are derived data. They must be rebuildable from note files and must never become the only copy of note content.

## Development methodology and testing

Follow `docs/15-development-methodology.md` for the project methodology, `docs/10-testing-quality.md` for testing, and `docs/16-conflict-resolution.md` for merge/conflict behavior. In brief:

- Use pragmatic DDD: clear domain language and explicit domain rules, without enterprise ceremony, CQRS, or event sourcing.
- Organize around features and keep domain/application logic independent of Flutter and infrastructure details.
- Use test-first development for domain invariants, Markdown/link behavior, filesystem mutation, indexing, sync state transitions, merge rules, conflict recovery, and anything that can lose or corrupt user data.
- Use widget tests for important UI behavior and a smaller number of end-to-end tests on Windows and Android.
- Prefer fakes and real temporary resources/local bare Git repositories over excessive mocking or network-dependent tests.
- Run formatter, analyzer, relevant tests, and affected platform builds. Do not claim tests passed unless commands were actually executed.
- Keep CI checks fast; add platform-specific jobs as adapters and workflows arrive.

## How to work

Before changing code:

1. Inspect the actual repository, current package versions, project conventions, and relevant tests.
2. Identify the milestone and the smallest vertical slice that satisfies the request.
3. State assumptions and any meaningful platform/package risk.
4. Propose a concise implementation plan if the task touches multiple files or boundaries.
5. Ask a question only when a missing decision blocks safe progress. Otherwise choose a conservative default, document it, and continue.

During implementation:

- Keep changes scoped to the requested milestone.
- Do not generate a large speculative architecture before a working slice exists.
- Avoid unrelated refactors.
- Keep platform-specific behavior behind explicit adapters.
- Add tests with behavior, especially for file operations, links, search, sync state, and conflict cases.
- Handle errors as user-visible states; do not silently swallow I/O, authentication, or sync failures.
- Avoid blocking the UI isolate with parsing/indexing/Git operations. Use async APIs and isolates/background execution where profiling or API behavior warrants it.
- Do not hardcode secrets, tokens, account identifiers, or machine-specific paths.

After implementation:

1. Run formatter, analyzer, and relevant tests.
2. Build/run on the affected target(s), or clearly state what could not be validated.
3. Summarize files changed, behavior added, tests run, known limitations, and next sensible milestone.
4. Update documentation only where the implementation changes a decision or clarifies a newly discovered constraint.

Git: work on short-lived feature branches, rebase onto `master`, and integrate by fast-forward only. No pull requests or merge commits. See "Git workflow" in `AGENTS.md`. From M2 on, each commit is one coherent, independently understandable change; see "Commit policy" in `AGENTS.md`.

## Decision hierarchy

Use this priority order when instructions conflict:

1. Explicit latest instruction from the project owner.
2. Current source code, tests, and observed platform behavior.
3. Current official platform/provider documentation and verified package documentation.
4. The focused project documents and ADRs.
5. Earlier conversational assumptions or generic best practices.

Treat all documents as working context, not immutable law. Challenge weak assumptions respectfully and explain the trade-off.

## Coding style

- Prefer readable, explicit Dart over clever abstractions.
- Use immutable value objects where they make state safer.
- Keep classes small and single-purpose, but avoid one-class-per-trivial-function ceremony.
- Name things after domain responsibilities (`VaultRepository`, `SyncCoordinator`, `NoteLinkResolver`) rather than low-level implementation details where possible.
- Prefer composition over inheritance.
- Do not introduce a dependency for a tiny helper unless it materially improves correctness or maintenance.
- Keep comments focused on intent, constraints, and non-obvious behavior—not narrating every line.

Also see: @AGENTS.md

## Suggested first action

If the repository is empty, begin with Milestone 0 in `docs/09-milestones.md`: scaffold Flutter for Windows and Android, establish formatting/lints/tests, and prove platform builds. Do not start with GitHub OAuth or a complete editor.
