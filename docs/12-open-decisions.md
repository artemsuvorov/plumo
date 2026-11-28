# 12 — Open Decisions and Validation Backlog

These are intentionally unresolved. AI agents should not quietly turn them into permanent architectural decisions. Prefer small spikes and record outcomes in an ADR.

## D-01 — Android vault storage mode

**Status: decided by the owner (2026-11-15), recorded in `docs/decisions/ADR-007-app-storage-locations.md`.** Android vaults live exclusively in app-private storage. Export/share functionality may be added later if needed; user-selected SAF directories are not a vault location. Vaults go under `getApplicationDocumentsDirectory()`, app metadata under `getApplicationSupportDirectory()`, and Android Auto Backup is disabled. Export/import or sync must exist before release. The original question and trade-off are kept below for context.

**Question:** Should an Android vault live in app-private storage, a user-selected SAF directory, or support both?

**Trade-off:** app-private storage is simpler and easier for a Git working tree, but less visible to other apps and may be removed on uninstall. SAF user-selected storage is more portable/user-controlled, but it is a document-provider API, not necessarily a normal local path.

**Next action:** prototype SAF grant, persisted access, recursive file operations, and Git library compatibility on a real Android device. Decide which mode ships first.

## D-02 — One repository per vault vs one repository containing several vaults

**Status: decided by the owner (2026-11-22), recorded in `docs/decisions/ADR-015-sync-repository-layout.md`.** One repository per vault, its Git directory in app support (bare on disk) and the vault folder as its working tree; no vault moves. One remote with a branch per vault stays an option. **Default decided (owner, 2026-11-29): one private repository per vault** (ADR-015, section 5; ADR-017, open decision 1). The comparison of four layouts is in slice 3 of `docs/spikes/M5-git-backend.md`. The original question is kept below for context.

**Owner preference:** one repository containing multiple vaults as separate folders may reduce onboarding/remote setup friction.

**Options:**
- A. One Git repository per vault.
- B. One sync workspace/repository containing several vault subdirectories.
- C. Support both, with B as a user-selected workspace mode.

**Trade-off:** B simplifies account/repository setup and can synchronize several vaults together, but couples their history, access control, and lifecycle. Existing local vaults need a clear import/move/mapping strategy.

**Next action:** M5 compares three layouts — a repository per vault (`.git` inside the vault), a repository outside the vault (Git directory in app support), and a shared workspace containing several vaults — on Windows UX, Android constraints, external tooling, backup, and enabling and disabling sync; see "Repository layouts to compare" under M5 in `docs/09-milestones.md`. Decided in an ADR after the spike (owner, 2026-11-21). Do not implement arbitrary subfolder mappings until a layout is chosen.

## D-03 — Git implementation

**Status: decided by the owner (2026-11-22), recorded in `docs/decisions/ADR-014-git-backend.md` (Accepted).** git2dart 0.5.6 with git2dart_binaries 1.14.1 (libgit2 1.9.7), pinned, behind Plumo's own ports, with the status bug worked around by direct libgit2 calls; git_dart 0.4.0 not adopted. The evidence is in slices 1–8 of `docs/spikes/M5-git-backend.md`. The original notes are kept below for context.

**Candidates:** `git2dart` (libgit2 via FFI) and `git_dart` (pure Dart), plus the alternatives screened in M5.

**M1 result:** `git2dart` 0.5.6 passed a local init/add/commit/status/reopen smoke test in an Android release build on app-private storage; `Repository.status` omits untracked files. **This is an M5 blocker**: git2dart cannot be adopted until status reports new files (workaround: `statusFile()`) and the regression tests pass. See "Status bug (M5 blocker)" in `docs/spikes/M1-git2dart-android-smoke.md`.

**Next action:** in M5, screen `git2dart` against the alternatives listed under M5 in `docs/09-milestones.md` (no candidate is assumed, owner 2026-11-21), then prototype at most two on Windows x64 and a physical Android arm64 device. Record package version, license, release build size, Git interoperability, credential callback support, TLS behavior, merge/conflict APIs, performance, and maintenance health.

## D-04 — GitHub auth model

**Status: decided by the owner (2026-11-22), recorded in `docs/decisions/ADR-017-github-auth-and-provisioning.md`.** A public GitHub App, preferably owned by a Plumo project organization, with the device flow and expiring user access tokens; no client secret, backend, or broker. Permissions: Contents write, Metadata read, Repository creation write; no Administration. Validation on both platforms is M7's. The original question is kept below for context.

**Question:** GitHub OAuth App vs GitHub App vs auth broker.

**Constraints:** native binaries are public clients; no client secret can be kept confidential. Secure external-browser login and PKCE where supported. Repository creation for private repos may require broad permissions.

**Next action:** inspect current GitHub docs and test the least-privilege flow that permits repository listing/creation and Git HTTPS transport. Clearly disclose requested permissions. Do not create a backend unless required by the chosen security model.

## D-05 — OAuth callback strategy

**Status: decided by the owner (2026-11-22), recorded in `docs/decisions/ADR-017-github-auth-and-provisioning.md`.** No callback is needed: the device flow has no redirect on Windows or Android. The original question is kept below for context.

