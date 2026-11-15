# 09 — Delivery Milestones

## Delivery strategy

Use rapid iterations and vertical slices. Each milestone should produce something runnable and demonstrable. Avoid spending months building architecture before opening a note on both target platforms.

The order below intentionally validates platform risks early. Git and OAuth are late enough not to derail the first editor prototype, but a small Android storage/Git feasibility spike should happen near the beginning.

Estimates are rough solo-developer ranges, not promises. Assume part-time work around 10–20 hours/week. Adjust after the first two milestones.

## M0 — Toolchain and cross-platform skeleton

**Goal:** prove the toolchain and app shell on both targets.

Scope: project identity, application shell, basic navigation, development tooling, testing infrastructure, CI, and Windows/Android build verification. No vault, storage, Markdown, or sync code, and no dependencies beyond what the shell needs.

Deliverables:
- Flutter project created and builds on Windows and Android.
- Basic navigation and responsive shell.
- Formatting, linting, unit/widget-test setup.
- A minimal CI workflow runs formatting, analysis, and tests; it builds at least the targets supported by the selected runners.
- Debug and release build commands documented.
- A small example unit test and widget test demonstrate the expected test conventions.

Acceptance:
- App launches on a Windows machine and a physical Android device/emulator.
- A simple interaction works on both.
- A clean checkout can run the documented quality commands and CI reports their results.

Estimate: 2–5 days.

## M1 — Storage feasibility spike and vault skeleton

**Goal:** settle how the app accesses a vault on both platforms before building too much on top.

Storage decision: ADR-007 (Android vaults are app-private; vaults under `getApplicationDocumentsDirectory()`, app metadata under `getApplicationSupportDirectory()`; Android backup disabled). The storage implementation must satisfy "Storage implementation requirements" in `docs/04-architecture.md`.

Deliverables:
- Minimal `VaultStorage` interface over vault-relative paths, with one `dart:io` adapter for both platforms (atomic writes, traversal prevention).
- Shared storage contract test suite run on the host, on Windows, and on Android.
- Per-vault serialized write queue with a barrier.
- Vault registry stored in the app support directory, outside every vault.
- Windows: create a vault under Documents, or register an existing folder through a directory picker.
- Android: create a vault in app-private storage.
- Minimal UI: vault list, add vault, read-only browse of a vault's folders and Markdown files.
- Android Auto Backup explicitly disabled.
- ADR-007 recording the storage decision and MVP limitations.
- Git-on-Android smoke test with `git2dart` in a release build: init, add, commit, status, close and reopen the repository. Remote operations are deferred to M5.

Acceptance:
- The same storage contract passes on Windows and Android.
- Registered vaults survive an app restart; a missing or unreadable vault root is reported as unavailable, never as empty.
- The Git smoke test result on an Android release build is recorded.

Validation status: Android was validated only on an **x86_64 emulator** (API 37), not on a physical arm64 device. This covers the storage contract, vault persistence across a process restart, the packaged backup flags, and the `git2dart` smoke test. Before relying on Android storage or Git in later milestones, repeat the integration tests and the `git2dart` smoke test on a physical arm64 device.

Estimate: 1–2 weeks. This is a risk-reduction milestone, not UI polish.

## M2 — Local vault and note lifecycle

**Goal:** the first useful local-only application.

Deliverables:
- Create/open/recent vaults.
- Browse folders and notes.
- Create, rename, move, delete notes and folders.
- Basic editor based on raw Markdown source.
- Reliable autosave and save-state indicator.
- Optional: two-pane layout (folder list beside the editor) on wide windows. May move to M3 if M2 runs long.

Scope decisions (owner, 2026-11-15); the rules are in `docs/05-domain-and-filesystem.md`:
- Encoding and line endings are handled transparently, with no settings ("Encoding and line endings").
- Names follow one portable rule set on both platforms ("Note and folder names").
- Autosave is the primary persistence mechanism; lifecycle flushes are best-effort ("Autosave").
- Rename, move, and delete account for open notes ("Open notes and lifecycle operations").
- External-change detection is best-effort, with Keep mine / Load from disk ("External changes").
- Deleting a note or folder is permanent, after an explicit confirmation that states what will be destroyed. There is no trash in M2: an app-managed trash outside the vault needs copy-then-delete across drives for external Windows vaults. A recoverable trash is M8 work.
- The editor is a plain text field; the editor package decision stays with M3 (D-06).

Acceptance:
- Create and edit a note, close/reopen app, confirm content persists on both platforms.
- No network or account required.

Status: **accepted by the owner (2026-11-15).**

Validation status (2026-11-15):
- **Windows:** `integration_test/note_lifecycle_test.dart` passes on Windows desktop (debug). It drives the whole app over real storage: create a vault and a note, edit, autosave, start the app again over the same directories, find the text; then folder, rename, move, and delete. Debug and release builds succeed.
- **Android:** the release APK builds, and the owner ran the integration tests (`flutter test integration_test -d <android-device-id>`) and confirmed that they all pass.
- **Outstanding: physical arm64 device.** Android validation so far is not on a physical arm64 device. This is the same open item as in M1: before relying on Android storage or Git in later milestones, repeat the integration tests (and the M1 `git2dart` smoke test) on a physical arm64 device.
- **Not automated on either platform:** a real process restart (the test starts a new app instance in the same process), the Windows exit-request flush, the Android pause flush with a real soft keyboard, and editing a large note. These belong to the manual checklist in `docs/10-testing-quality.md`.
- The optional two-pane layout was not built; the browser and editor use push navigation on both platforms.

