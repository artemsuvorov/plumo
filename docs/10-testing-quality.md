# 10 — Testing and Quality Strategy

## Purpose and testing philosophy

Testing is a core development activity, not a final hardening phase. The app stores user-owned data and performs synchronization across independent devices; silent data loss, corrupted files, or misleading sync status would directly violate its product promise.

Use a risk-based testing pyramid:

1. Many fast unit tests for pure domain/application rules.
2. A substantial set of component/integration tests using real local adapters and temporary resources.
3. Widget tests for important UI behavior and state transitions.
4. A smaller number of end-to-end tests on actual target platforms.
5. Manual exploratory testing for platform UX, accessibility, and release readiness.

Flutter's official guidance describes unit, widget, and integration testing and recommends combining them rather than relying on manual testing alone. See `docs/14-references.md`.

## General principles

- Test domain behavior without Flutter widgets wherever possible.
- Test platform adapters on the actual platforms, not only mocked interfaces.
- Prefer real temporary files/directories, in-memory or temporary SQLite databases, and local bare Git repositories where practical.
- Prefer simple fakes for application boundaries. Use mocks when interaction verification is genuinely needed; avoid over-mocking implementation details.
- Keep deterministic fixtures for representative Markdown, vault layouts, Git histories, and conflict cases.
- Make tests independent: no reliance on test execution order, a developer's personal vault, network availability, or real account credentials.
- Test failure paths and recovery, not just happy paths.
- Keep production code testable through small explicit boundaries, not through pervasive dependency injection or interfaces without purpose.
- Never use actual user notes, personal paths, private repository URLs, or credentials in fixtures or CI logs.

## Test levels

### 1. Unit tests

Use for pure functions, value objects, domain rules, state machines, parsers, resolvers, and application logic that can run without platform services.

Coverage areas:

#### Domain and vault rules
- Vault and SyncWorkspace identity and validation.
- Vault-to-workspace mapping rules.
- Allowed/invalid note and folder names.
- Path normalization and traversal prevention.
- Case sensitivity and Unicode normalization policy.
- Lifecycle/state transitions and error mapping.

#### Markdown and links
- Common Markdown constructs: headings, emphasis, lists, block quotes, code fences, tables, links, images.
- Wiki-link syntax variants and aliases if supported.
- Wiki links inside code fences/inline code must not be mistaken for links.
- Duplicate note titles in separate folders and deterministic resolution rules.
- Unresolved/ambiguous links.
- Heading anchors and fragments.
- Rename/move/delete impact on links.
- Malformed front matter and preservation of unknown metadata.
- Source-preservation/round-trip rules: rendering or indexing must not unexpectedly rewrite the original Markdown source.
- Editor modes (M3): opening a note in Source, Reading, or Live Preview and switching between them leaves the file byte-identical; the same typing in Source and in Live Preview produces the same file. Cover LF, CRLF, mixed endings, and a byte-order mark.
- Unsupported syntax renders as literal text, never as an error or an empty note.
- External links: only allowed schemes are opened; test the rejected ones.
- Renderer tests assert the document model and the rendered structure from the shared fixtures in `test/fixtures/markdown/`. Pixel goldens are not used for Markdown.

#### Search and indexing
- Exact, partial, case-insensitive, and multi-term search as specified.
- Title/body weighting and snippets.
- Tag extraction and filtering.
- Incremental update vs full rebuild equivalence.
- Deleted/renamed note cleanup.
- Duplicate or stale index entries.
- Corrupt/missing index recovery by rebuilding from canonical files.

#### Synchronization policy/state machine
- Valid and invalid state transitions.
- Local-only, remote-only, and divergent changes.
- Non-overlapping textual edits.
- Overlapping conflict.
- Rename/delete and modify/delete conflicts.
- Retry, cancellation, and idempotency.
- Concurrent sync prevention/serialization.
- Authentication expiration/revocation mapping.
- Offline and remote failure behavior.
- No destructive action without a recoverable plan.

