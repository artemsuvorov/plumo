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

If slice 2 confirms this, the fix is to set `GIT_STATUS_OPT_INCLUDE_UNTRACKED | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS` (and to decide on rename detection flags) when the options are built. That can be offered upstream. Until it is released, the spike works around it in its own code, and the regression tests of slice 2 decide.

### What each prototype must show first

- git2dart: the status fix; whether its credential and certificate callbacks work from a background isolate; whether a commit can be built from blobs and trees without a checkout (constraint 4).
- git_dart: interoperability with repositories made by command-line Git and libgit2; that hooks can be switched off (a vault repository must never run scripts); merge results on the slice-5 cases; speed on the 2,000- and 5,000-note vaults.

Not validated in this slice: anything at runtime. Every fact above is from package metadata, repository metadata, documentation, and reading source.