**Question:** What callback mechanism works reliably on Windows and Android?

**Options to investigate:** desktop loopback redirect; Android verified HTTPS App Link or provider-supported custom URI callback; device flow as a fallback only if justified.

**Next action:** prototype full browser authorization round-trip on both platforms before UI polish.

## D-06 — Markdown editor package vs custom source editor

**Status: decided (2026-11-16), recorded in `docs/decisions/ADR-008-markdown-rendering-and-editing.md`.** The `markdown` parser behind an adapter with our own widgets for Reading, and the framework's text field for editing. `markdown` and `url_launcher` were approved by the owner and added. The spike results are in `docs/spikes/M3-markdown-rendering-and-editing.md`; the original question is kept below for context.

**Question:** For Reading mode, use an existing Flutter Markdown renderer, or the `markdown` parser with our own widgets? For editing, use an editor package or the framework's text field?

**Recommendation:** the `markdown` parser behind an adapter that produces an app-owned document model, rendered by our own widgets; the framework's text field for Source mode. The comparison is in "Markdown" in `docs/08-tech-stack.md`. Proposed dependencies: `markdown` and `url_launcher`.

**Trade-off:** a renderer package gives a preview within days but does not hand the parsed tree to the app, limits layout control, and is tied to the Material library that Flutter 3.50 deprecates. Our own widgets cost one to two weeks more and are ours to maintain.

**Spike outcome:** one parse of `markdown` served both a widget renderer and the index data M4 needs. `flutter_markdown_plus` rendered, but under a `material_ui` app its theme lookup returned the fallback light theme, because it uses the deprecated `package:flutter/material.dart`. Two limits to design for: `markdown` nodes have no source offsets, and a 10,000-line note takes about 300 ms to parse.

## D-07 — Metadata convention

**Status: decided (2026-11-28), recorded in `docs/decisions/ADR-019-front-matter-and-tags.md`, accepted by the owner.** YAML front matter (read with `package:yaml`, approved for read-only parsing) and inline tags. Only `tags` is interpreted, and Plumo never writes front matter. The original question is kept below for context.

**Question:** YAML front matter, inline tags, or both?

**Provisional direction:** allow plain Markdown without metadata; support front matter if useful; preserve unknown fields. Decide title/tag precedence and date format.

**Timing:** decided in the metadata milestone (`docs/09-milestones.md`), which the owner split out of M4 on 2026-11-21. Before it, front matter was ordinary Markdown (ADR-011, section 2, now amended by ADR-019).

## D-08 — Note identity and link rename semantics

**Status: decided by the owner (2026-11-19); ADR-011 accepted (2026-11-19).** A note's identity is its normalized vault-relative path; the title is a display and lookup attribute; no IDs are written into files. Rename and move offer to update the links they would break and never rewrite silently. The original question is kept below for context.

**Timing:** must be decided before M4 implementation starts.

**Question:** Are notes identified by file path/title, embedded stable ID, or a hybrid?

**Trade-off:** embedded IDs help rename/move tracking but add metadata to files; path/title lookup is portable but ambiguous with duplicate names.

**Next action:** define link lookup and rename behavior using test fixtures before creating a large vault index.

## D-09 — Search engine

**Status: decided (2026-11-19), recorded in `docs/decisions/ADR-012-vault-index-and-search.md`, accepted by the owner.** SQLite FTS5 through `package:sqlite3` without Drift passed every check in Windows and Android release builds; results in `docs/spikes/M4-index-and-search.md`. The original direction is kept below for context.

**Provisional direction:** SQLite FTS5 via Drift or direct SQLite. Search index is disposable.

**Next action:** benchmark a modest and a large sample vault; verify FTS extension availability and release behavior on both platforms.

## D-10 — Automatic sync timing

**Provisional direction:** manual sync first. Add autosync only after correctness and retry behavior are established.

**Next action:** measure Android background limitations and decide whether app-resume plus debounce is sufficient.

## D-11 — Assets and attachments

**Question:** When to support images/PDFs and how to reference/sync them?

**Provisional direction:** `Assets/` folder and relative Markdown links; do not add binary attachment complexity to the first text-only slice.

**Sync scope (owner, 2026-11-22):** M6 synchronizes Markdown notes and `.plumo/` metadata only. Other files remain local, are never committed to Git, and are shown as not synced until attachment sync arrives in M10.

**Proposed direction, not yet an accepted decision:** attachments stay ordinary files in the vault, synchronized through a content-addressed (SHA-256) attachment store behind a provider-independent interface, beside Git for Markdown and metadata. The owner approved this in principle with six requirements; the full evaluation, workload results, and requirements are in `docs/spikes/M5-git-backend.md` ("Attachments and synchronization architecture").

**Candidates:** Git LFS (as a store Plumo talks to itself, not through git-lfs filters and hooks) and deletable object stores (WebDAV, S3-compatible).

**Still open:** which store provider is the default; whether downloads can be lazy; the retention and garbage-collection policy.