#### Merge engine and conflict policy
- Three-way merge returns the base unchanged when neither side changes.
- One-sided changes are selected without creating conflicts.
- Non-overlapping local/remote edits are both retained.
- Overlapping edits are surfaced, with base/local/remote content preserved.
- Concurrent append at EOF merges only when both versions preserve the base as an exact prefix and line boundaries are unambiguous.
- Append merge output is byte-identical regardless of which device initiates synchronization.
- Append ordering is deterministic when timestamps tie or are skewed; timestamp ordering is not treated as globally authoritative.
- Repeated synchronization does not duplicate already merged append content.
- A base without trailing newline, mixed LF/CRLF, UTF-8 edge cases, empty files, and blank-line suffixes are handled or conservatively rejected.
- Append on one side plus an earlier non-overlapping edit on the other is merged only when the algorithm proves it safe.
- Append combined with an overlapping edit, rename/delete, ambiguous boundary, or missing common base falls back to a recoverable conflict.
- Independently appended identical text follows an explicit duplicate policy; the implementation does not silently discard a possibly intentional repeated entry.
- Merge crash/restart at each persistence boundary recovers the original versions or a complete merged version.
- A non-Git backend without base content/version history must not invoke an unsafe three-way auto-merge.

### 2. Component and integration tests

Test several real components together while keeping the environment local and deterministic.

#### Storage adapter contract tests
Run a common behavior suite against each supported adapter where feasible:
- create/list/read/write/rename/move/delete
- nested directories
- empty and large files
- Unicode and platform-specific filenames
- partial write/error behavior
- permission loss and access revalidation
- external changes

The filesystem adapter is tested with temporary directories on the host and must additionally run on Windows and Android (app-private storage), because platform filesystem semantics cannot be validated by a fake.

#### SQLite/index integration
- Schema creation and migration.
- Transactions and rollback.
- Index update and rebuild.
- Corrupt or deleted DB behavior.
- Verify the app can rebuild all derived data from Markdown files.

#### Git integration
Use local bare repositories and multiple local clones to model multiple devices without requiring GitHub or network access:
- init/clone/fetch/commit/push/pull.
- fast-forward and non-fast-forward histories.
- mergeable and conflicting edits.
- concurrent append at EOF from two branches, including deterministic result from either merge direction.
- verify app-level safe-append policy is independent of Git's built-in `union` driver.
- file add/rename/delete combinations.
- working-tree status regression tests: untracked (including inside new folders), modified, deleted, renamed, staged, and clean. Every new note must be visible to sync (see the git2dart status bug in `docs/spikes/M1-git2dart-android-smoke.md`).
- interrupted/failed operation recovery where testable.
- repeated sync convergence and idempotency.
- verify that note files are never silently discarded.

GitHub API tests should use a mock HTTP server for deterministic provider behavior. Keep a small optional smoke-test path against a private test repository for real interoperability.

#### Authentication and secure storage
- Device-flow states, intervals, expiry, cancellation, and every error code (ADR-017; there is no OAuth callback, D-05).
- Token save/load/delete and reauthorization states.
- No token or secret in logs/errors.
- Revoked/expired authorization leaves local note editing available.

### 3. Widget tests

Use Flutter widget tests for meaningful UI contracts:
- Navigation between vaults, folders, and notes.
- Empty/loading/error/success states.
- Editor input and save-state feedback.
- Search input/results/clear behavior.
- Wiki-link interaction and unresolved-link actions.
- Backlinks display and navigation.
- Sync progress, conflict, offline, and auth-required states.
- Dialog confirmation for destructive actions.
- Keyboard interactions and responsive layout behavior where practical.

Do not rely on large numbers of brittle widget-tree snapshots. Prefer assertions about visible behavior, semantics, and user interactions. Golden tests may be used selectively for stable, high-value visual components; account for font/rendering differences across platforms.

### 4. End-to-end and platform tests

Keep E2E tests few but representative. They validate that real UI, app state, native platform APIs, and storage work together.

Core scenarios:
1. Create vault -> create note -> edit -> close/restart -> verify persisted content.
2. Open an existing vault -> change a note externally -> app detects/reconciles the change.
3. Create two linked notes -> follow a link -> inspect backlink.
4. Search across nested folders and open a result.
5. Windows edit -> sync -> Android sync -> confirm content.
6. Android offline edit -> reconnect -> sync -> confirm content on Windows.
7. Two devices edit separate sections -> sync -> confirm both changes survive.
8. Two devices append distinct lines to the same note -> sync -> confirm both additions survive in deterministic order.
9. Two devices edit the same lines -> conflict UI -> preserve base/local/remote -> resolve.
10. A second remote update arrives between fetch and push -> retry/reconcile without overwriting it.
11. Delete or move a registered vault folder (Windows) -> show an unavailable state; never present the vault as empty.
12. Revoke GitHub authorization -> local app remains usable and sync requests reauthorization.

