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
