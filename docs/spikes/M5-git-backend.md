# M5 spike: Git backend for sync (D-02, D-03)

- Started: 2026-11-22
- Plan: "M5" in `docs/09-milestones.md` (approved by the owner, 2026-11-21)
- Code: `spikes/git_backend/` (a separate Flutter project; its dependencies are not Plumo dependencies; it uses Plumo through a path dependency)
- Decisions: ADR-014 (backend), ADR-015 (repository layout), and the conflict-copy ADR, all after the spike

This document grows slice by slice. Each section records what was checked, how, and what was not validated.

## Slice 0: setup

Done (2026-11-22):
- `spikes/git_backend/` created for Windows and Android, with a path dependency on Plumo. Plumo's `pubspec.yaml` is unchanged.
- A first test writes a Cyrillic-named note with a byte-order mark and CRLF through Plumo's `SerializedVaultStorage` over `LocalVaultStorage`, reads the same bytes back, and sees the `FileWritten` change. This is the path later slices use to apply merged contents (constraint 4).
- `.secrets.local` in the spike folder is git-ignored, for the test token of slice 4.

Waiting on the owner:
- A private GitHub test repository and a fine-grained token limited to it (contents read and write). Needed from slice 4; slices 1 to 3 use local bare repositories only.
- A physical arm64 Android device for slices 4 and 8 (mandatory, constraint 6).

## Slice 1: backend screening

Checked on 2026-11-22 against pub.dev, the packages' repositories, and the git2dart 0.5.6 source in the pub cache. Facts can change; they are as found on that date.

| Candidate | Found | Verdict |
|---|---|---|
| `git2dart` 0.5.6 (MIT) + `git2dart_binaries` 1.14.1 | libgit2 1.9.7 over FFI with prebuilt binaries for Android (four ABIs) and Windows. Published since 2023, 20 releases, last 2026-09-04; binaries last released 2026-11-01. Small project (13 stars, no open issues). Credential and certificate-check callbacks are exposed. Synchronous FFI calls. | **Prototype.** |
| `git_dart` 0.4.0 (Apache-2.0) | Pure Dart. First published 2026-09-16, 5 releases, one author, no stars, about 50 downloads a month. Claims clone, fetch, push over smart HTTPS (protocol v0 for push), three-way merge with rename detection, index, status, checkout, and `.gitattributes` filters. Synchronous API except the network; the author recommends an isolate. Runs client-side hooks by default. | **Prototype, as the comparator.** No native build, and TLS goes through `dart:io`, which uses the platform's trusted roots on Android; maturity is the open question. |
| Own thin libgit2 binding (or a fork of git2dart) | Only the calls Plumo needs; we would build or reuse the native binaries ourselves. | **Fallback**, if git2dart has blockers that cannot be fixed upstream. Not prototyped now. |
| gitoxide through a Dart–Rust bridge | Very active (12,000+ stars, commits daily), but the sources found do not show push as complete, and a bridge adds a Rust toolchain to both platform builds. | **Rejected for now.** Revisit only if both prototypes fail and push is confirmed in its crate status. |
| `libgit2dart` 1.2.2 | Discontinued on pub.dev, last release 2023, no Android platform tag. git2dart is its successor. | Rejected. |
| `dart_git` 0.0.2 | One release in 2021. | Rejected: abandoned. |
| `git` 2.5.0 (kevmoo) | Wraps the `git` executable. | Rejected: no Git executable on Android (and none may be assumed on Windows). |

### git2dart's status bug: likely cause

M1 found that `Repository.status` omits untracked files. In 0.5.6, `status_bindings.listNew` builds a `git_status_options` with `git_status_options_init` and passes it to `git_status_list_new`. The initializer leaves `flags` at 0, so neither untracked files nor untracked folders are included. With a null options pointer libgit2 would use its defaults, which include them. The comment in the source ("Initialize status options instead of passing nullptr") suggests the change was made on purpose and dropped the defaults by accident.