Platform-specific checks:
- Windows: directory picker, path behavior, file locking/rename behavior, app restart, packaged build.
- Android: app-private vault persistence after process death/restart, backup disabled in the packaged manifest, large files, process death, packaged release build.
- OAuth: verify the external-browser round trip and callback registration on each platform, not only callback parsing in a unit test.

Use Flutter's `integration_test` package as the baseline. Evaluate Patrol only if native UI interaction (such as Android system picker/permission dialogs) becomes a significant testing obstacle; it is an optional tool, not an initial architectural dependency. Confirm current platform support and setup costs before adoption.

## Data-safety invariants

The following properties deserve explicit tests and should be treated as release blockers:

1. Local note content remains available when offline, unauthenticated, or remote services fail.
2. A failed sync never reports success.
3. A conflict never silently chooses one version and destroys the other.
4. Automatic merge rules are conservative, deterministic, and repeatable; ambiguous edits always remain recoverable.
5. A deleted or inaccessible vault is never misrepresented as an empty vault.
6. Derived indexes can be deleted and rebuilt without losing note content.
7. Repeating a completed sync should not create unintended duplicate commits or corrupt state.
8. Cancelling or interrupting a sync leaves the repository and working files recoverable.
9. A credential failure does not prevent local reading or editing.
10. External file changes are not silently overwritten by autosave or indexing.
11. Destructive operations have clear confirmation/recovery behavior appropriate to their impact. Until the M8 trash exists, deleting a note or folder is permanent: the confirmation must say so, state how much a folder contains (including files the browser does not show), and warn about open notes with unsaved changes.
12. Moving the app data root (ADR-016) never loses or damages data, whatever moment the process ends. The original stays complete and untouched until the copy is verified, and the next start always finds either the original or the verified copy.

### What the data-root move is proven against (data-root milestone, 2026-11-28)

There are three kinds of interruption. Only the first two are tested; they guarantee different things.

| Interruption | How it is tested | What is guaranteed |
|---|---|---|
| **Process killed** (crash, Task Manager, TerminateProcess) | Real child processes, Windows: `data_root_kill_test.dart`. A child is killed at each persisted step (26), during recovery itself, and at 12 random moments of a multi-megabyte copy. Recovery then runs in a fresh start, and again in a second, separate real process. | The next start recovers to the untouched original or to the verified copy. Nothing written by the killed process is lost or half-applied. Every record is a flushed temporary file renamed into place, and leftover temporary files are removed. |
| **Simulated crash at a step boundary** | An `Error` thrown from a step hook: `root_copy_test`, `root_move_test`, `data_root_setup_test`, `data_root_change_test` (every step of copying, completing, rolling back, setup, and the Roaming move; also crashes during recovery). | The same state machine logic, quickly and deterministically, on every platform. It shows nothing about how the OS treats a dead process. |
| **Power loss** | Not tested. | Windows: none beyond a crash. Windows offers no directory sync, so a rename the file system had not yet made durable can be lost with the power (ADR-013, section 10). A record would then fall back to its previous version, and the move state machine treats every record it finds as authoritative. Android: files and directories are synced (`fsync`), so a rename that returned is durable as far as the device honors `fsync`; no physical power cut was tested. |

The in-process restart after a change of location (no process relaunch) is tested against ADR-016's restart protocol in `move_restart_equivalence_test.dart`, with the real stores and an open SQLite index. It shows:
- every old store refuses writes;
- the original is unchanged from the copy to the end of verification;
- the instance lock and both root locks are held throughout;
- verification uses read-only stores;
- the original is deleted completely, which on Windows proves that no handle into it stayed open.

A relaunch after the switch ends in the same state.

## Test data and fixtures

Maintain small, named fixture vaults, for example:

- `basic-vault`: simple nested notes and folders.
- `links-vault`: duplicate titles, aliases, unresolved links, anchors, cycles.
- `markdown-vault`: representative syntax and malformed/edge input.
- `large-vault`: generated deterministic dataset for performance checks.
- `sync-vault`: histories prepared for local-only, remote-only, merge, and conflict scenarios.

Do not hand-edit the same fixture from multiple tests. Copy fixtures into per-test temporary directories. Keep fixture contents synthetic and free of personal information.

## Coverage and quality metrics

- Do not impose a universal 80% or 100% line-coverage target.
- Use coverage as a diagnostic, not as the definition of quality.
- Prioritize branch/edge-case coverage for parsers, link resolution, filesystem mutation, and sync state transitions.
- Every bug fix should add a regression test where practical.
- Track flaky tests and fix or quarantine them with an explicit issue; do not normalize repeated flakiness.
- Performance tests should use repeatable generated vaults and record baselines before setting hard thresholds.

## CI and local quality gates

Run before every commit (the fast gate):
- `dart format --output=none --set-exit-if-changed lib test integration_test integration_test_network`
- `flutter analyze`
- `flutter test`
- `pre-commit run --all-files`

While implementing, run targeted tests for the code being changed. Before a milestone is declared complete, run the complete suite, including the integration tests on Windows and Android and the release builds. See "Which tests to run, and when" in `docs/15-development-methodology.md`.

CI (`.github/workflows/ci.yaml`) runs the complete automated suite on every push to `master`:
- The fast gate above.
- Windows job: integration tests on Windows desktop and the release build.
- Android debug APK build.
- A separate Android emulator job for the integration tests (x86_64).
- In both integration jobs, the Git network tests (below).

**M7 end-to-end suite** (owner, 2026-11-30). `integration_test/m7_sync_e2e_test.dart` runs the composed app (`composePlumo`) through its UI over real storage and real Git, with a fake GitHub (`integration_test/support/fake_github_world.dart`) whose repositories are local bare repositories, and another device played by the sync engine. It needs no network and runs as any integration test:

```
flutter test integration_test/m7_sync_e2e_test.dart -d windows
flutter test integration_test/m7_sync_e2e_test.dart -d <android device id>
```

Only GitHub's real browser authorization and visual inspection stay manual for M7.

