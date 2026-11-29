# ADR-015: Sync repository layout

- Status: Accepted (2026-11-22, by the owner). Proposed 2026-11-22; revised the same day after the owner accepted layout 2a as the preferred direction and listed six points to close (external tools, relinking a moved vault, the Git directory's lifecycle, the access boundary of branch per vault, portable metadata, an Android prototype), then revised again with the copy-versus-move identity case (section 3a) and the owner's decisions on the open questions (below). Release builds are validated in M5 on Windows and under the Android emulator's ARM64 translation; a physical arm64 device is a pre-release check (M8, owner 2026-11-22).
- Date: 2026-11-22
- Resolves: D-02 in `docs/12-open-decisions.md`.
- Amends: ADR-007, with a narrow exception for `.plumo/` (section 6).
- Related: ADR-003 (Git first), ADR-006 (merge engine, no merge without a base), ADR-007 (app storage locations), the M5 plan in `docs/09-milestones.md`, slice 3 of `docs/spikes/M5-git-backend.md` (the evidence), ADR-014 (backend, proposed), ADR-018 (conflict copies, proposed)

## Context

Sync needs a Git repository for each vault's notes. Where it lives decides whether existing vaults must move, what turning sync off does, what other tools see, how failures spread, and whether Git can pick up files that are not notes. The owner prefers setting up one remote for several vaults (D-02), asked that no layout be assumed, and required that any migration be explicit, recoverable, and non-destructive (2026-11-22).

M5 slice 3 compared four layouts with small real repositories: `.git` in the vault (1), a Git directory outside the vault (2), a parent repository containing the vault (3), and a shared workspace of several vaults (4). The owner accepted layout 2a as the preferred direction (2026-11-22). Follow-up prototypes covered the six points above on Windows and, for layout 2a itself, on the Android emulator with both candidate libraries.

## Decision

### 1. One repository per vault, Git directory outside the vault, bare on disk

- Each synced vault has its own Git directory in the sync subsystem's area of the app data root (ADR-016; app support on Android), under a sync-binding ID (for example `<data root>/sync/<bindingId>.git`), never inside a vault (ADR-007). Vaults stay where they are on both platforms; enabling sync never moves one.
- **On disk the Git directory is bare: it records no working tree.** Plumo attaches the vault as the working tree in memory each time it opens the repository (libgit2's `set_workdir`, git_dart's explicit `workTree`, command-line Git's `--work-tree`). A tool or a mistake that opens the Git directory alone therefore acts on no folder at all. Prototyped with command-line Git and both libraries; nothing is written into the vault.
- Plumo always opens a repository by its Git directory. It never searches upward from a folder (git_dart's `Repository.open` walks into parent repositories; git2dart's separate-workdir init writes a `.git` file, so a bare init is used).

### 2. External Git tools: Plumo-only; no pointer file in the first release

| | Plumo-only (first release) | `.git` pointer file (not in the first release) |
|---|---|---|
| What is in the vault | Nothing Git-related | A one-line `.git` file (`gitdir: <path in app support>`), generated on this device |
| Git directory on disk | Bare; records no working tree | Must record the vault as its working tree (`core.bare=false`, `core.worktree`), or tools refuse (prototyped) |
| Command-line Git and GUIs in the vault | See no repository | Work from the vault and its subfolders: status, log, history |
| Committed or synced | — | Never: Git never tracks a `.git` entry (prototyped). File-sync tools (OneDrive) may still copy it to another computer, where it points nowhere |
| A copy of the vault folder | A plain folder with notes | **Tools in the copy act on the original vault** (prototyped), because the Git directory names the original as its working tree |
| A moved vault | Plumo's identity check catches it | Tools refuse until relink rewrites the pointer and `core.worktree` |
| What tools can do to Plumo's state | Nothing | Anything: commit, switch or create branches, rebase, change configuration, run the user's hooks |
| Safety of "bare on disk" | Kept | Given up for that vault: the directory records a path |

Rules if the pointer is offered later: Plumo generates it, never commits it, and removes it when sync is turned off or the vault is relinked (relink rewrites it). Before every sync Plumo re-checks what tools may have changed: the current branch is the vault's branch, HEAD descends from the last pushed commit, no merge, rebase, or lock is in progress, and the configuration values Plumo pins (`core.autocrlf=false`, `core.ignorecase`) are still set. Anything unexpected stops the sync with an explanation. A pointer found in a folder other than the bound one (a copy) is reported, not followed.

Trade-off: the pointer is the only way to give users their history in ordinary Git tools, and it costs exactly what it gives: tools can then change the repository under Plumo, and folder copies become dangerous.

**Decision (owner, 2026-11-22): no `.git` pointer file in the first release.** The rules above are kept for when external Git-tool support is revisited, which must also cover detecting external modifications and concurrent access to the repository.

### 3. Identity check before any Git call; Relink vault

- The vault's identity is in `.plumo/vault.json` (section 6). The binding in app support records the same vault ID.
- **Before Plumo asks Git anything about a vault,** it checks that the bound folder exists and carries the same vault ID. Otherwise:
  - missing folder: "Vault folder not found" with **Relink vault**; sync is off for that vault;
  - folder without identity, or with another vault's identity: "This folder is not the synced vault" with Relink;
  - nothing is staged, committed, or pushed, and **nothing is read as notes deleted**. (On the Android emulator, git_dart attached to a missing folder reports every note deleted; git2dart refuses. The check is what protects both.)
- **Relink vault** (always explicit):
  1. The user picks a folder (Windows), or Plumo offers the folders it knows (Android: within app documents).
  2. Plumo reads the folder's identity; it must equal the binding's vault ID. Refused otherwise, with the reason.
  3. The folder must not already be bound (a copy of the same vault is a duplicate, section 6).
  4. Plumo attaches the folder in memory and shows what sync would see against the last commit: how many notes changed, were added, or are missing. The mass-deletion guard (below) applies.
  5. Only after the user confirms does Plumo update the binding (one atomic write).
- **Mass-deletion guard** (owner, 2026-11-22), independent of the cause and of the vault's size: a sync that would commit the deletion of more than half of the tracked notes stops and asks for explicit confirmation, showing a preview of the affected notes and their count. Prototyped as a rule.
  - **Renames do not count** (owner, 2026-11-29, F8): a deleted note whose exact bytes reappear at a newly added note, matched one to one, is renamed, not lost. Content that is only similar still counts as deleted, and so do identical notes beyond the copies that remain. This applies both to this device's changes and to changes arriving from the remote. Relink's preview is unchanged.

### 3a. Copying a synced vault versus moving it

- **Moving or relinking keeps the stable vault ID.** A moved vault is one folder with the same `.plumo/vault.json`; Relink (section 3) attaches it, and sync continues on the same branch.
- **Copying or duplicating a vault as a new vault gives it a new vault ID** and an independent sync identity: no binding, its own branch if the user syncs it, and nothing of the original's Git directory. Plumo rewrites only `.plumo/vault.json` in the copy; no note changes.
- **Two folders with the same vault ID** (a folder copy carries the identity file) are detected before anything syncs, across the vault registry and any folder being added or relinked. Plumo then syncs neither of them silently: sync for that vault stops, and the user chooses:
  - **Relink the existing vault** to one of the folders (section 3, with its preview); or
  - **Make an independent copy** of the other folder: a new vault ID, not synced until the user enables it.

  Until the user chooses, nothing is staged, committed, or pushed.
- **This is never read as deletion.** Each folder passes the identity check on its own, and status against the vault's history shows no deletions for either (prototyped). Edits in a copy never reach the original's branch until the user has chosen.
- Prototyped (`spikes/git_backend/test/layout2a_test.dart`): duplicates are found by ID; making the copy independent leaves every note unchanged, makes the copy another vault to the original's binding, and the original keeps syncing; a move keeps the ID and relinks cleanly.

### 4. The Git directory is durable state

The Git object database is the vault's local history and the only copy of commits not yet pushed. It is never treated as a cache or a disposable index.

- **Never discarded silently.** Clearing caches and rebuilding indexes do not touch it. Removing a vault from Plumo, or turning its sync off, keeps the Git directory unless the user asks to delete it, and asks again if commits are not yet on the remote. Plumo never prunes unreachable objects aggressively, never force-pushes, and never rewrites a vault branch's history.
- **Unpushed work is visible.** The binding records the last commit confirmed on the remote (`lastPushed`) and the vault branch's first commit. Status says when changes are committed locally but not yet on the remote. Plumo pushes after every successful local sync commit.
- **A reset or replaced Git directory is never a normal sync.** On open, the recorded first commit and `lastPushed` must exist in the Git directory and be ancestors of HEAD; after a fetch, HEAD and the remote branch must share history. If any check fails, the state is "Sync history on this device was reset or replaced" and only the recovery flow runs. (Prototyped: a reinitialized repository shares no history with the remote, and a plain push is refused.)
- **Recovery after the Git directory is lost** (app support cleared, a new computer with the old vault folder, Windows reinstall), recognized when a vault carries `.plumo/vault.json` but no binding exists:
  1. Offer "Reconnect sync"; create a new Git directory; fetch only the vault's branch.
  2. Adopt the remote tip as the index without touching any note (prototyped: every note keeps its bytes).
  3. Reconcile without a common base (ADR-006: no automatic merge without one): identical files need nothing; files that differ are conflicts and keep both versions (conflict copies); files present on only one side are listed for the user to keep or remove, because without the lost base **a local deletion and a remote addition look the same** (prototyped). Nothing is deleted or resurrected silently.
  4. Commit and push only after the user has seen the result.
  The history of unpushed commits is lost; their content is not, because the notes hold it.
- **Corruption** (open, status, or an integrity check fails): the Git directory is set aside under a new name (`<id>.git.corrupt-<time>`), never deleted automatically, and recovery runs as above. Prototyped: a corrupted object makes command-line Git's `fsck` and libgit2's status fail; the notes are untouched.
- **Restore of an older Git directory from a backup:** its history is still an ancestor of the remote (prototyped), so an ordinary sync is safe: changes made after the backup arrive as remote changes, and notes already equal to them merge as identical. The ancestor checks above still run.
- **Reinstall on Android** removes the vault and app support together: the vault is downloaded again from its branch into a new, empty folder.

### 5. One remote for several vaults: a branch per vault

- Each vault's branch is `vaults/<vaultId>`, named from the stable vault ID only, never from the vault's title (titles change and may not be valid branch names; prototyped with `check-ref-format`).
- Each vault's repository fetches only its own branch and pushes only to its own branch, never with force, never as a whole-remote clone or mirror. Prototyped: fetching one vault's branch brings none of another vault's objects, and pushing one vault's history to another vault's branch is rejected without force.
- **Shared access boundary:** every vault in one remote shares the remote's repository-level permissions. Anyone, or any token, that can read the remote can read every vault in it; write access writes every vault; deleting, transferring, or making the repository public affects all of them; size limits and quotas are shared. Branches separate histories, not access.
- So vaults that need different access, separate sharing, or a different lifetime use a remote of their own.
- **Decision (owner, 2026-11-22):** one remote with a branch per vault stays a supported option; whether it or one remote per vault is the default is decided in M7, because of the shared repository-level access permissions.
- **Default decided (owner, 2026-11-29): one private repository per vault** (ADR-017, open decision 1). A shared remote stays possible in the data model; M7 offers no UI for it.
- Open for M7: how a new device lists vault names without fetching every vault (branch names carry only IDs).

### 6. Local app state and synchronized vault metadata

| Local app state (app support, never synchronized) | Synchronized vault metadata (`.plumo/` in the vault, committed) |
|---|---|
| Vault registry and locations | `vault.json`: format version and stable vault ID |
| Sync binding: binding ID, vault ID, Git directory, attached folder, remote, branch, `lastPushed`, first commit | `conflicts/<conflictId>.json`: conflict identity records (format in ADR-018) |
| | `conflicts/objects/`, `conflicts/resolutions/`: content-addressed note versions and resolution events (ADR-018) |
| The Git directory itself | |
| Sync records and journals, link-update journals, pending offers | |
| Indexes and caches; credentials (secure storage) | |

- **A narrowly scoped exception to ADR-007, accepted by the owner (2026-11-22):** Plumo may write one folder, `.plumo/`, at the root of a vault, only once sync is enabled for it, holding only small, versioned, text metadata that must travel with the notes to every device. Never device paths, bindings, credentials, caches, indexes, journals, or local timestamps. Unknown fields and files are preserved. Plumo's tree and index already hide it. Turning sync off leaves it, so turning sync on again finds the same identity. All device-local application data remains outside the vault.
- **Amended by ADR-018 (accepted 2026-11-22):** `.plumo/conflicts/` also holds two kinds of synchronized conflict data:
  - immutable, content-addressed snapshots of every conflicting note version, the base included (`objects/`);
  - immutable resolution events (`resolutions/`), each carrying a UTC resolution time used only for display.

  Nothing device-local is added. The event's time is the resolving device's UTC clock, used only for display, never for identity or decisions.
- Without the exception, identity would live only in Git refs or history: invisible to folder copies and other editors, and tied to Git rather than to the vault, against ADR-006's backend independence.
- **Conflict-copy identity becomes available atomically with the copy:**
  - the copy and its record are created in one commit (prototyped: they travel together);
  - applying files received by sync writes the record before the copy;
  - during an apply, a file whose name carries a conflict ID but whose record is not there yet is held back, never shown as an ordinary note;
  - outside an apply, only a record makes a file a copy, so a user's note that merely looks like one stays ordinary;
  - the apply step is journaled, so a crash leaves both or a resumable apply.

  Details are in ADR-018.
- **Duplicate identity:** see section 3a. How conflict data behaves when a vault is cloned, duplicated, or forked is in ADR-018, section 10.

### 7. Existing repositories, nested repositories, and staging

- **Decision (owner, 2026-11-22):** in the first sync release, Plumo refuses to enable sync for a vault whose root holds a `.git`. It says why and changes nothing. Explicit adoption of an existing repository may be considered later. Folders inside a vault that hold their own `.git` are reported as not synced; their notes stay in the tree.
- Plumo stages only the vault's own paths, after the identity check; never "everything under the root".

## Consequences

- No migration on either platform. Turning sync on or off never touches a note.
- A conflict, failed push, or broken repository affects one vault.
- Plumo writes one hidden folder, `.plumo/`, into every synced vault (section 6).
- External Git tools see no repository in the first release (section 2).
- A folder copy carries notes and identity but no history; history comes back from the remote.
- The Git directory must be protected like user data (section 4): never cleared with caches, kept on vault removal unless the user says otherwise.
- Relink, duplicate-identity resolution (section 3a), and the mass-deletion guard are user-facing flows M6 must build.

## Alternatives considered

- **1: `.git` in the vault.** Best for external tools, and a folder copy carries the history. Rejected as the default: tools can change the repository under Plumo, an existing repository's history and configuration would become Plumo's to commit into, file-sync tools such as OneDrive can corrupt a live `.git`, and Git data would sit inside the vault. Could come back later as an explicit "use this existing repository" mode. The pointer file (section 2) gives most of its tool access when wanted.
- **3: parent repository.** On Windows, the parent is whatever folder holds the vault, so everything beside it is one add away from being committed. Avoiding that means moving the vault into a new parent. Nothing is gained over 2a.
- **4: shared workspace.** Meets "one setup for several vaults", keeps metadata outside vaults, and gives Android a natural root. Rejected because:
  - existing Windows vaults must be copied into the workspace;
  - there is no safe way to stop syncing one vault (untracking deletes it on other devices; a sparse checkout deletes it on this one);
  - one conflict stops the merge for every vault;
  - files beside the vaults depend on an allow-list that git_dart does not honor.

  Branch per vault keeps the one-setup benefit without these costs, with the shared access boundary of section 5.

## Validation

- Windows host (command-line Git 2.47.1, git2dart 0.5.6, git_dart 0.4.0): `spikes/git_backend/test/layouts_test.dart` and `test/layout2a_test.dart`.
- Android emulator (API 37, x86_64, debug build), both libraries: `integration_test/layout2a_test.dart`. Git directory in app support, vault in app documents; create, commit (CRLF and Cyrillic names kept), status, reopen, nothing written into the vault, a moved vault caught, another vault refused, relink with status intact.
- Not validated: a physical arm64 device (pre-release, M8); release builds (slice 8, under ARM64 translation on Android); the pointer file with GUI tools other than command-line Git; vaults inside OneDrive or Dropbox; Windows junctions and links; GitHub specifics of branch per vault (M7); recovery and relink with real network remotes (slices 4 and 7).

## Decisions on the open questions (owner, 2026-11-22)

- The narrow ADR-007 exception for versioned, portable `.plumo/` sync metadata, written only when sync is enabled, is accepted. All device-local application data remains outside the vault (section 6).
- No `.git` pointer file in the first release. External Git-tool support is revisited later, including detection of external modifications and concurrent access (section 2).
- Deleting more than half of the tracked notes needs explicit confirmation, whatever the vault's size, with a preview and the affected-file count (section 3).
- One remote with a branch per vault is kept as an option; the default is decided in M7 because of repository-level access permissions (section 5).
- Existing Git repositories are refused in the first release; explicit adoption may be considered later (section 7).
- Copying a vault as a new vault gives it a new ID; moving keeps it; two folders with one ID are never synced silently (section 3a).
- **One vault per remote on a device** (owner, 2026-11-29): two vaults on the same device never bind to the same remote, known by its stable identity (the provider and its immutable repository ID; a remote on this device by its path), never by name or URL. Checked when setting sync up, importing, binding, relinking, and before every sync, as part of readiness. A setup or import offers to open the vault already bound instead; bindings that already share a remote both stop, with nothing replaced or changed. The same remote on different devices stays valid. **A removed vault keeps its remote** (owner, 2026-11-30): a vault removed from Plumo keeps its files and its binding, which cannot sync while the vault is out of the list, is never deleted or replaced, and still counts: no other vault on this device may bind to that remote. Getting the vault again finds its folder by its sync identity, whatever name is typed, and reopens it as it is, relinking that binding, with nothing downloaded or overwritten. When its folder is not where Plumo keeps vaults, import says so and binds nothing; opening the folder brings it back.

## Later

- External Git-tool support: the pointer file of section 2, with detection of external modifications and concurrent access.
- Explicit adoption of an existing repository in a vault (layout 1 as a mode).
- How a new device lists vault names on a shared remote (M7).