## D-12 — Graph view

**Status:** optional, post-MVP. Derived from links; no separate graph database needed initially.

## D-13 — Concurrent-append ordering and merge scope

**Owner preference:** if two devices append different lines to the same note at EOF, ideally retain both additions automatically.

**Provisional direction:** add a backend-independent three-way `MergeEngine`. After standard non-overlapping merges are reliable, add a strict concurrent-append rule that only applies when both local and remote files preserve the common base byte-for-byte as a prefix. Use a deterministic order across clients; Git committer timestamps may be a best-effort hint, not a reliable global clock. Use stable revision identifiers as tie-breakers. Ambiguous edits remain conflicts.

**Questions to settle with fixtures:** trailing newline behavior, LF/CRLF normalization, independently appended identical lines, timestamp skew, and whether commit time is acceptable as the first ordering heuristic.

**Next action:** implement property/unit tests before the append rule. Compare outputs with the merge initiated from either side. Do not use Git's built-in `union` driver as the product policy because its documented line ordering may be random.

## D-14 — Live Preview engine

**Status: decided (2026-11-16), recorded in `docs/decisions/ADR-008-markdown-rendering-and-editing.md`.** Option 1, windowed: the framework's text field with a styling controller. Live Preview in M3 is inline styling with faded markers. Option 3 is optional milestone M14.

**Question:** How does the editor render formatting while the user types?

**Options:**
- 1. Styled source in the standard text field: a controller styles Markdown ranges and de-emphasizes markers. No new dependency; text styling only.
- 2. Adopt `live_markdown_editor`: closest to the Obsidian behavior, including tables and checkboxes, but very young, with an unverified publisher, its own parser, and no author testing on Windows.
- 3. Build our own editor widget: full control, months of work.

**Spike outcome:**
- Option 1 keeps the framework's input, selection, and key handling and never alters the text. Styling a whole large note is too slow (about 0.9 s per keystroke at 10,000 lines in profile mode); styling a window of lines around the caret is not (about 5 ms). Markers can be dimmed but not hidden, and blocks cannot render inside the field.
- Option 2 is rejected for M3: it does not build for Windows as published, Home and End do nothing on either platform, the Windows process terminated in one check, and a 10,000-line note takes seconds to open. Its source preservation and composition handling were correct.
- Option 3 is the only route to hidden markers and rendered blocks while editing. It is not M3 work and needs its own estimate.

**Direction:** option 1, windowed. M3's Live Preview is inline styling with dimmed markers.

**What the spike must show for option 2:** no lost or reordered input with Android IME composition and a hardware keyboard on Windows; undo/redo; selection and clipboard; a 10,000-line note; byte-identical round trip for LF, CRLF, mixed endings, and a byte-order mark; an integration path with `NoteDocument` autosave; agreement with the Reading renderer on the fixture set.

## D-15 — Fonts and icons

**Status: decided (2026-11-16), recorded in `docs/decisions/ADR-009-fonts-and-icons.md`.** Inter and JetBrains Mono are bundled with their licenses. `material_ui` has no Material Symbols, so its outlined Material Icons are used, reached only through `PlumoIcons`; no icon package is added. The original question is kept below for context.

**Question:** Bundle fonts and an icon set, or use platform defaults?

**Proposal:** bundle Inter (interface and documents) and JetBrains Mono (code), both under the SIL Open Font License, so Windows and Android look the same; use an outline icon set with a consistent stroke. Bundled font files add a few megabytes to each build. An icon package is a dependency and needs approval like any other.

## D-16 — Application data root on Windows

**Status: decided by the owner (2026-11-22), recorded in `docs/decisions/ADR-016-app-data-root.md`.** A fixed bootstrap at `%LOCALAPPDATA%\Plumo\bootstrap.json` names the data root, by default `%LOCALAPPDATA%\Plumo\Data`. Network shares are refused, portable mode waits for M8, and the root is implemented before M6. The original question is kept below for context.

**Question:** Where does Plumo keep its device-local data (registry, settings, indexes, journals, Git directories, logs) on Windows, and can the user choose the drive?

**Owner requirements (2026-11-22):**
- the default is `%LOCALAPPDATA%\Plumo`, not Roaming;
- a custom folder can be chosen;
- one root holds all device-local data, and vaults stay where they are;
- Git directories are durable;
- changing the root copies, verifies, then switches, and never deletes the original first;
- a missing drive leads to a recovery state;
- only a minimal bootstrap sits in a predictable place.

Portable mode is to be evaluated; Program Files must work without elevation.

**Proposal:** one self-identifying data root resolved through a small bootstrap, with recovery states and a copy-verify-switch migration. Portable mode is explicit, by a marker beside the executable, and comes later. Android stays on app-private support storage.

## Decision process

For each decision:
1. State the question and constraints.
2. List two or three viable options, not ten speculative ones.
3. Build a narrow spike if platform/package behavior is uncertain.
4. Evaluate maintenance, portability, UX, security, and migration cost.
5. Choose the smallest sufficient option.
6. Write or update an ADR and implement a vertical slice.