**Socket tests on Linux CI** (2026-11-30). The unit tests that send Git traffic over a local socket (the transport's stall, timeout, and uncertain-push cases, and a refused credential) are skipped on Linux (`skipSocketsOnLinux`): under `flutter test` the profiler's signals interrupt libgit2's socket calls with EINTR there at random, as on Android. They run in CI's Windows job, and the same transport runs on Android without the profiler in `integration_test_network/`. Linux is not a target platform.

**Git network tests on a device** (M6, 2026-11-28). The on-device tests that open network connections through libgit2 are in `integration_test_network/`, not `integration_test/`, and run with:

```
tools/run_network_integration_tests.sh <device id>
```

It runs each through `flutter drive --debug --no-enable-dart-profiling`. In a debug build the Dart VM's sampling profiler interrupts libgit2's socket calls on Android, and every network attempt fails at once with EINTR ("Interrupted system call"), TLS checks included, so they would pass or fail for the wrong reason. With the profiler off, they behave as in a release build. Release builds have no profiler and are validated separately; profile builds with sampling on are not used for these tests, and the app has no workaround for EINTR. On Windows, `flutter test` would work, but the same script runs there for one invocation everywhere.

**Release-build checks of hosted transport and credentials** (M7, 2026-11-29). Flutter Driver does not run release builds, so these are app entry points of their own, like the kill harness. `integration_test_network/transport_release_harness.dart` runs the stall matrix through the worker, an untrusted certificate, github.com over TLS, the REST client's own trust, and the hosted-transport gate, and prints `PLUMO_RELEASE` lines (and writes a results file on Windows). `integration_test_network/credential_restart_harness.dart` writes a test credential on its first launch and checks and deletes it on the second; reinstalling the APK between the two is an app update.

```
flutter build windows --release -t integration_test_network/transport_release_harness.dart
build\windows\x64\runner\Release\plumo.exe results.json
PLUMO_ABI=arm64-v8a flutter build apk --release --target-platform android-arm64 -t integration_test_network/transport_release_harness.dart
```

**Credential durability under real termination** (M7, 2026-11-29). `integration_test_network/credential_durability_harness.dart` is a release app that kills its own process (SIGKILL; TerminateProcess on Windows) right after each successful credential step, and checks it on the next launch; `tools/run_credential_durability.dart` relaunches it until it reports `DONE PASS`:

```
PLUMO_ABI=arm64-v8a flutter build apk --release --target-platform android-arm64 -t integration_test_network/credential_durability_harness.dart
adb install -r build/app/outputs/flutter-apk/app-release.apk
dart run tools/run_credential_durability.dart android
```

`integration_test/secure_store_commit_failure_test.dart` and `secure_store_unconfirmed_rotation_test.dart` (Android, debug) make the app's `shared_prefs` folder read-only so that a commit really returns false, and check that it is reported as unconfirmed and that nothing is read, written, or used afterwards in that process. Each file is its own process, because that state lasts for the process; `flutter test` reinstalls the app per file, so a restart is tested by a release harness instead. `credential_unconfirmed_harness.dart` (the restart after an unconfirmed rotation) and `credential_corruption_harness.dart` (corrupted ciphertext and wrapped key, recovered by `resetOnError`) run with the same `tools/run_credential_durability.dart`. The durability harness and the commit-failure test failed against upstream flutter_secure_storage and pass with Plumo's patched copy (`third_party/flutter_secure_storage/PLUMO.md`); run all of them again after any change to that copy. They test process termination, not power loss.

**Hosted GitHub checks** (M7). `test/hosted/github_hosted_test.dart` runs against github.com only with dedicated, disposable test credentials in a git-ignored file named by `PLUMO_TEST_GITHUB_SECRETS`, and skips otherwise; the file's header says what it holds. It rotates the refresh token and writes the new one back first. The repositories it creates must be removed by hand: Plumo has no permission to delete them.

On Windows, host tests load Plumo's patched libgit2 (`native/libgit2-windows/`) through `test/flutter_test_config.dart`, as the app ships it; `test/features/sync/data/git/patched_libgit2_test.dart` checks that they do.

**The real-kill matrix for sync** (M6, 2026-11-29). `integration_test/sync_kill_harness.dart` is an app entry point of its own, built as a release app. Each launch first verifies the case the previous launch was killed in. Then it sets up a fresh case and kills its own process with SIGKILL (TerminateProcess on Windows) at the next named point of a sync step or a conflict resolution: no `finally`, no flush, no exit handler. Verification runs recovery as at a real start. It then syncs both devices until they converge, and checks that nothing was lost, duplicated, or left behind. `tools/run_kill_matrix.dart` relaunches the harness until every point is done:

```
flutter build windows --release -t integration_test/sync_kill_harness.dart
dart run tools/run_kill_matrix.dart windows build/windows/x64/runner/Release/plumo.exe

PLUMO_ABI=arm64-v8a flutter build apk --release --target-platform android-arm64 -t integration_test/sync_kill_harness.dart
adb install -r build/app/outputs/flutter-apk/app-release.apk
dart run tools/run_kill_matrix.dart android
```

On Android, the harness replaces the installed app and the driver clears its data first. The harness logs the Dart ABI, so a run under the emulator's ARM64 translation shows `android_arm64`. The kill matrix is not part of CI, because it needs a release build and minutes of relaunches; run it before accepting changes to the sync step, recovery, or resolution.

Not covered by CI:
- The sync real-kill matrix (above).
- A physical arm64 Android device. This validation is outstanding; see `docs/09-milestones.md`.
- The manual checklist below.
- Later: an optional scheduled/manual real GitHub smoke test using a dedicated test account/repository and secrets managed by CI.

## Manual exploratory testing

Automated tests do not replace using the app like a person. For each milestone, perform a short checklist on Windows and Android covering:
- Basic workflow usability.
- Keyboard/touch navigation and editor ergonomics.
- Empty, slow, error, offline, and permission-denied states.
- Large enough notes/vaults to reveal blocking or UI stalls.
- Accessibility semantics, focus order, text scaling, and contrast.
- App restart and background/foreground lifecycle behavior.

Record concrete findings rather than a generic “tested manually”.

### Editor checklist (M3)

The automated tests send text and key events through the test binding. They cannot stand in for a person at a keyboard, so for the editor check by hand, in Source and in Live Preview, on Windows and on Android:

- Typing, Backspace and Delete, Enter in lists, and Tab.
- An input method with a candidate window (for example Japanese or Chinese) and, on Android, autocorrect, suggestions, and swipe typing: nothing is lost, doubled, or reordered.
- Selection with the mouse and with touch handles, double-click and long-press word selection, Shift+arrows, Home/End, Ctrl+A.
- Cut, copy, paste, including pasting text with CRLF line endings.
- Undo and redo, also after visiting Reading.
- The soft keyboard does not cover the caret line; rotating the device keeps the text.
- Read/Edit, the view menu, and Ctrl+E.
- A web link opens in the system browser and an email link in the mail app; a `javascript:` or `file:` link does nothing but explain.
- A note of about 10,000 lines: opening, scrolling, switching to Reading, and typing.

### Metadata checklist (ADR-019)

`integration_test/metadata_smoke_test.dart` drives the real app through the test binding. It covers front matter in all three modes, a tag chip, an inline tag, and Ctrl+click opening their notes, Find in the properties block, and a BOM and CRLF file that keeps its bytes and its block. Check by hand, on Windows and Android:

- A real mouse: the pointer over a tag and a chip, a click on an inline tag in Reading while text is selected, and Ctrl+click in Live Preview and Source.
- On Android, tapping a chip and an inline tag with a finger, and Back from the search screen to the note.
- A screen reader announces a tag as "tag name" and a chip as a button.
- A note from another editor with front matter (Obsidian, VS Code) opens, reads, and is saved after a body edit with its block unchanged (compare with `git diff` or a hex view).
- The properties block in the dark theme and at large text sizes.

Verification status (milestone accepted 2026-11-28):
- **Automated, run:** analyzer, the full unit and widget suite, and Windows and Android release builds, on the accepted commit. `metadata_smoke_test.dart`, `markdown_modes_test.dart`, `find_in_note_test.dart`, `search_test.dart`, `index_test.dart`, and `wiki_links_test.dart` passed on Windows desktop (2026-11-23).
- **Automated, not run:** the integration tests on an Android device or emulator, because none was connected. CI's emulator job covers them on the next push.
- **By hand:** the owner approved the Windows and Android builds for now (2026-11-28). That covers the mouse, touch, Back, and files-from-other-editors items above.
- **Outstanding (accessibility):** not yet checked by anyone. Record a finding for each before the first release (M8):
  - a screen reader (Narrator on Windows, TalkBack on Android) on inline tags, chips, and the properties block;
  - large text sizes and contrast of the properties block, in both themes.
  The semantics labels themselves are covered by widget tests; how a screen reader speaks them is not.

### Known performance limit

Typing in a very large note is slow because the framework's text field lays out the whole note on every change: about 32 ms per keystroke at 10,000 lines in profile mode on Windows with no styling (M3.0 spike). M3 does not change that; it only makes sure styling adds little by styling a window of lines. See "Known limitations" in ADR-008.

## Logging and privacy

Use structured, redacted diagnostic logging for storage and sync operations. Useful fields include operation ID, stage, duration, platform, internal vault/workspace ID, and sanitized error category.

Never log note contents, OAuth tokens, authorization codes, private remote credentials, or full URLs containing credentials. Tests should verify redaction for sensitive error paths.

## Test tooling candidates

- `flutter_test`: widget test utilities and Flutter test bindings.
- Dart `test`: pure Dart package/unit tests where a separately testable Dart package is created.
- `integration_test`: official Flutter app integration testing baseline.
- `mocktail`: optional mocking library; prefer fakes when practical.
- Patrol: optional investigation for native UI automation, especially Android system dialogs; do not adopt without validating current target-platform support and maintenance.

The project should start with Flutter's built-in testing tools. Do not add all candidate packages preemptively.

## Definition of done for a change

A change is not complete merely because it compiles. For each implementation task:
1. Relevant tests are added or an explicit reason is recorded for why no new test is useful.
2. Formatter and analyzer pass.
3. Relevant unit/widget/integration tests pass.
4. Affected target build succeeds, or the limitation is stated clearly.
5. Manual platform verification is completed when the change touches native behavior or UX that cannot be adequately simulated.
6. Known limitations and untested paths are reported honestly.