Estimate: 1–2 weeks.

## M3 — Markdown rendering and navigation UX

**Goal:** make notes pleasant to read and navigate.

Deliverables:
- Markdown preview.
- Common Markdown support (headings, emphasis, lists, quote, code, tables, links, images if chosen).
- External hyperlinks.
- Editor/preview mode or split mode on Windows.
- Basic mobile editor/preview navigation.

Acceptance:
- Render a representative Markdown fixture set consistently.
- Source remains unchanged by rendering.

Estimate: 1–2 weeks.

## M4 — Wiki links, backlinks, and search

**Goal:** implement the basic knowledge-management value proposition.

Deliverables:
- `[[Wiki Links]]` parser/resolution.
- Unresolved-link UI and create-target action.
- Backlink index.
- Global full-text/title search.
- In-note find with next/previous.
- Index rebuild and incremental update path.

Acceptance:
- Link resolution works with duplicate filenames and missing targets according to documented policy.
- Backlinks/search update after create/edit/rename/move/delete and survive index rebuild.

Estimate: 2–3 weeks.

## M5 — Git backend technical spike

**Goal:** prove the most uncertain synchronization implementation path.

Deliverables:
- Evaluate `git2dart` and/or `git_dart`.
- Local repository init/open, status, add/commit.
- Resolve the git2dart status bug (untracked files missing from `Repository.status`; workaround `statusFile()`) and add its regression tests. Blocker for adopting git2dart; see `docs/spikes/M1-git2dart-android-smoke.md`.
- Clone/fetch/push against private GitHub test repository.
- HTTPS authentication callback integration test (may use temporary test credentials in a secure local environment, never commit them).
- Non-fast-forward and merge-conflict experiments.
- Windows and Android release-build proof.
- Decision record choosing a backend or rejecting both.

Acceptance:
- A real note file can be committed, pushed, changed remotely, fetched, and integrated on both platforms.
- Limitations and remaining work are documented.
- Status reports untracked, modified, deleted, renamed, and staged changes correctly on both platforms (regression tests pass).

Estimate: 1–3 weeks depending on library friction.

## M6 — Sync workspace and manual sync UX

**Goal:** deliver safe Git synchronization without full account automation.

Deliverables:
- Sync workspace/repository model.
- Local workspace initialization or clone.
- Manual Sync action.
- Sync state machine and progress/status.
- Local changes are committed and pushed; remote changes are integrated.
- Conflict detection and safe preservation of base/local/remote versions.
- Standard three-way merge for non-overlapping text edits.
- Basic conflict resolution view or documented safe fallback.
- Define the backend-independent MergeEngine input/output contract; do not yet implement speculative semantic merge rules.

Acceptance:
- Two devices converge after sequential edits.
- Non-overlapping concurrent changes merge.
- Same-line conflict is detected and neither version is silently lost.
- Unrelated file changes can sync even if one file has a conflict, where the backend permits it.
- Offline/failure/interruption leaves local notes intact.

Estimate: 2–4 weeks.

## M7 — GitHub authorization and repository provisioning

**Goal:** remove manual Git configuration from the normal user journey.

Deliverables:
- “Connect GitHub” external-browser flow.
- Secure callback handling on Windows and Android.
- PKCE or provider-appropriate secure native flow.
- Secure token storage and revocation/logout.
- List/select existing repositories.
- Create a private repository or sync workspace through the GitHub API, subject to permission model.
- Git transport uses credentials without exposing them to UI/logs.

Acceptance:
- On both platforms, user can authorize, return to the app, create/connect a remote, and sync without installing a Git client.
- No client secret or token is embedded or logged.

Estimate: 1–3 weeks; provider policy/callback details may change this.

## M8 — Hardening and daily-use polish

**Goal:** make the app dependable enough to use as the primary notes app.

Deliverables:
- Crash/process-death recovery tests.
- Large vault performance review.
- Keyboard/touch/accessibility polish.
- Robust errors for permission loss, revoked auth, offline state, conflict, disk full.
- Backups/recovery strategy for destructive operations and interrupted conflict resolution, including a recoverable trash for deleted notes and folders (deletion is permanent until then).
- Conservative concurrent-append auto-merge for the strict safe case described in `docs/16-conflict-resolution.md`.
- Deterministic output regardless of which device initiates a merge.
- Settings and theme polish.
- Documentation and release packaging.

Acceptance:
- The end-to-end workflows are reliable on Windows and Android.
- Known limitations are written down.

Estimate: 2–4 weeks initially, with ongoing polish afterward.

## Optional later milestones

- M9: automatic/background sync after manual sync is stable.
- M10: image/attachment support and asset sync policy.
- M11: graph visualization.
- M12: Linux/macOS support.
- M13: alternative sync provider or custom backend; reuse the app-level merge engine when the backend can provide a common base.

## Overall planning range

A realistic first daily-usable release is likely a multi-month side project. Under 10–20 hours/week, plan roughly **4–7 months**, with a wider range if Android Git integration or OAuth requires substantial custom native work. With sustained full-time focus, a narrower MVP could plausibly take **8–14 weeks**, but production-quality sync/conflict behavior can extend this.

AI coding assistance can reduce boilerplate and iteration time, but should not be treated as a reason to compress validation of filesystem, Git, authentication, and failure behavior. Revise the estimate after M1 and M5; those milestones resolve the largest uncertainties.
