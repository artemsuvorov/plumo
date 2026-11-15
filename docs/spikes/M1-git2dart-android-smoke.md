# M1 spike: git2dart on Android (release build)

- Date: 2026-11-15
- Code: `spikes/git_android_smoke/` (separate Flutter project; git2dart is not a Plumo dependency)
- Scope: local repository operations only. Remote operations (clone, fetch, push, auth, TLS) are M5.

## Question

Can `git2dart` (libgit2 over FFI) run in an Android **release** build on a repository in app-private storage (`getApplicationDocumentsDirectory()`, ADR-007)?

## Setup

| Item | Value |
|---|---|
| Package | `git2dart` 0.5.6 (MIT), `git2dart_binaries` 1.14.1 |
| libgit2 | 1.9.7 (bundled: libgit2, libssh2, OpenSSL `libssl`/`libcrypto`) |
| ABIs shipped | arm64-v8a, armeabi-v7a, x86, x86_64 |
| Device | Android emulator, API 37, x86_64 |
| Build | `flutter build apk --release` (Flutter 3.50.0) |
| Repository path | `/data/user/0/<package>/app_flutter/Plumo/git-smoke` |

## Result: PASS

Steps checked, in order, in one process:

1. `PlatformSpecific.initialize()` and native library load in release mode.
2. `Repository.init` creates a non-bare, empty repository.
3. A new file is reported as new by `statusFile()`.
4. `index.add` + `index.write` + `writeTree` + `Commit.create` (root commit) — status clean.
5. Modify the file — status reports `wtModified`; second commit with parent — status clean.
6. `repo.free()`, then `Repository.open` on the same path: HEAD is the second commit, history has two commits, status clean, working-tree content matches.

A second launch after `am force-stop` reopened the repository left by the first process and passed the same checks (step 6).

## Findings to carry into M5

- **M5 blocker: `Repository.status` omits untracked files.** See "Status bug (M5 blocker)" below.
- **APK size.** The smoke APK is about 61 MB with all four ABIs (Plumo alone: about 47 MB). Split APKs/App Bundle per ABI should be used for release.
- **Build setup.** `git2dart_binaries` compiles against Android SDK platform 34, which Gradle installs if missing.
- **Licensing.** git2dart is MIT; bundled libgit2 is GPLv2 with the linking exception, libssh2 is BSD-3-Clause, OpenSSL 3 is Apache-2.0. Include their notices in the app's license screen if adopted.

## Status bug (M5 blocker)

**Bug.** In git2dart 0.5.6, `Repository.status` builds its `git_status_options` with `git_status_options_init` and passes them on unchanged. That leaves `flags = 0`, so libgit2 does not apply its default status flags: untracked files (`GIT_STATUS_OPT_INCLUDE_UNTRACKED`) and files inside new folders (`GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS`) are not listed. Rename detection flags are not set either, so a rename shows as unrelated changes at best. Observed: after writing a new `Hello.md`, `repo.status` returned `{}`.

**Why it blocks M5.** Sync decides what to commit from status. A new note would be invisible, so it would never be committed or pushed, and the app could report "synced" while a note exists only on one device. That breaks the data-safety invariant "a failed sync never reports success". git2dart cannot be adopted in M5 until this is resolved and covered by the regression tests below.

**Known workaround.** `Repository.statusFile(path)` calls `git_status_file`, which does report an untracked file as `wtNew`. Because it takes a path, the caller must already know which paths to ask about. The app can get them from its vault listing (`VaultStorage`), combined with `repo.status` for tracked changes. This costs one native call per file, so measure it on a large vault.

**Options for M5 (decide with the tests, not before):**
1. The `statusFile()` workaround above.
2. Stage the whole working tree (`index.addAll`) before reading status; untracked files then appear as `indexNew`. Sync stages everything before committing anyway, but this changes the index as a side effect of reading status.
3. Get the flags fixed upstream, or call `git_status_list_new` through the package's generated bindings with explicit flags in a small adapter-level helper.

**Required regression tests (M5).** Run them with a real local repository on Windows and Android, against whichever status path the Git adapter uses. Each case asserts that the change is reported with the expected status:

| Case | Setup | Expected |
|---|---|---|
| Untracked | New `a.md` at the root, and `New/b.md` in a new folder | Both reported as new, with their full paths (not only the folder) |
| Modified | Change a committed file | Reported as modified in the working tree |
| Deleted | Delete a committed file | Reported as deleted in the working tree |
| Renamed | Rename a committed file (also a case-only rename) | Either reported as a rename, or as a delete of the old path plus new at the new path; neither path is missing |
| Staged | Stage a new, a modified, and a deleted file | Reported as `indexNew`, `indexModified`, `indexDeleted` |
| Clean | No changes after a commit | Nothing reported |

## Not covered

- A physical arm64 device (only the x86_64 emulator was run).
- Remote operations, credentials callbacks, TLS certificate handling, merges and conflicts (M5).
- Reading the repository with desktop Git: release builds are not debuggable, so the files could not be pulled with `run-as`.