**Slice 2 reproduced this and confirmed the cause experimentally** (see below). The fix is to set `GIT_STATUS_OPT_INCLUDE_UNTRACKED | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS` (and to decide on rename detection flags) when the options are built. That can be offered upstream. Until it is released, the spike works around it in its own code, and the regression tests of slice 2 decide.

### What each prototype must show first

- git2dart: the status fix; whether its credential and certificate callbacks work from a background isolate; whether a commit can be built from blobs and trees without a checkout (constraint 4).
- git_dart: interoperability with repositories made by command-line Git and libgit2; that hooks can be switched off (a vault repository must never run scripts); merge results on the slice-5 cases; speed on the 2,000- and 5,000-note vaults.

Not validated in this slice: anything at runtime. Every fact above is from package metadata, repository metadata, documentation, and reading source.

## Slice 2: local operations and status

Done 2026-11-22. Code: `spikes/git_backend/lib/` (backends, scenarios, runner) and its `test/` and `integration_test/`.

### Method

- **One matrix, three backends.** Thirteen scenarios (`lib/scenarios.dart`) run step by step: working-tree writes, deletes, and renames through `dart:io`, then stage, unstage, and commit through the backend, with the expected status and blob bytes at checkpoints. Each backend creates its own repository and writes the same local configuration: `core.autocrlf=false`, `core.ignorecase` matching the file system, and a fixed identity and commit time.
- **Expected states come from real Git.** Command-line Git 2.47.1 (Git for Windows), with system configuration off (`GIT_CONFIG_NOSYSTEM`) and an empty global configuration, runs every scenario as a backend of its own and must meet every expectation. The expectations are therefore real Git's, not what the candidates agree on.
- **Candidates are read by real Git too.** On the Windows host, at every checkpoint, command-line Git also reads the repository the candidate wrote (`status --porcelain=v1 -z -uall --ignored=matching` with `--no-optional-locks`, and `cat-file blob` for HEAD and the index). A candidate cannot pass with a repository real Git sees differently.
- **Known defects are pinned exactly** (`lib/known_problems.dart`): a test fails if a defect is fixed or fails differently.
- Platforms: Windows 11 host (`flutter test`); Android emulator API 37, x86_64, debug build, repositories in app-private storage (`integration_test/`). Android has no command-line Git, so its expectations are those confirmed on Windows.

### Results

| Scenario | git CLI (Win) | git2dart (Win) | git_dart (Win) | git2dart (Android) | git_dart (Android) |
|---|---|---|---|---|---|
| Empty repository is clean | pass | pass | pass | pass | pass |
| Untracked at the root and in nested folders | pass | pass | pass | pass | pass |
| Untracked before the first commit | pass | pass | pass | pass | pass |
| Committed tree is clean | pass | pass | pass | pass | pass |
| Modified, deleted, renamed in the working tree only | pass | pass | pass | pass | pass |
| Staged addition, modification, deletion, rename | pass | pass | pass | pass | pass |
| Staged and unstaged changes to one file (`MM`, `AM`) | pass | pass | pass | pass | pass |
| Ignored files are not untracked | pass | pass | pass¹ | pass | pass¹ |
| Unicode paths (Cyrillic, Japanese, NFC `é`, emoji) | pass | pass | pass | pass | pass |
| Case-only rename, case-insensitive file system | pass | pass | **fail²** | n/a | n/a |
| Case-only rename, case-sensitive file system | n/a | n/a | n/a | pass | pass |
| Bytes preserved (BOM + CRLF, LF, mixed, no final newline, all 256 byte values) | pass | pass | pass | pass | pass |
| Status through add, commit, later changes, deletion | pass | pass | **fail³** | pass | **fail³** |
| Same-size edit right after a commit | pass | pass | pass | pass | pass |

¹ git_dart's status cannot list ignored files at all, so it is compared without them; it does not report them as untracked.
² Reports the renamed file as untracked (`?? note.md`) where Git reports nothing.
³ Refuses to commit the deletion of the last file.

### git2dart

