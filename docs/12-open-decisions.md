# 12 — Open Decisions and Validation Backlog

These are intentionally unresolved. AI agents should not quietly turn them into permanent architectural decisions. Prefer small spikes and record outcomes in an ADR.

## D-01 — Android vault storage mode

**Status: decided by the owner (2026-11-15), recorded in `docs/decisions/ADR-007-app-storage-locations.md`.** Android vaults live exclusively in app-private storage. Export/share functionality may be added later if needed; user-selected SAF directories are not a vault location. Vaults go under `getApplicationDocumentsDirectory()`, app metadata under `getApplicationSupportDirectory()`, and Android Auto Backup is disabled. Export/import or sync must exist before release. The original question and trade-off are kept below for context.

**Question:** Should an Android vault live in app-private storage, a user-selected SAF directory, or support both?

**Trade-off:** app-private storage is simpler and easier for a Git working tree, but less visible to other apps and may be removed on uninstall. SAF user-selected storage is more portable/user-controlled, but it is a document-provider API, not necessarily a normal local path.

**Next action:** prototype SAF grant, persisted access, recursive file operations, and Git library compatibility on a real Android device. Decide which mode ships first.

## D-02 — One repository per vault vs one repository containing several vaults

**Owner preference:** one repository containing multiple vaults as separate folders may reduce onboarding/remote setup friction.

**Options:**
- A. One Git repository per vault.
- B. One sync workspace/repository containing several vault subdirectories.
- C. Support both, with B as a user-selected workspace mode.

**Trade-off:** B simplifies account/repository setup and can synchronize several vaults together, but couples their history, access control, and lifecycle. Existing local vaults need a clear import/move/mapping strategy.

**Next action:** prototype B with a sync root that contains `Personal/`, `Work/`, etc. Do not implement arbitrary subfolder mappings until the basic layout is proven.

## D-03 — Git implementation

**Candidates:** `git2dart` (libgit2 via FFI) and `git_dart` (pure Dart).

**M1 result:** `git2dart` 0.5.6 passed a local init/add/commit/status/reopen smoke test in an Android release build on app-private storage; `Repository.status` omits untracked files. **This is an M5 blocker**: git2dart cannot be adopted until status reports new files (workaround: `statusFile()`) and the regression tests pass. See "Status bug (M5 blocker)" in `docs/spikes/M1-git2dart-android-smoke.md`.

**Next action:** perform the M5 proof of concept on Windows x64 and Android arm64. Record package version, license, release build size, Git interoperability, credential callback support, TLS behavior, merge/conflict APIs, performance, and maintenance health.

## D-04 — GitHub auth model

**Question:** GitHub OAuth App vs GitHub App vs auth broker.

**Constraints:** native binaries are public clients; no client secret can be kept confidential. Secure external-browser login and PKCE where supported. Repository creation for private repos may require broad permissions.

**Next action:** inspect current GitHub docs and test the least-privilege flow that permits repository listing/creation and Git HTTPS transport. Clearly disclose requested permissions. Do not create a backend unless required by the chosen security model.

## D-05 — OAuth callback strategy

**Question:** What callback mechanism works reliably on Windows and Android?

**Options to investigate:** desktop loopback redirect; Android verified HTTPS App Link or provider-supported custom URI callback; device flow as a fallback only if justified.

**Next action:** prototype full browser authorization round-trip on both platforms before UI polish.

## D-06 — Markdown editor package vs custom source editor

**Timing:** Markdown renderer/editor package selection is deferred until M3. Do not add a Markdown rendering dependency earlier.

**Question:** Use an existing Flutter editor package or build a thin source editor around Flutter text editing primitives?

**Trade-off:** an existing package may accelerate syntax highlighting, formatting, and preview, but may constrain selection, mobile keyboard, undo/redo, or source preservation.

**Next action:** prototype editing a large Markdown file, selection, undo/redo, find, syntax highlighting, and preview update. Do not implement a rich-text block editor unless a concrete need emerges.

## D-07 — Metadata convention

**Question:** YAML front matter, inline tags, or both?

**Provisional direction:** allow plain Markdown without metadata; support front matter if useful; preserve unknown fields. Decide title/tag precedence and date format.

## D-08 — Note identity and link rename semantics

**Timing:** must be decided before M4 implementation starts.

**Question:** Are notes identified by file path/title, embedded stable ID, or a hybrid?

**Trade-off:** embedded IDs help rename/move tracking but add metadata to files; path/title lookup is portable but ambiguous with duplicate names.

**Next action:** define link lookup and rename behavior using test fixtures before creating a large vault index.

## D-09 — Search engine

**Provisional direction:** SQLite FTS5 via Drift or direct SQLite. Search index is disposable.

**Next action:** benchmark a modest and a large sample vault; verify FTS extension availability and release behavior on both platforms.

## D-10 — Automatic sync timing

**Provisional direction:** manual sync first. Add autosync only after correctness and retry behavior are established.

**Next action:** measure Android background limitations and decide whether app-resume plus debounce is sufficient.

## D-11 — Assets and attachments

**Question:** When to support images/PDFs and how to reference/sync them?

**Provisional direction:** `Assets/` folder and relative Markdown links; do not add binary attachment complexity to the first text-only slice.

## D-12 — Graph view

**Status:** optional, post-MVP. Derived from links; no separate graph database needed initially.

## D-13 — Concurrent-append ordering and merge scope

**Owner preference:** if two devices append different lines to the same note at EOF, ideally retain both additions automatically.

**Provisional direction:** add a backend-independent three-way `MergeEngine`. After standard non-overlapping merges are reliable, add a strict concurrent-append rule that only applies when both local and remote files preserve the common base byte-for-byte as a prefix. Use a deterministic order across clients; Git committer timestamps may be a best-effort hint, not a reliable global clock. Use stable revision identifiers as tie-breakers. Ambiguous edits remain conflicts.

**Questions to settle with fixtures:** trailing newline behavior, LF/CRLF normalization, independently appended identical lines, timestamp skew, and whether commit time is acceptable as the first ordering heuristic.

**Next action:** implement property/unit tests before the append rule. Compare outputs with the merge initiated from either side. Do not use Git's built-in `union` driver as the product policy because its documented line ordering may be random.

## Decision process

For each decision:
1. State the question and constraints.
2. List two or three viable options, not ten speculative ones.
3. Build a narrow spike if platform/package behavior is uncertain.
4. Evaluate maintenance, portability, UX, security, and migration cost.
5. Choose the smallest sufficient option.
6. Write or update an ADR and implement a vertical slice.
