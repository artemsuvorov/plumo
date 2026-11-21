# M5 spike: Git backend for sync (D-02, D-03)

- Started: 2026-11-22
- Plan: "M5" in `docs/09-milestones.md` (approved by the owner, 2026-11-21)
- Code: `spikes/git_backend/` (a separate Flutter project; its dependencies are not Plumo dependencies; it uses Plumo through a path dependency)
- Decisions, all accepted by the owner (2026-11-22): ADR-014 (backend), ADR-015 (repository layout), ADR-018 (conflict copies); ADR-017 (M7 authentication) as a side task
- Status: **complete (2026-11-22)**, slices 0–9

This document grows slice by slice. Each section records what was checked, how, and what was not validated.

## Slice 0: setup

Done (2026-11-22):
- `spikes/git_backend/` created for Windows and Android, with a path dependency on Plumo. Plumo's `pubspec.yaml` is unchanged.
- A first test writes a Cyrillic-named note with a byte-order mark and CRLF through Plumo's `SerializedVaultStorage` over `LocalVaultStorage`, reads the same bytes back, and sees the `FileWritten` change. This is the path later slices use to apply merged contents (constraint 4).
- `.secrets.local` in the spike folder is git-ignored, for the test token of slice 4.

Waiting on the owner:
- A private GitHub test repository and a fine-grained token limited to it (contents read and write). Needed from slice 4; slices 1 to 3 use local bare repositories only.
- ~~A physical arm64 Android device for slices 4 and 8.~~ Replaced by the owner (2026-11-22) with ARM64 translation on the emulator for M5; a physical device is a pre-release check (M8).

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

## Slice 3: repository layouts

Done 2026-11-22. Prototypes: `spikes/git_backend/test/layouts_test.dart` (21 tests, Windows host). Proposed decision: `docs/decisions/ADR-015-sync-repository-layout.md`.

### Layouts compared

1. **`.git` in the vault:** the vault folder is the repository.
2. **Git directory outside the vault:** one repository per vault; its Git directory lives in app support and the vault is its working tree. **2a** writes nothing Git-related into the vault; **2b** leaves a `.git` file pointing at the Git directory, which tools follow.
3. **Parent repository containing the vault:** the repository root is a folder above the vault.
4. **Shared workspace:** one repository whose top-level folders are several vaults. On Windows, layout 3 is layout 4 with one vault, placed wherever the vault happened to be; it is assessed with 4 and differs only where noted.

Most checks are Git semantics, so command-line Git (system and global configuration off) runs them. Where a layout depends on a library (a separate Git directory, finding the repository, nested repositories, ignore rules), git2dart and git_dart run them too.

### What the prototypes showed

- **Plumo already hides Git and sync metadata.** `visibleEntries` and the index rule leave out `.git`, `.plumo`, `.gitignore`, and anything inside a dot-named folder. Notes beside a nested repository's `.git` are ordinary notes in the tree.
- **Layout 1:** copying the vault folder copies its whole history and any identity file in it, so two vaults on one device can claim the same identity. Moving `.git` aside to app support turns sync off without touching a note; moving it back restores the history.
- **Layout 2a with command-line Git** (`--git-dir` and `--work-tree`, or `core.worktree`): nothing is written into the vault, and command-line Git run inside the vault finds no repository.
- **Layout 2a with git2dart:** `Repository.init` with a separate working directory **writes a `.git` file into the vault** (layout 2b). A bare init followed by `core.bare=false` and `core.worktree` gives 2a; `Repository.open` on the Git directory then finds the working tree.
- **Layout 2a with git_dart:** `Repository.at(gitDirectory, workTree: vault)` stages and commits without writing into the vault. It does not record `core.worktree`, so other tools must be told the working tree.
- **A moved vault (layout 2):** command-line Git (`must be run in a work tree`) and libgit2 (`failed to resolve path`) both refuse to open. Neither reports the notes as deleted.
- **A binding pointing at the wrong folder (layout 2):** status shows every note of the vault as deleted and the other folder's files as untracked. A sync that staged everything would delete the vault on every device. Plumo must check the vault's identity before every sync (ADR-015).
- **Finding the repository:** git_dart's `Repository.open` **walks up into a parent repository** and lists files outside the vault (`Taxes/2026.xlsx` in the prototype). git2dart's `Repository.open` does not walk up. Command-line Git in a vault without `.git` walks up, so external tools may see the vault as part of a parent repository.
- **A nested repository inside a vault** (all three backends): status shows the folder as one opaque entry (`?? Code/`). `git add Code` records a link to the inner repository (mode 160000), not its notes, so notes inside it would silently not sync.
- **Layouts 3 and 4, files beside the vaults:** everything else under the repository root is untracked and one `add -A` away from being committed (`Taxes/2026.xlsx` again). An allow-list `.gitignore` (`/*`, then `!/.gitignore`, `!/.plumo/`, `!/Personal/`, `!/Work/`) contains it with command-line Git and libgit2. **git_dart does not re-include negated folders**: with the same file it reports only `.gitignore`, so every vault would silently drop out of sync.
- **Layout 4, turning sync off for one vault:**
  - untracking it on one device (`git rm --cached`, then ignoring it) **deletes that vault's notes on the other device** at its next pull;
  - a device-local sparse checkout instead **removes the vault's notes from that device's disk**.
  Neither keeps the notes where they are on every device. Turning one vault off safely means moving it out of the workspace first: a migration.
- **Layout 4, failure isolation:** a conflicting edit in `Work` stops Git's merge for the whole workspace. `Personal`'s clean change is applied but cannot be committed or pushed until `Work` is resolved. App-level merging with conflict copies could let the merge commit complete, but every vault still shares one commit, push, and failure.
- **Layout 2 with one remote for several vaults:** each vault's repository pushes to its own branch (`vaults/<id>`) of one remote. A second device lists the vaults from the remote's branches, takes one, and gets only its notes. Stopping sync there removes the binding only; the notes and the remote branch stay.

### Comparison

| Criterion | 1: `.git` in vault | 2a: Git directory outside | 3: parent repository | 4: shared workspace |
|---|---|---|---|---|
| Windows vault anywhere | In place, no move | In place, no move | Captures the parent folder's other files, or the vault moves into a new parent | Every vault must be inside the workspace root: existing vaults are copied in (migration) |
| Android app storage, several vaults | One repository per vault folder | Git directory in app support, vault in documents: matches ADR-007's split | Same as 4 | `<documents>/Plumo/` is a natural root, but then every vault on the device is in it |
| External Git tools | Work fully; can also change the repository under Plumo (branches, rebases, user config) | See no repository (2a); 2b lets them in on request | Work on the parent | Work on the workspace |
| Existing repositories | Adopting means Plumo commits into the user's history, with their configuration (`autocrlf`, filters, LFS) | Independent of an existing `.git` in the vault, which is confusing: two histories of the same files | A parent repository may already exist | Same as 3 |
| Nested repositories | Opaque; notes inside do not sync (all layouts) | Same | Same | Same |
| Turning sync on and off | On: create `.git` in the vault. Off: move `.git` aside. Notes untouched | On: create a Git directory. Off: drop the binding. Nothing in the vault changes | As 4 | Off for one vault: untracking deletes it elsewhere, a sparse checkout deletes it here; safe only by moving it out |
| Backup and restore | A copy of the folder carries the history (also into OneDrive or Dropbox, which can corrupt a live `.git`) | A copy carries the notes only; history comes back from the remote. Clearing app support loses local history, never notes | As 4 | One backup for all vaults; restoring one vault means extracting it |
| Failure isolation | Per vault | Per vault | Per parent | One conflict, push failure, or corruption affects every vault |
| Shared vault identity and conflict-copy metadata | Tracked file in the vault; copies of the folder duplicate it | Tracked file in the vault; the binding in app support also records the ID, so a mismatch is detectable | Could live at the root, outside the vault | Lives at the workspace root, outside every vault (fits ADR-007 best) |
| Files outside the vault | No, if Plumo never searches upward | No: the working tree is exactly the vault; a wrong binding is the risk, and an identity check closes it | Yes, unless every operation is limited to the vault or an allow-list holds | Yes, unless an allow-list holds; git_dart's allow-list is broken |

### Findings for Plumo, whichever layout

- **Never let a library search upward for a repository.** Open by explicit Git directory and pass the working tree from the vault registry. git_dart's `Repository.open` must not be used.
- **Before every sync, check that the working tree is the bound vault:** the folder exists and its identity matches the binding. A wrong binding looks like a mass deletion.
- **Detect nested repositories and existing `.git` folders** in a vault and tell the user; never sync them silently.
- **Stage only the vault's own paths.** Never stage "everything under the root" without a check.
- The libraries differ on layout 2a: git2dart needs a bare init plus `core.worktree` (its separate-workdir init writes a `.git` file); git_dart works with an explicit working tree but does not record it.

### Recommendation

**Layout 2a**: one repository per vault, its Git directory in app support, the vault folder as its working tree, nothing Git-related written into the vault, and one remote shared by several vaults through a branch per vault. It needs no migration on either platform, turning sync off never touches a note, failures stay per vault, and nothing outside the vault can be included. Its risks (a wrong binding, history not carried by a folder copy, no history for external tools) have checks or acceptable answers. Layout 4 matches the owner's wish for one setup for several vaults, but its costs (migration on Windows, no safe way to stop syncing one vault, shared failures, git_dart's broken allow-list) are structural; branch-per-vault delivers the one-setup part without them. The decision is ADR-015's, for the owner's review.

### Not validated in this slice

These prototypes on Android (they use command-line Git, which Android lacks; layout 2a itself was then run on the emulator, below); a vault on OneDrive or Dropbox while Git writes; Windows junctions and symbolic links inside a vault; a vault on a removable drive that comes and goes; GitHub specifics of branch-per-vault (default branch, branch protection, repository size limits), which are M7's.

### Follow-up: the owner's points before accepting ADR-015

The owner accepted layout 2a as the preferred direction (2026-11-22) and listed six points to close first. Prototypes: `spikes/git_backend/lib/layout2a.dart` (identity, binding, checks), `test/layout2a_test.dart` (24 tests, Windows host), `integration_test/layout2a_test.dart` (Android emulator). ADR-015 is revised with each point and stays Proposed.