- **Status bug: reproduced, cause confirmed** (`test/git2dart_status_options_test.dart`). `Repository.status` omits untracked files; `git_status_options_init` leaves `flags` at 0, and git2dart passes those options on unchanged. With a null options pointer, libgit2 uses its defaults and lists untracked and ignored files. `statusFile` still reports an untracked file.
- **Workaround, in the spike only:** `Git2dartBackend` calls libgit2's status functions itself with explicit flags (untracked, untracked folders recursed, ignored, staged renames detected) and builds the porcelain codes from the entries. It needs git2dart's `Repository.pointer`, which git2dart marks as internal, and `git2dart_binaries` imported directly.
- Everything else in the matrix passed on both platforms, including the same-size edit right after a commit.
- On init, libgit2 writes `core.ignorecase=true` on Windows, as command-line Git does. It does not write `core.autocrlf`.
- **Maintenance:** the fix is small (set the flags, or expose the status options), and the repository has no open issue for it. Until it is fixed upstream, Plumo would carry the workaround on an internal member, which any git2dart release can break. Options for ADR-014: an upstream fix (filing an issue or pull request is the owner's call), a small fork, or our own binding of the few status calls.

### git_dart

- **Hooks:** a repository opened with defaults runs its hooks (`HookRunner.disk`). The spike sets `HookRunner.none` on every repository it creates or opens. With it, a failing `pre-commit` hook that would leave a marker does not run and the commit succeeds. A control run with the default runner executes the same hook on Windows and fails the commit (`test/git_dart_findings_test.dart`). Plumo would have to set this on every open, because the unsafe value is the default. Signing tools and configured filter drivers can also run with full access; Plumo-created repositories configure none, but repositories Plumo did not create need checking.
- **`core.ignorecase` is not read** (the library has no reference to it), and init does not write it. On Windows:
  - a case-only rename made in the working tree shows as untracked (`?? note.md`), where Git shows nothing;
  - staging only the new name adds a second index entry (`Note.md` and `note.md`): a tree that cannot be checked out on a case-insensitive file system. Command-line Git and libgit2 keep the one entry under its old case.
- **An empty index is taken to mean nothing is staged:** committing the deletion of the last file throws `nothing is staged`. `allowEmpty: true` works around it (command-line Git then reads an empty tree), but the caller must check status first so it never makes an empty commit by mistake.
- Status cannot list ignored files.
- Otherwise its results matched real Git on both platforms, and command-line Git read every repository it wrote the same way.
- **Maintenance:** one author, five releases since 2026-09-16. Both defects look fixable, but they sit in core behavior (Windows file names, the commit path), which says more about maturity than either bug alone.

### Findings for Plumo, whichever backend

- **Pin `core.autocrlf=false` in every repository Plumo creates or opens.** Libraries read the user's global and system configuration, and Git for Windows installs a system configuration with `core.autocrlf=true`. With it pinned, every byte (BOM, CRLF, mixed endings, binary) round-tripped exactly and no phantom changes appeared.
- **Set `core.ignorecase` explicitly** to match the file system rather than relying on the library: libgit2 and command-line Git set it on Windows, git_dart does not.
- **Plumo must stage its own renames explicitly** (remove the old path, add the new one). With `core.ignorecase`, Git does not see a case-only rename at all, and staging only the new name keeps the old case. A case-only rename made by another program stays invisible to sync on Windows; record this as a known limitation for M6.
- An unstaged rename is a deletion plus an untracked file in every backend; Git infers renames only for staged changes.
- Windows app storage ignores letter case; Android app-private storage does not. Scenarios that depend on it run per platform.

### Not validated in this slice

A physical arm64 device and release builds (both slice 8); NFD names arriving from another device; paths longer than 260 characters on Windows; symbolic links and file modes; large vaults and speed (slice 8); another process (such as command-line Git) changing the repository at the same time; index locking; repositories made by other tools with features the candidates may not read (index version 4, SHA-256).

### Interim assessment

git2dart matched real Git on every scenario on both platforms, once its status call is worked around. git_dart matched it except for two defects in core behavior, and its hooks default is unsafe for Plumo. Both stay in the spike for slices 3 to 5; neither is chosen yet.
