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

- **`Repository.status` omits untracked files.** git2dart 0.5.6 passes `git_status_options` initialized with no flags, so libgit2 does not include untracked (new) files in the whole-repo status. `statusFile(path)` does report them. Sync must detect new notes, so M5 needs a workaround (per-file status for known paths, staging with `addAll` before status, or an upstream fix) and a test for it.
- **APK size.** The smoke APK is about 61 MB with all four ABIs (Plumo alone: about 47 MB). Split APKs/App Bundle per ABI should be used for release.
- **Build setup.** `git2dart_binaries` compiles against Android SDK platform 34, which Gradle installs if missing.
- **Licensing.** git2dart is MIT; bundled libgit2 is GPLv2 with the linking exception, libssh2 is BSD-3-Clause, OpenSSL 3 is Apache-2.0. Include their notices in the app's license screen if adopted.

## Not covered

- A physical arm64 device (only the x86_64 emulator was run).
- Remote operations, credentials callbacks, TLS certificate handling, merges and conflicts (M5).
- Reading the repository with desktop Git: release builds are not debuggable, so the files could not be pulled with `run-as`.