**Bare on disk, working tree attached in memory.** A Git directory that records no working tree acts on no folder by itself: command-line Git on it alone says `must be run in a work tree`. git2dart's `setWorkdir` attaches the vault in memory only: reopened, the repository is bare again and the configuration holds no `core.worktree`. git_dart's `Repository.at(gitDir, workTree: vault)` works on a bare directory. Neither writes into the vault. ADR-015 adopts this as the on-disk form.

**1. External tools.**
- Plumo-only: command-line Git in the vault reports `not a git repository`.
- A `.git` pointer file to a bare-on-disk directory is not enough: tools say `must be run in a work tree`. They work only once the directory records the vault as its working tree (`core.bare=false`, `core.worktree`). Then status, log, and discovery from a subfolder all work, and the pointer is never committed (Git excludes `.git` entries).
- A copy of a vault with its pointer: **tools in the copy act on the original vault.** An edit in the copy does not show, and `--show-toplevel` names the original.
- A moved vault with its pointer: tools refuse.
- The trade-off table is in ADR-015, section 2: the pointer gives history to ordinary tools and costs the bare-on-disk safety, protection against tools changing Plumo's repository, and safe folder copies. Proposed: off by default, opt-in per vault.

**2. Relink vault.** `checkWorkTree` returns missing, no identity, another vault, or OK before any Git call. A moved vault is "missing", never "notes deleted". `relink` accepts only a folder with the same vault ID; after it, status from the old Git directory is clean (command-line Git and git2dart). Another vault and a plain folder are refused. An emptied vault that still has its identity passes the check, and the mass-deletion guard then asks before its deletion could be committed. The full flow is in ADR-015, section 3.

**3. Git directory lifecycle.**
- **Lost directory:** a freshly initialized repository shares no history with the remote (`merge-base` finds none) and a plain push is rejected. That signal tells a reset repository from a normal one.
- **Recovery:** fetch the vault's branch into a new directory, then reset the index (not the files) to the remote tip. Every note kept its bytes, and unpushed and uncommitted edits showed as modifications.
- **Limit of recovery:** without the lost base, a note deleted locally and a note added by another device both show as "in the remote, not in the folder". Recovery must ask, never decide.
- **Corruption:** a corrupted object makes `fsck` and libgit2's status fail (`libgit2 error -1`); the notes are untouched and the directory can be set aside. On Windows, Git writes loose objects read-only.
- **Restore of an older directory** (a file-level backup): its HEAD is still an ancestor of the remote, and the folder equals the remote tip, so the changes merge as identical.

ADR-015, section 4, defines the rules: durable state, unpushed work protected, a reset directory never synced normally, the recovery steps, and corruption handling.

**4. Branch per vault.**
- Branch names come from vault IDs (`vaults/<id>`, valid by `check-ref-format`); a title-based name was not valid.
- Fetching one vault's branch into a new directory brought none of another vault's objects (`cat-file -e` of the other vault's blob fails), and only that one branch.
- Pushing one vault's history to another vault's branch was rejected without force.
- The shared repository-level access boundary is documented in ADR-015, section 5: branches separate histories, not access.

**5. Portable metadata.** ADR-015, section 6, separates local app state (registry, binding, Git directory, journals, indexes, credentials) from synchronized vault metadata (`.plumo/vault.json`, `.plumo/conflicts/`), and proposes a narrowly scoped ADR-007 exception for `.plumo/` only.

Conflict-copy identity:
- a copy and its record committed together travel in one commit;
- a classifier recognizes a copy only by its record;
- during an apply, it holds back a file that carries a conflict ID but whose record has not been written yet;
- outside an apply, a user note that merely looks like a copy stays ordinary.

**6. Android emulator** (API 37, x86_64, debug build), both libraries:
- Git directory in app support, bare on disk; vault in app documents, attached in memory.
- Create, commit (CRLF bytes and Cyrillic names kept), status, reopen as after a restart, an edit detected; nothing written into the vault.
- A moved vault is caught by the identity check; another vault's folder is refused; relink to the moved folder gives the expected status.
- **Asked anyway to attach the missing folder: git2dart refuses (`failed to resolve path`), git_dart reports every note deleted** (` D .plumo/vault.json`, ` D Welcome.md`, ` D Заметки/Идея.md`). The identity check before any Git call is what prevents a mass deletion with git_dart; with git2dart it is a second line of defense.

Still not validated: a physical arm64 device and release builds (slice 8, mandatory); GUI Git tools with the pointer file; recovery and relink against real network remotes (slices 4 and 7).

**Copying versus moving a synced vault** (the owner's last identity case). A folder copy carries the same `.plumo/vault.json`. `duplicateIdentities` finds the two folders by ID before anything syncs. Each folder passes the identity check on its own, and status shows no deletions for either, so detection has to come before the check. Making the copy independent rewrites only its identity (a new ID, so its own branch): every note is unchanged, the original's binding then sees the copy as another vault, and the original keeps syncing. A moved vault is one folder with the same ID, relinked cleanly. The deletion guard now asks for confirmation whenever more than half of the tracked notes would be deleted, whatever the vault's size (owner, 2026-11-22). 27 tests in `test/layout2a_test.dart`.

**ADR-015 was accepted by the owner on 2026-11-22**, with these decisions:
- the narrow ADR-007 exception for `.plumo/`;
- no pointer file in the first release;
- confirmation before deleting more than half of the tracked notes;
- branch per vault kept as an option, with the default decided in M7;
- existing repositories refused in the first release.

## Attachments and synchronization architecture

Added to M5 by the owner on 2026-11-22, before Git is selected as Plumo's long-term sync architecture: Markdown notes and binary attachments have different requirements, and Git being a good fit for notes does not make it the best fit for images, PDFs, and other large files. Slice 4 continues as a Git remote-operations prototype; **no backend is selected until this evaluation is accepted.**

**Outcome (recorded 2026-11-28, when this section was rebased onto `master`):** the owner later accepted Git through git2dart (ADR-014) for M6, whose scope is Markdown notes and `.plumo/` metadata only. Attachments stay local until M10, which works under the requirements and recommendation below.

Requirements set by the owner:
- Attachments remain **ordinary local files in the vault**. The user neither knows nor cares whether Git, LFS, or another transport moves them.
- The storage abstraction stays **independent of the sync provider**.
- **No LFS or other backend dependency is added to Plumo** during the evaluation. (The spike gained `crypto` as a dev dependency for SHA-256; Plumo's `pubspec.yaml` is unchanged.)

Code: `spikes/git_backend/test/attachments_test.dart`, 14 tests, Windows 11 host, about 3 minutes. Versions: command-line Git 2.47.1 and git-lfs 3.6.0 (both as the reference; neither exists on Android), git2dart 0.5.6 with libgit2 1.9.7. Remotes are local bare repositories reached through `file://` URLs, so Git uses its pack protocol and git-lfs its standalone file transfer, as against a server. Attachments are random bytes, as incompressible as JPEG, PNG, or PDF content; 6 MiB stands for a large phone photo. Transfer sizes are Git's own progress figures for large transfers, and the size of the thin pack the sender's `pack-objects` builds for small ones (Git prints no figure for those).

### What git2dart actually does with Git LFS

Established from the git2dart 0.5.6, git2dart_binaries 1.14.1, and git_dart 0.4.0 sources and by tests, not assumed:

- **No LFS support anywhere in the stack.** Neither git2dart nor git2dart_binaries mentions LFS. libgit2 registers only its built-in `crlf` and `ident` filters: `git_filter_lookup("lfs")` returns null (test).
- **Configured filter drivers are not run.** `git lfs install --local` writes `filter.lfs.clean`, `smudge`, `process`, and `required` into the repository's configuration. libgit2 runs no external filter commands, so git2dart's `Index.add` stored the **whole 6 MiB file** as the blob where Git with git-lfs stored a 132-byte pointer. A repository staged this way is inconsistent for every git-lfs user of it.
- **Status depends on the stat cache.** In a clean LFS repository made by Git, git2dart's status (with the slice-2 flags) is clean while the index's timestamps match the file. Once the file is written again with **identical bytes**, it reports ` M Assets/photo.jpg`: libgit2 hashes the raw file and compares it with the pointer blob. Git with git-lfs still reports it clean. Any rewrite, a restore, or a copy from another device would make every attachment look modified.
- **Clone and checkout write pointer text** (`version https://git-lfs.github.com/spec/v1`, `oid sha256:…`, `size …`) into the working tree instead of the image.
- **Push sends Git objects only.** git-lfs uploads objects from its `pre-push` hook; libgit2 runs no hooks, and Plumo turns hooks off for every backend (slice 2). With hooks off, command-line Git pushed the pointers and **the LFS store stayed empty**; a clone with git-lfs then failed (exit 128) while downloading the missing object. One such push breaks the repository for every other device.
- **A custom filter is not available as an API.** libgit2's `git_filter_register` is present in git2dart_binaries' raw generated bindings, but git2dart wraps none of it. A Dart filter would need native callbacks invoked on whichever thread runs libgit2, and an LFS transfer client would still be missing. Plumo does not need a filter anyway: it builds commits from bytes it holds and never checks note files out (constraint 4).
- **Shallow fetch:** libgit2 1.9's fetch options have a `depth` field, but git2dart's `fetch` and `clone` never set it, so a shallow first sync needs raw calls too.
- **git_dart** can carry an in-process clean/smudge pair (`FilterDriver`), but it supports no `filter-process` protocol and has no LFS transfer client either.

**Conclusion:** with either library, "Git LFS" means Plumo implements the LFS client itself: pointer creation, the batch API, the transfer, verification, a local object cache, and the status of attachment paths. The prototype below shows that this works without filters, hooks, or a checkout, and that the result is an ordinary LFS repository for git-lfs.

### Workloads and results

| | Workload | Result |
|---|---|---|
| W1 | Ten 6 MiB images, one commit | Pushed 60.0 MiB; the remote holds 60.0 MiB; a fresh clone receives 60.0 MiB. |
| W2 | One 6 MiB image replaced ten times, each version pushed; a second device pulls after each | Every incremental fetch 6.0 MiB. The remote holds all 11 versions (66.0 MiB, unchanged by `gc`); a fresh clone receives 66.0 MiB for one 6 MiB image. |
| W3 | Ten 4 KiB edits in place of an uncompressed 6 MiB file (TIFF, layered design file) | Thin-pack deltas: each push and fetch 4.6 KiB. The remote's loose objects grew by 60.0 MiB until `gc` packed them to 6.1 MiB; a fresh clone receives 6.1 MiB. Re-saved JPEG, PNG, or PDF files change almost every byte and behave like W2. |
| W4 | The same 6 MiB scan saved on two devices, at the same path and once more under another name | Stored once (remote 6.0 MiB after `gc`, merge without conflict). **Not transferred once:** device B fetched 6.0 MiB it already had, because negotiation is by commits, not by content. For B's push, command-line Git's default sparse walk would send 6.0 MiB again for the new path (0.5 KiB with the full walk); git2dart wrote 1.6 KiB. |
| W5 | One image replaced differently on two devices | `CONFLICT (content)`. The index keeps base, this device's, and the other device's versions (stages 1, 2, 3); the working tree keeps this device's. Git can only detect; keeping both is the app's job. |
| W6 | The ten W1 images deleted and pushed | Nothing freed: the remote still holds 60.0 MiB after `gc --prune=now`, and a fresh clone of a vault with no attachments receives 60.0 MiB. Only rewriting history on every device and the remote frees it. |
| L1 | W2 through Git LFS | Remote Git objects 4.6 KiB; the LFS store holds all 11 versions (66.0 MiB); a fresh clone receives 4.4 KiB of Git objects and 6.0 MiB of LFS objects (current version only). |
| L2 | LFS push with hooks off | LFS store empty; clone with git-lfs fails; clone skipping the smudge has pointer text in place of the image. |
| P1 | Plumo-built LFS pointers with git2dart | The vault keeps the real photo. Plumo stores the object under its SHA-256 in the remote's LFS store (standing in for an upload through the batch API), builds the pointer blob and trees in memory, commits, and pushes with git2dart. Remote Git objects 1.7 KiB. Command-line Git with git-lfs clones it and gets the real photo; a second git2dart device reads the pointer from the fetched tree, fetches and verifies the object, and writes the ordinary file. |
| P2 | A content-addressed store (SHA-256, atomic writes, verified reads) | The scan at three paths on two devices is uploaded once. 11 cover versions plus the scan: 72.0 MiB; collecting everything not referenced by the last three synced states frees 48.0 MiB, and every kept reference still reads back. |

### The five architectures compared

1. **Git for the whole vault**, attachments as ordinary blobs.
2. **Git + Git LFS** as git-lfs does it: filters and hooks.
3. **Git for Markdown and metadata, attachments in a separate content-addressed layer**: the vault keeps ordinary files; the Git tree records a reference for each attachment path (either an LFS-format pointer at the attachment's own path, as in P1, or a manifest under `.plumo/`); objects move through an attachment store behind a provider-independent port. The LFS batch API of the Git host is one possible store, implemented by Plumo, not by git-lfs.
4. **File-based synchronization** (WebDAV, or a Syncthing-style peer protocol) for the whole vault.
5. **A dedicated, provider-independent sync backend** (a Plumo sync service, hosted or self-hosted).

| Criterion | 1: Git only | 2: Git + git-lfs | 3: Git + content-addressed layer | 4: File-based | 5: Dedicated backend |
|---|---|---|---|---|---|
| Repository growth, history | Every version of every attachment forever (W2, W6) | Git stays small; the LFS store keeps every version (L1) | Git stays small; the store keeps what the retention rule keeps (P2) | No history unless the app keeps one; the server holds the current files | As designed |
| Large first sync | All history (66 MiB for one 6 MiB image); git2dart cannot fetch shallow | Current versions only | Current versions only, or fewer with lazy download | Current files | Current files |
| Incremental transfer | Each new version in full; deltas only for in-place edits of uncompressed files (W3) | Each new version in full | Each new version in full, once per content | Each changed file in full, per file | As designed (chunking possible) |
| Binary versioning and conflicts | Detected, three versions kept in the index (W5); history keeps them | Detected through the pointers | Detected by comparing the reference with the base reference; the app keeps both | Last-writer or conflict files; a base exists only if the app keeps one | As designed |
| Deduplication | Storage yes; transfer no for independent additions (W4) | Storage and transfer by SHA-256 | Storage and transfer by SHA-256 (P2) | None across paths | As designed |
| Offline and lazy download | Everything is local; no lazy download | Lazy possible (pointer without object) | Full by default; lazy possible as tracked state in app support | Full, or provider-specific | As designed |
| Deletion, recovery, GC | Recovery from history; space never reclaimed short of rewriting history everywhere | Recovery from history; on GitHub, LFS objects are deleted only by deleting the repository | Recovery while retained; space reclaimed by a collection rule Plumo controls | Provider trash or versioning, if any | As designed |
| Hosting, quotas, portability | Any Git host; GitHub warns above 50 MiB per file, rejects above 100 MiB, recommends repositories under 1 GB (5 GB strongly) | LFS on GitHub, GitLab, Bitbucket, Gitea/Forgejo; GitHub Free: 10 GiB storage and 10 GiB transfer a month, then paid or blocked | Store chosen per account: LFS on the same host (same credentials), WebDAV, S3-compatible storage; swappable behind the port | Many WebDAV providers and self-hosting; a peer protocol needs no server but needs devices online together | Plumo or the user runs and pays for a service |
| Windows and Android complexity | Lowest: the Git backend already in the spike | High: git-lfs is a program that cannot run on Android; Plumo would reimplement it anyway (see above) | Moderate: a pointer or manifest format, an HTTP client for one store, a local object cache, status of attachment paths, GC | Moderate for WebDAV, without history or atomic multi-file commits; very high for a peer protocol (Android background limits) | Highest: server, accounts, security, operations |
| Fit with app-owned storage and writes | Good for bytes, but git2dart has no streaming blob API, and blobs are read whole | Poor: built on filters, hooks, and checkout, which Plumo does not use | Good: Plumo hashes, verifies, and writes through its storage; the Git tree never holds attachment bytes | Good, but conflict policy and the merge base move into the app | Good, as designed |

### Findings for Plumo, whichever architecture

- **What enters Git history stays there** (W6). Whether attachments go into Git must be decided before the first release syncs one: removing them later rewrites history on the remote and on every device.
- **Git is not content-addressed on the wire** (W4): two devices adding the same photo both transfer it. A content-addressed layer asks "do you have this hash?" before sending.
- **Binary conflicts are never merged.** Detection works in every architecture with a base; the resolution is keep this, keep the other, or keep both, with the other version as a conflict copy under the M5 rules (`docs/16-conflict-resolution.md`, tier 5).
- **A missing attachment is never a deletion.** With lazy download, "not downloaded yet" is state in app support, never a placeholder file in the vault, and sync must not read an absent file as deleted.
- **Garbage collection must respect offline devices.** An object may be referenced by a state another device has not pushed yet; collection keeps everything referenced by retained history and by anything unreferenced for less than a grace period.
- **Plumo's write path holds whole files in memory** (`VaultStorage.writeBytes` takes a `List<int>`, and git2dart reads blobs whole). Large attachments on Android need a streamed, hash-verified write through Plumo's storage (temporary file, then atomic rename).

### Recommendation

- **Markdown and synchronized metadata: Git** stays the candidate, with slice 4 onward continuing as planned.
- **Attachments: option 3.** Ordinary files in the vault; content-addressed objects (SHA-256) behind a provider-independent attachment-store port (has, put, get, list, delete); the Git tree records the reference. Within the Git adapter, prefer **LFS-format pointers at the attachment's own path** over a private manifest: it is an open format, and ordinary git-lfs clones get the real files (P1). The host's LFS store is one candidate store, with the credentials Git already has.
- **Reject option 2 as git-lfs does it**: its filters and hooks do not exist in Plumo's Git stack and cannot be relied on (the git2dart findings above, and L2). Option 3 with LFS pointers keeps everything option 2 offers, under Plumo's control.
- **Reject option 1 for attachments** beyond a first release that does not sync them: history growth, full-history first syncs, no reclaimable space, and GitHub's per-file and repository limits.
- **Option 4 is not a replacement for Git for notes** (no history, no merge base, no atomic multi-file commit), but WebDAV is a good candidate **store** for option 3, where objects are immutable and keyed by hash.
- **Reject option 5 for now**: running a service contradicts the personal-use, no-companion-service goals. The port keeps it possible later.
- Still open after the owner's review (below): whether lazy download is in the first attachment release (proposed: no; full download, offline-first).

### Owner's review (2026-11-22)

**Approved in principle:** Git for Markdown and synchronized metadata, with a separate content-addressed attachment layer. Nothing is implemented, no attachment dependency is added to Plumo, and this evaluation stays on its own branch, unmerged. Requirements the attachment design must meet before it is settled:

1. **The canonical model is independent of Git LFS.** The attachment model and the store interface name objects by content hash and size only. LFS pointer encoding, `.gitattributes`, and the LFS batch API belong in the Git adapter (and an LFS store adapter), never in the model, the port, or the UI.
2. **Vault files are always the real bytes, never pointer text.** The Git adapter computes attachment status itself (the file's hash against the reference in the tree or index), stages attachment references itself, and never lets libgit2 check out, reset, or restore an attachment path. Required tests, for the attachment milestone:
   - status: an unchanged attachment is clean, including after it is rewritten with identical bytes, restored, or copied from another device (git2dart's own status reports these as modified; see above);
   - staging: what enters the index for an attachment path is the reference, never the file's bytes, and never a pointer computed from a partly written file;
   - checkout and fetch: no attachment path receives pointer text, on either platform;
   - materialization: a downloaded object reaches the vault only after its hash and size are verified, through Plumo's storage, atomically.
3. **Objects before commits.** Every object a commit references is uploaded and verified on the store (present, with the expected size and hash) before that commit is pushed. A remote Git tree never references a missing object; an upload failure stops the push and leaves the commit local and retryable. L2 shows what happens otherwise.
4. **Garbage-collection safety.** An object is preserved while it is referenced by:
   - any commit in retained history (deleting or replacing a current attachment never makes its old object disposable by itself);
   - an unresolved conflict, or a conflict copy, on any device;
   - a device that has not synchronized since the object was last referenced: devices that may still push a reference are not knowable, so collection needs a per-device record of the last synchronized state, or a conservative grace period, or both;
   - an upload in progress (objects are written before the commits that reference them, requirement 3).
   Collection is a separate, explicit operation; sync never deletes objects. Its rule is part of the attachment design, with a test for each case above.
5. **Streaming and atomic materialization before large attachments.** Hashing, upload, download, and verification stream through bounded buffers; downloads go to a temporary file in the same folder, are verified, then renamed into place. Whole-file loading (`VaultStorage.writeBytes` with a `List<int>`, git2dart's whole-blob reads) is not acceptable long term, especially on Android. Until streaming exists, large attachments are not supported.
6. **GitHub LFS is a candidate, not the default.** On GitHub, deleted LFS objects free no quota short of deleting the repository, so retention and long-term storage cost decide it. A **deletable object store** (WebDAV or S3-compatible) is evaluated alongside it, on the same criteria, before a default is chosen.

**M6 scope:** synchronization covers Markdown notes and `.plumo/` metadata only. Other files stay local and are shown clearly as not synced; none enters Git history. Attachment synchronization is a later milestone.

### Not validated

The 14 workload tests ran on the Windows host only, against local `file://` remotes. Not validated:
- **Android:** no run at all (no command-line Git or git-lfs there; git2dart's behavior is the same libgit2 code, but not observed on a device).
- **A real LFS server:** GitHub's batch API, authentication, transfer quotas, storage billing, and rate limits; no hosted LFS was used.
- **Files above 100 MiB:** every workload used 6 MiB files.
- **Streaming and memory behavior:** none of the code streams; peak memory was not measured on either platform.
- **A deletable object store:** no WebDAV or S3-compatible store was exercised.
- **Garbage collection with several devices offline**, and any of the GC cases in requirement 4.
- Windows paths and long file names for attachments; the time and battery cost of hashing large attachments on Android.

## Slice 4: remote operations

Started 2026-11-22. Code:
- `spikes/git_backend/lib/remote_backends.dart`: an adapter per candidate;
- `lib/secrets.dart`: loading and redaction;
- `lib/cutting_proxy.dart`: the interrupting proxy;
- `lib/remote_scenarios.dart`: the private-repository checks;
- tests: `test/remote_public_test.dart`, `test/remote_private_test.dart`, `test/secrets_test.dart`, and `integration_test/remote_test.dart`.

**Status (2026-11-22):** every check passes for both candidates on Windows and in the **ARM64-only release build under the emulator's ARM64 translation**, against the owner's private test repository (results below). Not run: revoked and expired tokens, because none were configured. The owner replaced the physical arm64 device with ARM64 translation for M5 (2026-11-22).

### Credential handling, both candidates

- Credentials are asked from a callback at operation time and never put into a URL (an adapter refuses a URL with user information). git2dart passes them to libgit2's credential callback; git_dart sends them as an `Authorization` header.
- **git_dart sends credentials with every request, before the server asks;** git2dart only when the server challenges. With git_dart, a token given for an anonymous clone of a public repository was refused at clone time.
- Every message is passed through a `Redactor`, which removes known secrets, GitHub token shapes, and credentials in URLs. Secrets load from the environment or the git-ignored `.secrets.local` and are never printed (only which keys are set).
- With a made-up token, a push to a public repository was refused by both (git2dart `Incorrect credentials`; git_dart `the credentials … were refused`). The token appeared in no outcome and in no file of the repository.

### TLS, verification on

| Check | git2dart (Windows) | git_dart (Windows) | git2dart (Android emulator) | git_dart (Android emulator) |
|---|---|---|---|---|
| Anonymous clone of a public GitHub repository | ok | ok | ok | ok |
| expired.badssl.com | refused | refused | refused | refused |
| self-signed.badssl.com | refused | refused | refused | refused |
| wrong.host.badssl.com | refused | refused | refused (`hostname does not match certificate`) | refused |
| untrusted-root.badssl.com | refused | refused | refused | refused |
| Missing host | network failure | network failure | — | — |

- git2dart on Windows reports every certificate failure as `GIT_ERROR_HTTP: unknown certificate check failure`, which points to the Windows HTTP stack doing the verification. On Android it reports `GIT_ERROR_SSL` with the reason.
- **git2dart on Android verifies against a CA bundle bundled with `git2dart_binaries`** (Mozilla data as of 2025-11-04, 148 roots), installed by `PlatformSpecific.initialize()`, not against Android's system trust store. User-installed and enterprise roots are therefore not trusted, and the bundle only changes when the package is updated. git_dart uses `dart:io`, which uses the platform's trusted roots.
- The emulator runs are API 37: x86_64 debug builds, and the ARM64 release build below.

### Interruption

- A local CONNECT proxy forwards TLS unchanged (it never sees plaintext) and can cut the tunnel after a number of bytes.
- **It must run in its own isolate:** git2dart's network calls are synchronous FFI calls that block the calling isolate. The first version, in the same isolate, deadlocked, and the test timeout could not fire either. This confirms that git2dart has to run on an isolate of its own in Plumo.
- Against public GitHub: both fetch through the proxy; when it cuts the tunnel, both fail in a controlled way (git2dart a network error, git_dart a TLS handshake error, since the cut came during the handshake), and both fetch normally afterwards.
- The private checks cut a fetch and a push about 200 KB into a roughly 1 MB transfer, then check that refs are unchanged and the next attempt completes. On Windows, command-line Git's `fsck` checks both clones.

### Other findings so far

- libgit2 can return success from a push while the server refused a ref. The refusal only arrives through the push-update-reference callback, which the adapter checks.
- git_dart takes its HTTP client from a global factory, so a second instance with other settings changes the first one's; the adapter installs its client at every operation.
- git_dart's push runs the `pre-push` hook unless `noVerify` is set; the adapter sets it, as well as `HookRunner.none`.

### Authenticated checks against the private repository

The private GitHub test repository is reached with a fine-grained token limited to it. The token is read from the git-ignored `.secrets.local` and never printed. Each run uses a disposable branch `m5-spike/<backend>-<random>` and deletes it at the end.

| Check | git2dart Windows | git_dart Windows | git2dart ARM64 (release, translated) | git_dart ARM64 (release, translated) |
|---|---|---|---|---|
| Clone over HTTPS, token from the credential callback | pass | pass | pass | pass |
| No URL carried a credential; none stored in the repository | pass | pass | pass | pass |
| Push a new branch; second clone sees it; fast-forward push | pass | pass | pass | pass |
| Non-fast-forward push refused, remote still at the previous commit | pass | pass | pass | pass |
| Made-up token: controlled authentication error, token not in the message | pass | pass | pass | pass |
| Revoked token, expired token | not run | not run | not run | not run |
| Fetch cut after about 200 KB: controlled failure, refs unchanged, next fetch completes | pass | pass | pass | pass |
| Push cut after about 200 KB: controlled failure, remote unchanged, next push completes | pass | pass | pass | pass |
| Disposable branch deleted | pass | pass | pass | pass |
| `git fsck` of both clones afterwards (Windows only) | clean | clean | — | — |

The token appeared in no test output and no logcat. The probe deleted the pushed secrets file as soon as it had read it, and the emulator's app data and logcat were cleared afterwards.

**Messages the libraries give** (classified by the adapter; all are controlled failures):
- Non-fast-forward:
  - git2dart: `GIT_ERROR_REFERENCE: cannot push because a reference that you are trying to update on the remote contains commits that are not present locally`;
  - git_dart: `rejected: not a fast-forward`.
- Made-up token:
  - git2dart: `GIT_ERROR_INVALID: Incorrect credentials.`;
  - git_dart: `the credentials for <url> were refused`.
- Cut fetch:
  - git2dart on Windows: `GIT_ERROR_OS: failed to read data: The server returned an invalid or unrecognized response` (classified *other*);
  - git2dart on Android: `GIT_ERROR_SSL: SSL error: received early EOF` (classified *tls*);
  - git_dart on both: `HttpException: Connection closed while receiving data`.
- Cut push:
  - git2dart on Windows: `failed to write chunk header: The connection with the server was terminated abnormally`;
  - git2dart on Android: `SSL error: syscall failure: Connection reset by peer`;
  - git_dart: `SocketException: Write failed`.
- **Classifying a dropped connection is unreliable.** The same interruption is reported as a network, TLS, or unrecognized failure depending on the library and the platform. Plumo must not tell the user "the certificate is invalid" for a dropped connection: a TLS failure should be reported as such only when it happens during the handshake, or the message should say "the connection failed" with the detail logged.

**Found on the way:**
- **A token without Contents permission is refused with HTTP 403 on clone**, a controlled authentication error in both libraries. The owner's first token had only Metadata read. GitHub's API told the two apart: `/user` worked, `/repos/<repo>/contents` returned 403 with `X-Accepted-GitHub-Permissions: contents=read`. M7's account flow should check the token's repository access and say what is missing, rather than show a bare 403.
- **The test repository was empty.** Clone, branch, and first push into an empty repository work in both libraries; the adapters start the branch on an unborn HEAD.
- **GitHub makes the first branch pushed into an empty repository its default branch,** and then refuses to delete it. The first, failed git2dart run therefore left `m5-spike/git2dart-…` on the remote as its default branch. Clones then check that branch out: libgit2 creates it locally, and git_dart did too.
- **git2dart lost libgit2's error message there:** `Branch.create` on a name the clone had already created threw `GIT_ERROR_NONE` with no text. The adapter now reuses an existing local branch at the same commit. For Plumo: never assume a fresh clone has no local branches, and wrap git2dart errors so an empty message still says what failed.
- **For Plumo's first sync into an empty remote (M6, M7):** the first branch pushed becomes the remote's default branch. With branch per vault (ADR-015) that would be some vault's branch, so the provisioning flow should set the default branch deliberately (for example to a small `main` that holds no vault).

**Left on the remote:** the branch `m5-spike/git2dart-…` from the failed run, as the repository's default branch. The owner can set another default branch and delete it, or recreate the test repository.

### ARM64 release build under translation

The owner accepted the Android emulator's ARM64 translation in place of a physical device for M5 (2026-11-22), provided it proves that ARM64 libraries actually load and execute, not the app's x86_64 build.

**Why translation and not an arm64-v8a image:**
- The SDK offers arm64-v8a system images (Android 34: `arm64-v8a-34_r04.zip`, about 705 MB) and an `qemu-system-aarch64` binary.
- On this PC (AMD Ryzen 5 1600X, x86_64) such an image runs only under full software emulation, without hardware acceleration.
- The owner declined the download.
- The installed x86_64 Google Play image (API 37) lists `x86_64,arm64-v8a` as its ABIs, with `ro.dalvik.vm.native.bridge=libndk_translation.so`.

**The build:**
- `PLUMO_ABI=arm64-v8a flutter build apk --release --target-platform android-arm64 -t lib/main_probe.dart`.
- The probe is `spikes/git_backend/lib/main_probe.dart`. It logs `PLUMO_M5_PROBE` lines to logcat and ends with `RESULT: PASS` or `RESULT: FAIL <n>`.
- `git2dart_binaries` ships prebuilt libraries for four ABIs, and `--target-platform` alone left x86_64 and 32-bit ARM copies of libgit2, libssl, libcrypto, libssh2, and libdartjni in the APK. Android would then have installed the x86_64 ones. The spike's Gradle file therefore excludes every other ABI when `PLUMO_ABI` is set; `abiFilters` did not remove the plugin's prebuilt libraries.
- Result: 8 libraries, all under `lib/arm64-v8a/`. `libgit2`, `libflutter`, `libapp`, and `libssl` have ELF machine `0xB7` (AArch64).

**Proof that ARM64 code executes:**
- Package manager: `primaryCpuAbi=arm64-v8a`, `secondaryCpuAbi=null`, a non-debuggable release install. With no x86_64 code in the APK, there is nothing else to run.
- In the app's own process: `Abi.current()` is `android_arm64` and `Platform.version` says `on "android_arm64"`. The Dart VM reports the ABI it was compiled for, which here is the ARM64 `libflutter` and `libapp`.
- `/system/lib64/libndk_translation.so` is mapped into the process.
- The translated ARM64 libraries do not appear in `/proc/self/maps` by name (they are loaded by the translator), so maps are not the evidence. The first probe's check for them was wrong and was removed.
- libgit2 1.9.7 answers FFI calls and runs everything below.

**Results** (API 37 image, ARM64 translation, release build): `RESULT: PASS`.
- **Local operations:** all 26 applicable matrix scenarios of slice 2 pass for both candidates in app-private storage. That is 13 per candidate; git_dart's deletion-of-the-last-file defect matches its pinned form.
- **TLS:** both clone the public GitHub repository over HTTPS with verification on. Both refuse expired, self-signed, wrong-host, and untrusted-root certificates:
  - git2dart reports `GIT_ERROR_SSL` (`the SSL certificate is invalid`, `hostname does not match certificate`);
  - git_dart reports `HandshakeException`.
- **Private repository:** not run yet; it waits for the owner's test repository and token.

**Found on the way:**
- **Release builds need the INTERNET permission in the main manifest.** Flutter's template grants it only to debug and profile builds, so every host lookup failed in the first release run. Plumo's own `android/app/src/main/AndroidManifest.xml` has no INTERNET permission either; sync (M6) must add it.
- **The failure classifier read "badssl.com" as a TLS error** because the host name contains "ssl", so the first run's four "refused" results were false. It now removes host names before matching and checks resolution failures first. Tests pin the exact messages.

**Secrets for a release build:** `run-as` refuses a non-debuggable app, so the probe reads `m5.secrets` from the app-specific external files folder (`/sdcard/Android/data/io.github.artemsuvorov.git_backend/files/`). adb can write there (checked with an empty file), and the probe deletes the file as soon as it has read it. Only a disposable test emulator ever holds it.

**Not validated by translation:**
- an ARM CPU itself: timing, memory ordering, performance;
- a vendor's TLS and file-system behavior;
- the 16 KB page-size images;
- these remain the physical device's pre-release check.

### Hygiene after the authenticated run (2026-11-22)

The owner changed the remote's default branch, deleted all test tokens, and removed `.secrets.local`.
- **Local state:**
  - `.secrets.local` is absent, and no `PLUMO_M5_*` variables are set;
  - no tracked file in either worktree holds a token-shaped value, apart from the made-up test value in `secrets_test.dart`, and no commit on any branch adds one;
  - the README's example block holds placeholders, and the working tree is clean;
  - the spike's leftover temporary test folders were removed (none held credentials).
- **The remote** could not be checked without credentials: it is private, anonymous Git asks for a user name, and the API answers 404. Its default branch and any leftover test branches are for the owner to confirm.

## Slice 5: divergence and conflict inputs

Done 2026-11-22, with local repositories only (no network, no token). Code:
- `spikes/git_backend/lib/merge_inputs.dart`: the input model and builder;
- `lib/history_readers.dart`: one reader per candidate;
- `lib/conflict_copy.dart`: the conflict-copy prototype;
- tests: `test/divergence_test.dart` (23 tests) and `test/conflict_copy_test.dart` (2 tests).

### Method: two independent devices

- Every scenario has a local bare remote and two device clones, A and B. Each device's changes are made by command-line Git, in its own process and its own repository.
- A pushes to `main`. B's diverged work goes to a side branch (B's own push to `main` would be refused as non-fast-forward), so that both devices can fetch both sides.
- Each device then reads the divergence **from its own point of view**, through each candidate.
- Expected changes are checked against command-line Git (`git diff --name-status -M`, `git cat-file`), not only between the candidates.
- A deliberately wrong expectation was confirmed to fail for both candidates.
- Limit: both devices' views are read in one test process. The repositories and the Git processes that changed them are independent, but the Dart code reading them is not.

### The backend side of the MergeEngine input contract (draft)

A backend implements `HistoryReader`:
- the revision a ref points to, with its stable ID and committer time (a hint for later ordering, never a clock);
- the merge base of two revisions, or none;
- the changes between two revisions, with renames detected;
- the bytes of a blob.

`buildMergeInput` turns that into one `FileInput` per note:
- the base path and base blob;
- what each side did (unchanged, added, modified, deleted, renamed), with the result path and blob on that side;
- the case:

| Case | Meaning |
|---|---|
| `localOnly`, `remoteOnly` | only one side changed the note |
| `identical` | both made the same change (same result path and content, or both deleted it) |
| `bothModified` | both modified it in place, differently: the MergeEngine's three-way case |
| `deleteVsEdit` | one side deleted it, the other edited or renamed it |
| `renameVsEdit` | one side renamed it, the other edited it in place |
| `renameVsRename` | both renamed it, to different paths |
| `addVsAdd` | both added a note at one path with different content, or one added at a path the other renamed into |
| `noBase` | no common history: nothing may be merged automatically (ADR-006) |

No merge rule is applied; deciding a result is the MergeEngine's job, in M6.

**Conflict ID:**
- It is a SHA-256 over a canonical descriptor: the vault ID, the base path and blob, and each side's operation, result path, and blob.
- The two sides are sorted before hashing, so "local" and "remote" do not matter (owner, 2026-11-21 and 2026-11-22).
- For rename conflicts, the descriptor carries both destinations; for rename vs. edit, the original path, the destination, and both resulting versions.
- Only cases that need resolution get an ID.

### Results

Both candidates, from both devices' views:

| Scenario | Expected case | git2dart | git_dart |
|---|---|---|---|
| Disjoint edits (A edits one note, B another) | `localOnly` / `remoteOnly` | pass | pass |
| Overlapping edits of one note | `bothModified` | pass | pass |
| The same edit on both devices | `identical` | pass | pass |
| Delete here, edit there | `deleteVsEdit` | pass | pass |
| Edit here, delete there | `deleteVsEdit` | pass | pass |
| Deleted on both devices | `identical` | pass | pass |
| Rename here, edit there | `renameVsEdit` | pass | pass |
| Renamed differently on each device | `renameVsRename` | pass | pass |
| Added at one path on both devices | `addVsAdd` | pass | pass |
| Several conflicts beside clean changes | each note its own case | pass | pass |
| No common history (a reinitialized repository) | `noBase` for every differing note | pass | pass |

For every scenario:
- both views agree on the base;
- every case on B is A's with local and remote swapped;
- every conflict ID is the same on both devices;
- every side's changes match `git diff --name-status -M`;
- every blob matches `git cat-file`.

Two different conflicts on one note get different IDs.

Both libraries' rename detection agreed with command-line Git on these cases:
- git2dart with `findSimilar(renames)` at the default threshold of 50;
- git_dart with `detectRenames`.

### Conflict copy

- `writeConflictCopy` resolves a both-modified conflict as "keep both". It writes, in this order:
  1. the record `.plumo/conflicts/<conflictId>.json`;
  2. the other version as `<title> (conflict <first 12 of the ID>).md` beside the note;
  3. the note itself.
- Everything written is derived from the conflict alone, never from the device or the time.
- **Two devices, one logical copy.** A and B each resolved the same conflict on their own, and wrote the same conflict ID, copy path, and record bytes. Command-line Git then merged their two resolutions **without a conflict**, leaving one copy, for both candidates.
- **The copy syncs with its identity.** A third device cloned the result and received the copy and its record in the same commit. It recognized the copy by its record; the name alone does not make a copy (slice 3's classifier).
- **Out of links and backlinks,** with Plumo's own `NoteLinkResolver` and wiki-link locator:
  - Once recorded copies are left out of the note list, a link to the copy's title no longer resolves, and the copy no longer counts as a backlink of the note it links to.
  - Without the exclusion it would be both.
  - Links to the original note resolve as before.

**A design point for the conflict-copy ADR.** For two devices to produce one logical copy, the choice of which version stays in the note and which goes into the copy must be canonical. "This device's version stays" would make each device write a different copy, and the two copies would then conflict with each other. The prototype keeps the version with the lower content ID. Users may not accept that one device sees its own edit move into the copy. The alternatives (for example, both versions as copies with the note left at the base, or a device-independent rule the user can understand) are for the ADR to weigh.

**Owner's decision on accepting slice 5 (2026-11-22):** the lower-content-hash rule is approved as a **deterministic placement mechanism, not as semantic conflict resolution**. The conflict stays visibly unresolved until the user chooses what to keep. Both versions remain recoverable, delete-vs-edit included. The conflict-copy ADR must keep this distinction explicit (recorded under "Conflict copies" in the M5 plan).

### Findings for M6

- Both candidates can supply everything the input contract needs: merge base, rename-aware tree diffs, and blob bytes. The classification and the conflict ID live above the backend, so a non-Git backend would only have to implement `HistoryReader`, or provide a base by other means (ADR-006).
- With no common history, every differing note is `noBase`, so a reset repository is never merged as if it were ordinary history (ADR-015, section 4).
- A push of diverged work is refused, so integration always goes through the merge input first.

### Not validated in this slice

- the merge itself (MergeEngine, M6);
- case-only and directory renames;
- a note renamed and modified on the same side beyond the similarity threshold;
- conflict copies for delete-vs-edit and rename conflicts;
- crash safety of the copy's write order (slice 7);
- more than two devices diverging at once;
- binary attachments;
- reading both devices' views from separate processes.

## Slice 6: working-tree ownership

Done 2026-11-22, with local repositories only. Code:
- `spikes/git_backend/lib/sync_apply.dart`: the plan and the apply step;
- `lib/merge_committers.dart`: one committer per candidate;
- tests: `test/sync_apply_test.dart` (5 tests).

### What is checked

M5 constraint 4: Git must not bypass Plumo's storage when it applies note contents.

**Plan.** `planApply` turns the merge input of slice 5 into file actions for the other device's one-sided changes: write, delete, or move, each with the state the file must be in beforehand. Conflicts are deferred to the MergeEngine or the user; this slice applies no merge rule.

**Apply.** `applyThroughPlumo` runs every action inside one `SerializedVaultStorage.barrier`, Plumo's exclusive step:
- every expectation is checked first, and nothing is written if any fails;
- writes, deletions, and moves are Plumo's own storage operations, so writes are atomic and every change is reported on the storage's change stream, which feeds the index.

Plumo's own saves use the same write queue, so they cannot interleave. A save that ran before the step shows up as a changed expectation.

**Commit.** A `MergeCommitter` per candidate stages only the touched paths, from the bytes now on disk, writes the tree, and creates a commit with both parents that moves the branch:
- git2dart: `Index.add` or `remove`, `writeTree`, `Commit.create`;
- git_dart: `stage`, `writeTreeFromIndex`, `commitTree`.

Neither calls a checkout.

### Method

- Two independent device repositories, as in slice 5. Device B (command-line Git) edits a note, deletes one, renames one into a new folder, and adds one with a byte-order mark and CRLF. Device A has a local commit of its own.
- On A, the merge input is read and the plan applied through Plumo's storage, then committed by each candidate.
- **Independent oracle:** command-line Git's `git merge-tree --write-tree`, which computes the merge of the same two commits without a working tree.

### Results (both candidates)

- The apply step reports, in order: `deleted Gone.md`, `written Plan.md`, `folder Moved`, `moved Ren.md -> Moved/Ren.md`, `written New.md`.
- **The committed tree equals `git merge-tree`'s tree**, for both candidates. HEAD has both parents, the working tree is clean for command-line Git, and the new note's committed bytes are exactly the BOM-and-CRLF bytes B wrote.
- **No checkout:** the files sync did not need (`Untouched.md`, and A's own `Note.md`) were not rewritten; their modification times are unchanged.
- **Mutation check:** committing without staging the touched paths gives a different tree, and the test fails for both candidates.

**Open notes, with Plumo's `NoteDocument`:**
- **No unsaved edits:** after the apply, `checkDisk` reloads the new content silently.
- **Saved after the merge input was read** (an autosave during sync): the apply finds the note changed and stops before writing anything. The deletion, the rename, and the new note are not applied either, and the user's save is intact. The next sync starts from the new state, where this note is a both-modified conflict.
- **Unsaved edits during the apply:** the edits stay in the document, the file gets the other device's content, and the document reports `changedOnDisk`. The edits are not overwritten and not lost. M6 must route this case into the merge, never into a plain "keep mine", which would discard the other device's version.

### Findings for M6

- **The sync order that works:**
  1. save open notes;
  2. commit the local changes;
  3. fetch;
  4. build the merge input;
  5. apply the one-sided changes in one exclusive step, checked first;
  6. build the merge commit from the bytes written;
  7. push.
- **All or nothing per apply step** keeps a sync from half-applying around a concurrent save. The cost is that one busy note delays every other one-sided change until the next sync.
- **The barrier excludes Plumo's own writes only.** Another program editing a file between the check and the write is not excluded. On Windows, a write could also fail on a file another program holds open; this was not tested.
- Both candidates' index staging read the files back from disk. A Git library that cached file stats too eagerly could commit stale content. Both passed here, including the racy same-size case of slice 2.

### Not validated in this slice

- applying conflict resolutions (conflict copies, merged text);
- a crash or power loss partway through the apply (slice 7);
- layout 2a's bare Git directory (this test vault keeps `.git` inside; slice 3 showed both candidates can attach a working tree in memory);
- edits by other programs during the apply;
- very large applies (slice 8).

## Slice 7: interruption and recovery

Crash recovery done 2026-11-22, with local repositories only. Code:
- `spikes/git_backend/lib/sync_recovery.dart`: provider-independent;
- `lib/sync_repositories.dart`: one adapter per candidate for ADR-015's layout;
- tests: `test/sync_recovery_test.dart` (32 tests).

### The sync record

The pattern is ADR-013's (recoverable link updates), applied to a sync step:
- **Written before anything changes,** atomically with Plumo's `writeFileAtomically`. It holds the sync's revisions, the branch, the planned paths, and every touched path's **original and incoming bytes**, stored as files beside the record and named by hash. Both versions are kept outside Git, so they survive whatever happens to the repository. In Plumo the record belongs in the sync subsystem's area of the app data root (ADR-016).
- **Transitions, each a failure point in the tests:**

| State | Meaning |
|---|---|
| `prepared` | record written; no file changed yet |
| `applying:n` | inside Plumo's exclusive storage step, after the n-th write or delete |
| `applied` | all files written |
| `commit created` | merge commit created and anchored at `refs/plumo/sync/<id>`, record not yet updated |
| `committed` | record updated with the commit; branch not moved |
| `advanced` | branch moved, by compare-and-swap from the sync's start |
| `recounted` | relocation offers counted again and the report saved; record still there |
| `done` | record and anchor removed |

- **Provider-independent:** the runner reaches the repository only through `SyncRepository`. Its operations are: where a ref points, stage paths, reset index paths to a commit, create an anchored commit, move a ref by compare-and-swap, delete a ref.
  - git2dart: `Commit.create` with the anchor as its `updateRef`, and libgit2's atomic `git_reference_create_matching`;
  - git_dart: `commitTree(updateHead: false)`, then `refs.write` for the anchor and `refs.compareAndSwap` for the branch.
- A move is recorded as a deletion of the old path and a write of the new one, so every touched path has a plain before and after.

### Recovery

1. **No record:** nothing to do.
2. **Committed, and the branch is at the commit:** the crash came after the branch moved. Remove the anchor and the record.
3. **The branch is neither at the start nor at the commit:** someone else moved it. Report it as inconsistent and change nothing.
4. Otherwise, classify every touched path from disk: original, incoming, or **neither**, meaning changed by another program.
   - **All original or incoming:** finish. Apply what is missing, skipping paths already incoming, then commit (dropping any stale anchor first), compare-and-swap the branch, and remove the record.
   - **Any changed by another program:**
     - undo sync's own writes, and only those;
     - leave that file untouched;
     - reset the index for every touched path to the start commit;
     - drop the anchor;
     - keep the record as **`blocked`**, with both versions, as a protected conflict for M6.
     A new sync refuses to start while any record exists.

### Results on ADR-015's layout

The test layout matches ADR-015: the Git directory is bare on disk in "app support", with the vault attached as the working tree in memory. Device B, an ordinary clone, edits a note, deletes one, renames one into a new folder, and adds one with a BOM and CRLF; device A has a local commit.

For **both candidates**:
- **Uninterrupted step:** completes.
- **A crash at each of the twelve points** (prepared, applying:0 to applying:4, applied, commit created, committed, advanced, recounted, done), followed by recovery on fresh objects ("after a restart"):
  - the end state is the same as an uninterrupted sync: a merge commit with both parents whose tree equals `git merge-tree --write-tree`;
  - the working tree is clean for command-line Git;
  - no record and no anchor are left, and there is no `.git` in the vault.
  Recovery run a second time finds nothing.
- **A second crash during recovery** (at an apply step) followed by a third start: converges to the same end state.
- **External edit after a crash during the apply** (an unapplied note edited by another program): `SyncBlocked(['Ren.md'])`, the same again on a second recovery, and:
  - the edit is intact;
  - what sync had applied is back to the original: `Plan.md` and `Gone.md` restored, `New.md` and `Moved/Ren.md` removed;
  - the branch is at the start, and only ` M Ren.md` shows;
  - the record is blocked, with the original and incoming versions kept;
  - a new sync is refused.
- **External edit of an already-applied note after the commit was created** (crash at `committed`): blocked; the edit intact; the branch at the start; only ` M Plan.md` showing, unstaged; the anchor gone.
- **Mutation check:** recovery without the rollback fails both external-edit tests.

### Found on the way

- **libgit2 will not re-create a commit at an anchor that points elsewhere:** `git_commit_create` with `update_ref` fails with "current tip is not the first parent". A crash between creating the commit and recording it left such an anchor. The runner now drops a stale anchor before committing again. git_dart had no such check.
- **A rollback must reset the index from the start commit, never restage from disk.** Restaging the touched paths from disk staged the other program's edit (`M  Ren.md`). Resetting from the start commit leaves it unstaged.
  - git2dart: `resetDefault` with the paths;
  - git_dart: `unstage`.
- **An anchored commit, not an unreferenced one:** referencing the commit from `refs/plumo/sync/<id>` before the branch moves keeps it reachable, so garbage collection cannot remove it between transitions.

### Link-update journals and relocation offers

Added 2026-11-22 to finish slice 7, as the M5 plan's correctness criteria require. Code:
- `spikes/git_backend/lib/plumo_sync_hooks.dart`: Plumo's side, through a `SyncHooks` interface, so the runner stays provider-independent;
- `test/sync_plumo_state_test.dart` (20 tests, 10 per candidate).

The hooks use Plumo's own `FileLinkUpdateJournals`, `FileLinkOfferStore`, and `NoteService`.

**Journals (ADR-013): what blocks a sync.**
- An **interrupted** journal (`applying` or `undoing`) blocks the sync before any vault or repository change.
- An **unreadable** one blocks it too: the state is uncertain, so sync fails safe. So does failing to read the journals at all.
- A **finished** update only waiting to be dismissed does not block: ADR-013's undo checks every note's bytes before restoring it.

**Journals: where the check runs.**
- A first look before the record is written.
- Then **inside the exclusive storage step that applies files**, so no link update can begin between the check and the writes.
- Then again **inside the exclusive step that stages and commits**, together with a check that every touched path still holds what sync wrote. A link update can therefore never be committed half done.
- **In recovery:** it waits (`SyncWaiting`) while a journal is unfinished, and changes nothing.

**Offers (ADR-011, section 8).**
- **Recorded with the sync:** the pending relocations are read from the store at prepare time, without counting anything, so reading them changes nothing.
- **Recounted after the branch advances:** with `NoteService`, from the current files, as on the next start.
- **Reported, never silent.** The report lists every offer pending before the sync as one of:
  - `pending:` with its new counts;
  - `no longer offered, no broken links left`;
  - `new:`.

  Nothing is accepted or dropped silently. The report is saved atomically before the record is removed.
- **Crash-safe:** recovery reruns the recount from the recorded list. A crash after the branch moved (`advanced`) or after the recount (`recounted`) gives the same report, and a roll forward after a crash during the apply recounts too.
- **What stays stored:** Plumo keeps a relocation that breaks no link while an earlier one is still pending (ADR-011, section 8), because the earlier offer's update may have to follow its notes through it. It is reported as no longer offered and stays in the store, as M4 designed.

**Results, both candidates, ADR-015's layout.**
- **Offers fixture:** device A renames `Plan` to `Roadmap` and `Keep` to `Kept` through Plumo, which records two offers. Device B fixes the link to `Keep` and adds a second broken link to `Plan`.
- **Offers after a sync:** the Plan offer is reported as still pending with `2 links in 1 notes`, and the Keep offer as no longer offered. The saved report equals the returned one, and the store keeps both relocations.
- **Offers after a crash:** a crash at `applying:1`, `advanced`, or `recounted`, then recovery, gives the same report. A second recovery finds nothing, and the working tree is clean.
- **Journals:**
  - an interrupted journal: not started, with every vault byte, the branch, the index, and the record directory unchanged;
  - an unreadable journal: not started, nothing changed;
  - a finished journal: the sync completes;
  - a journal appearing between the first look and the apply step: caught inside the step, nothing changed;
  - a link update starting after the apply and rewriting `Index.md`: the sync waits, nothing is committed, and no anchor is left. Recovery waits while the journal is unfinished. Once it is done, the rewritten note is neither the original nor the incoming version, so sync blocks on `Index.md`, rolls back its other writes, and keeps the link update's result. Only ` M Index.md` shows;
  - a crash during the apply, then an unfinished journal: recovery waits and changes nothing. Once the journal is gone, it completes, with the offer report.
- The slice-7 crash matrix gains the `recounted` point: 12 crash points per candidate.
- **Mutation checks:**
  - without the journal check in the commit step, the "between apply and commit" test fails. The link update's rewrite is then still caught as an external change, so the two checks back each other up;
  - without the recount in recovery, the report test fails.

**Slice 7 is complete.**

### Not validated in this slice

- **Real link-update journals:** the tests write minimal journals with Plumo's own store, not ones left by an interrupted `LinkUpdater` run.
- **The offer report in the UI** (M6).
- **Real kills:** crashes are simulated at named points, as in ADR-013's tests. Real process kills followed in slice 8; power loss is not tested (see slice 8).
- **A torn record:** the record's own atomic write being interrupted.
- **Android:** these tests drive the fixture with command-line Git.
- **Other programs during the apply:** another program editing while the apply step runs; the barrier excludes Plumo's own writes only.
- **Merge results:** recovery of an apply that includes merged or conflict-copy content (M6).

## Slice 8: isolates, performance, release builds, real kills

Done 2026-11-22. Code:
- `spikes/git_backend/lib/git_worker.dart`: the Git worker isolate, both candidates;
- `lib/benchmark.dart`: the shared workload;
- `lib/kill_child.dart`: the child process for real kills;
- `lib/main_probe.dart`: the release probe, now also for Windows;
- tests:
  - `test/git_worker_test.dart`: 14 tests, 7 per candidate;
  - `test/benchmark_test.dart`: opt-in, `PLUMO_M5_BENCH=1`;
  - `test/real_kill_test.dart`: 10 tests, 5 per candidate, which need the Windows release build of the probe.

The spike's own code changed; Plumo's code and dependencies did not.

### The Git worker isolate

**Design.**
- **One long-lived isolate per repository** owns the library's repository objects. git2dart's native handles cannot be sent between isolates, and reopening per call would repeat the index and config reads.
- **Commands are plain data** (open, status, stage, commit, fetch, push, build the merge input, and so on). Results come back as plain data too.
- **Serialized on the owning side.** The owner keeps the queue and sends the next command only after the previous one answered, so commands never overlap. The worker never has to queue or reorder anything.
- **Cancellation:**
  - a queued command can be cancelled before it is sent;
  - a running one can be cancelled only where the library checks. While a synchronous call blocks the worker, no message can reach it, so cancellation goes through a flag in native memory (`Int32`) that the owner sets and the worker reads;
  - **git_dart's** status accepts a `Cancellation` and checks it while it walks tracked files (the hashing half), not while it lists untracked ones;
  - **git2dart's** libgit2 calls cannot be interrupted once started. libgit2 has progress callbacks for fetch and push that can abort, which the spike did not wire.
- **Shutdown** finishes the running command, cancels the queued ones (`GitCancelled`), closes the repository, and ends the isolate.
- **Isolate failure:** if the isolate dies, from an error inside it or a kill from outside, the running and queued commands fail with `GitWorkerDied`, and a new worker opens the repository again. Dart cannot interrupt a native call, so a kill takes effect only when the blocking call returns.

**Results, both candidates (debug, Windows):**
- **UI isolate stays responsive:** with the worker blocked for 1.5 s, the longest pause of a 5 ms timer on the UI isolate was 6–7 ms. The same blocking call on the UI isolate paused it for about 1,505 ms.
- **Order:** three commands sent at once ran and answered in order, one at a time.
- **Cancel a queued command:** it fails with `GitCancelled`; the worker carries on and answers the next command.
- **Cancel a running status** (2,000 tracked notes, all modified):
  - git_dart stops with `GitCancelled`;
  - git2dart runs to the end and returns all 2,000 entries.

  Both then give the full count on the next status.
- **Shutdown:** the running command finishes, the queued one fails with `GitCancelled`, and later commands fail with `GitWorkerDied`.
- **Isolate failure:**
  - a worker that dies in a command fails it and the one queued behind it;
  - a worker killed from outside while blocked fails its command;
  - a new worker reopens the same repository, and status is clean;
  - `git fsck` finds no error.

**Found on the way:** a fixed delay before cancelling a running status was flaky under load, because the walk sometimes finished first. The test now cancels right after sending, so the flag is read at the first check.

### Benchmarks

**Workload.** The same for both candidates, through the worker, on M4's deterministic corpus (`generateCorpus`), at 2,000 and 5,000 notes. It uses ADR-015's layout: the Git directory is bare, with the vault attached in memory. There is no command-line Git, so it runs on Windows and Android alike.
- **Two devices and a bare remote, all local** (file transport). The network is not part of these numbers.
- **Device A:** stages the whole vault, makes the first commit, checks status (clean), and pushes.
- **Device B:** has the same notes on disk, fetches the history, changes 50 notes, commits, and pushes.
- **Device A again:** changes 50 other notes, checks status, stages and commits them, fetches B's 50, and builds the merge input for slice 5's contract. Both candidates report 50 local-only and 50 remote-only changes.
- **Memory:** resident memory (RSS) of the whole process, read in the worker after each step, plus the process's peak.

**Windows x64, release build, milliseconds.** The probe runs all four benchmarks in one process.

| Step | 2k git2dart | 2k git_dart | 5k git2dart | 5k git_dart |
|---|---:|---:|---:|---:|
| stage all | 6,740 | 22,906 | 16,734 | 73,132 |
| first commit | 354 | 49 | 640 | 67 |
| status, clean | 16 | 168 | 22 | 400 |
| push all | 1,673 | 3,401 | 3,934 | 9,595 |
| fetch all | 538 | 3,667 | 1,311 | 9,156 |
| status, 50 modified | 22 | 184 | 27 | 441 |
| stage 50 | 163 | 653 | 170 | 926 |
| commit 50 | 423 | 56 | 666 | 68 |
| fetch 50 | 46 | 182 | 64 | 305 |
| merge input | 15 | 24 | 20 | 28 |

**Windows x64, debug (`flutter test`), each candidate and size in its own process.** The timings are close to the release build for git2dart. git_dart, JIT-compiled here, is up to about 1.5 times slower. Only the memory differs in a way that matters:

| Peak RSS, MB | git2dart | git_dart |
|---|---:|---:|
| 2,000 notes | 178 | 287 |
| 5,000 notes | 210 | 342 |

In the release run, RSS after the steps was about 135–142 MB (git2dart) and 138–167 MB (git_dart) at 2,000 notes. At 5,000 notes it was about 156–167 MB and 168–267 MB. The peaks are not per candidate there, because the process is shared.

**ARM64 Android release build under translation (x86_64 emulator, API 37), milliseconds.**

| Step | 2k git2dart | 2k git_dart | 5k git2dart | 5k git_dart |
|---|---:|---:|---:|---:|
| stage all | 1,846 | 18,044 | 4,351 | 109,897 |
| first commit | 228 | 86 | 348 | 178 |
| status, clean | 65 | 290 | 48 | 666 |
| push all | 2,413 | 3,497 | 5,575 | 9,209 |
| fetch all | 1,340 | 18,944 | 3,388 | 48,596 |
| status, 50 modified | 30 | 279 | 48 | 677 |
| stage 50 | 49 | 766 | 57 | 2,335 |
| commit 50 | 137 | 64 | 340 | 177 |
| fetch 50 | 86 | 195 | 123 | 376 |
| merge input | 40 | 76 | 48 | 114 |

The process's RSS was about 385–545 MB, all four runs shared, with a peak of 544 MB. Most of it is the Flutter engine and the translator, not Git. **Translated timings are not ARM64 hardware timings,** and translation slows git_dart's Dart code more than git2dart's native libgit2. They show that the work completes and how it ranks, not how fast a phone is.

**Differences between the candidates (recorded, not optimized).**
- **Status, the step a sync runs most:** git2dart 16–65 ms; git_dart 168–677 ms, roughly 10 times slower, and growing with vault size.
- **Whole-vault staging and the first fetch** (one-time steps, when connecting a vault or a new device): git_dart takes 3–25 times longer. Its 5,000-note fetch took 48 s under translation, and its staging took 110 s. These steps need progress UI and must be resumable or restartable, whichever candidate is chosen.
- **Creating commits:** git_dart is faster, 50–180 ms against 140–700 ms. Not profiled.
- **Merge input** (slice 5's contract): under 120 ms for both, everywhere.
- **Memory:** git_dart's peak was about 110–130 MB higher in the separate debug runs.
- **Windows staging is slow for git2dart too:** 6.7 s on Windows against 1.8 s on the emulator. Creating many small files is probably dominated by Windows file-system and antivirus cost. Not investigated.

### Lifecycle and platform differences

| | git2dart | git_dart |
|---|---|---|
| Repository objects | native handles; must stay in the isolate that opened them | Dart objects; could move between isolates, but kept in the worker too |
| Cancelling a running call | not possible (libgit2 is synchronous; progress callbacks not wired) | where it checks: status, while walking tracked files |
| A blocked worker | blocks until libgit2 returns; a kill waits for that too | the same for its synchronous file I/O |
| Native libraries | libgit2, OpenSSL (Android), libssh2; bundled per ABI; must load in the worker isolate | none |
| TLS | libgit2: on Windows the OS's TLS (the error text is WinHTTP's); on Android the bundled OpenSSL | Dart's BoringSSL with the platform's CA store |
| Certificate error text | Windows: `GIT_ERROR_HTTP: unknown certificate check failure`; Android: `GIT_ERROR_SSL: the SSL certificate is invalid` / `hostname does not match certificate` | `HandshakeException … CERTIFICATE_VERIFY_FAILED: <reason>` on both |

### Release validation

**Windows x64 release build** (`flutter build windows --release -t lib/main_probe.dart`), run with `PLUMO_M5_PROBE_LOG`, so the app writes its log to a file and exits with the result. `RESULT: PASS`:
- the Dart VM is `windows_x64`, and libgit2 1.9.7 answers an FFI call;
- the local matrix: 26 scenarios, the known git_dart defects as recorded;
- TLS on the main isolate, both candidates:
  - an anonymous public HTTPS clone works;
  - `expired`, `self-signed`, `wrong.host` and `untrusted-root.badssl.com` are refused as TLS failures;
- **from the worker isolate,** both candidates: native libraries load there, a public HTTPS clone works, and `expired.badssl.com` is refused as a TLS failure;
- the benchmarks above, with the merge input checked.

**ARM64-only Android release build under translation.** The APK is built with `PLUMO_ABI=arm64-v8a flutter build apk --release --target-platform android-arm64 -t lib/main_probe.dart`. It contains only `lib/arm64-v8a/` and installs on the x86_64 emulator with `primaryCpuAbi=arm64-v8a`. `RESULT: PASS`, with the same checks:
- the Dart VM is `android_arm64`, and `libndk_translation` is mapped into the process;
- libgit2 answers on the main isolate and in both workers;
- TLS is verified on both isolates for both candidates;
- the benchmarks at both sizes complete with the expected merge input.

**Found on the way: the failure classifier.**
- **The symptom:** badssl.com sometimes refuses or resets connections from the emulator. In three emulator runs there were four such drops, on different hosts and candidates.
- **A dropped connection is a network failure, not a certificate result.** The probe now retries a network failure up to three times, and still passes only on a TLS refusal. On Windows one attempt timed out and its retry was refused as TLS.
- **A real bug:** a reset whose message ended in `port = 4031x` was classified as an authentication failure, because the classifier looked for "403" anywhere in the text. HTTP status codes now match as whole words, and "connection refused", "connection reset" and "failed to connect" count as network failures. Regression cases are in `test/secrets_test.dart`.
- **For M6/M7:** classification by message text is fragile. Plumo's sync adapter should classify from the library's error class where one exists (libgit2's `GIT_ERROR_SSL`, `GIT_ERROR_NET`, `GIT_ERROR_OS`; Dart's `HandshakeException`, `SocketException`) and from HTTP status codes, and use the text only as a fallback.

### Real process termination

**Method.** The child is the Windows release build of the probe, given a JSON config through `PLUMO_M5_KILL_CONFIG`.
- **The child:** runs slice 7's sync step, or its recovery, on ADR-015's layout with Plumo's real hooks. On reaching the named point it writes a marker file, then blocks.
- **The kill:** the test kills the child with `Process.kill`, which is `TerminateProcess` on Windows. Nothing unwinds, no `finally` block runs, and nothing is flushed beyond what the code had already flushed.
- **A second child** may then recover and be killed in turn.
- **Recovery:** finally, the test recovers in its own process, as the next start would, and checks the end state against command-line Git.

**Cases, both candidates.**

| Killed during the sync at | Then recovery killed at |
|---|---|
| `applying:2` | — |
| `commit created` | — |
| `committed` | `advanced` |
| `applying:1` | `applying:0` (recovery skips the path already written, so its first write is `applying:0` again) |
| `advanced` | `recounted` |

**Results: all 10 pass.** After the final recovery:
- the branch is a merge commit whose parents are the local and remote heads, and whose tree equals `git merge-tree --write-tree`;
- the working tree is clean;
- `git fsck` reports no error;
- no `refs/plumo/` anchor is left;
- a second recovery finds nothing.

This matches the simulated crash tests of slice 7 for the same points.

### Power-loss limitations

A killed process loses only what it had not yet handed to the operating system. Power loss can also lose what the operating system had accepted but not yet written. These tests do not cover that case, and the design guarantees only part of it.
- **What the design relies on:**
  - the sync record, the journals, and the offer report are written with Plumo's `writeFileAtomically`: write a temporary file, flush it, then rename it over the target;
  - libgit2 writes objects and references through lock files and renames;
  - recovery compares bytes on disk against the record's two versions, so a note that holds neither is treated as changed by another program and kept, not overwritten.
- **What is not guaranteed:**
  - **Rename durability.** A rename is durable only once its directory is flushed. On Android (Linux) that needs an `fsync` of the directory. Dart has no API for it, and Plumo does not do it today. On NTFS, the rename is journaled metadata, but the journal is written lazily.
  - **Flushes reaching the disk.** On Windows, a flush reaches the disk only if the drive honors it. Drives with volatile write caches, and some USB and virtual disks, may not. Emulator storage is a file on the host and adds its own caching.
  - **Ordering across files.** After power loss, the record, the note files, and Git's objects and references can each be at a different point. A reference can survive while an object it names was lost. Recovery would then find a branch at a commit it cannot read.
  - **git_dart's writes.** Not reviewed for flushes or for lock-and-rename on every path.
- **Not tested:**
  - power loss of any kind;
  - a kill inside an atomic write (between the flush and the rename);
  - a kill inside libgit2's or git_dart's own writes;
  - a kill on Android, where the system can also kill the app in the background.
- **Consequences for M6:**
  - recovery must treat an unreadable record, object, or reference as an inconsistent state to report, not as a crash point to roll forward from;
  - Plumo's `writeFileAtomically` should be reviewed for directory flushes before release;
  - the slice 7 rule still holds: keep both versions outside Git until the branch has moved, so that losing the repository's newest state loses no note content.

### Not validated in this slice

- **Physical ARM64 hardware:** timings and memory come from translation on an emulator.
- **Network timings:** the benchmarks use local file transport. Fetch and push to GitHub were validated for correctness in slice 4, not timed.
- **Android background limits:** a sync running while the app is backgrounded or killed by the system (M6).
- **Cancelling a running libgit2 call:** fetch or push through its progress callbacks.
- **Very large vaults:** more than 5,000 notes, notes over 1 MB, or attachments.
- **Real kills on Android.**
- **Power loss** (above).

## Slice 9: decisions

Both ADRs were accepted by the owner on 2026-11-22. Nothing is implemented, and Plumo's dependencies are unchanged; implementation is M6's.

**`docs/decisions/ADR-014-git-backend.md`: Accepted.**
- git2dart 0.5.6 with git2dart_binaries 1.14.1 (libgit2 1.9.7) is selected, behind Plumo's own ports.
- The two isolated direct libgit2 calls (status, compare-and-swap of a ref) are accepted, with exact pins and regression tests.
- The bundled Android CA limitation is accepted for the first release, and TLS verification is never disabled.
- git_dart is not adopted; its adapters stay here.
- **No upstream issue was filed** (owner, 2026-11-22): the owner does not publish bug reports under their account. The workaround stays isolated, pinned, and covered by regression tests. The bug probably explains [DartGit-dev/git2dart#25](https://github.com/DartGit-dev/git2dart/issues/25), which was closed without a root cause.

**`docs/decisions/ADR-018-conflict-copies.md`: Accepted, implementation deferred to M6.**
- **Objects:** the base (when there is one) and both divergent versions are immutable SHA-256 content-addressed objects under `.plumo/conflicts/objects/`. They are deduplicated and retained after resolution, with no automatic garbage collection.
- **Identity records** are immutable and kept on resolution. Each resolution is a separate immutable event carrying a UTC time, which is used only for the 90-day "Recently resolved" list and never for identity, winner selection, or deletion. Clock skew is documented.
- **Copies** are named beside the original with a short conflict-ID suffix.
- **Renames and moves** of conflicted files are blocked until resolution.
- **Recovery data** never expires.
- **Amendments:** ADR-015, section 6 and ADR-007's `.plumo/` exception are amended accordingly.

**The M7 proposal (ADR-017) is unchanged** and separate.

**Completed in slice 9 (2026-11-22):**
- The conflict-handling requirements moved into `docs/16-conflict-resolution.md`, "User-facing conflict handling", the canonical specification.
- The provider-independent sync-record design for M6 is `docs/18-sync-record-and-recovery.md`. It covers:
  - the record and its states;
  - the step;
  - recovery;
  - publishing;
  - conflict objects, identity records, and resolution events as planned paths;
  - resolutions as records.
- **M6's scope, prerequisites, and estimate are revised** in `docs/09-milestones.md`: 5–8 weeks, up from 2–4. M7's deliverables are aligned with ADR-017, and the overall estimate is revised to about 10–19 weeks of remaining work.

**Gaps carried into M6:**
- the full integration step (apply through Plumo's storage and the merge commit) ran on Windows only. The ARM64 translated build covered transport, interruption, and building the merge input;
- kills during conflict-copy creation and resolution (ADR-018, "Validation");
- a physical arm64 device stays a pre-release requirement (M8).

**M5 is complete.**
