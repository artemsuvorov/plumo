# ADR-015: Sync repository layout

- Status: Proposed (2026-11-22), for the owner's review. Not accepted; nothing in Plumo depends on it yet. Revised 2026-11-22 after the owner accepted layout 2a as the preferred direction and listed six points to close first: external tools, relinking a moved vault, the Git directory's lifecycle, the access boundary of branch per vault, portable metadata, and an Android prototype.
- Date: 2026-11-22
- Related: D-02 in `docs/12-open-decisions.md`, ADR-003 (Git first), ADR-006 (merge engine, no merge without a base), ADR-007 (app storage locations), the M5 plan in `docs/09-milestones.md`, slice 3 of `docs/spikes/M5-git-backend.md` (the evidence), ADR-014 (backend, to come), the conflict-copy ADR (to come)

## Context

Sync needs a Git repository for each vault's notes. Where it lives decides whether existing vaults must move, what turning sync off does, what other tools see, how failures spread, and whether Git can pick up files that are not notes. The owner prefers setting up one remote for several vaults (D-02), asked that no layout be assumed, and required that any migration be explicit, recoverable, and non-destructive (2026-11-22).

M5 slice 3 compared four layouts with small real repositories: `.git` in the vault (1), a Git directory outside the vault (2), a parent repository containing the vault (3), and a shared workspace of several vaults (4). The owner accepted layout 2a as the preferred direction (2026-11-22). Follow-up prototypes covered the six points above on Windows and, for layout 2a itself, on the Android emulator with both candidate libraries.

## Decision (proposed)

### 1. One repository per vault, Git directory outside the vault, bare on disk

- Each synced vault has its own Git directory in app support, under a sync-binding ID (for example `<support>/sync/<bindingId>.git`), never inside a vault (ADR-007). Vaults stay where they are on both platforms; enabling sync never moves one.
- **On disk the Git directory is bare: it records no working tree.** Plumo attaches the vault as the working tree in memory each time it opens the repository (libgit2's `set_workdir`, git_dart's explicit `workTree`, command-line Git's `--work-tree`). A tool or a mistake that opens the Git directory alone therefore acts on no folder at all. Prototyped with command-line Git and both libraries; nothing is written into the vault.
- Plumo always opens a repository by its Git directory. It never searches upward from a folder (git_dart's `Repository.open` walks into parent repositories; git2dart's separate-workdir init writes a `.git` file, so a bare init is used).

### 2. External Git tools: Plumo-only by default, a pointer file on request

| | Plumo-only (default) | `.git` pointer file (opt-in per vault) |
|---|---|---|
| What is in the vault | Nothing Git-related | A one-line `.git` file (`gitdir: <path in app support>`), generated on this device |
| Git directory on disk | Bare; records no working tree | Must record the vault as its working tree (`core.bare=false`, `core.worktree`), or tools refuse (prototyped) |
| Command-line Git and GUIs in the vault | See no repository | Work from the vault and its subfolders: status, log, history |
| Committed or synced | — | Never: Git never tracks a `.git` entry (prototyped). File-sync tools (OneDrive) may still copy it to another computer, where it points nowhere |
| A copy of the vault folder | A plain folder with notes | **Tools in the copy act on the original vault** (prototyped), because the Git directory names the original as its working tree |
| A moved vault | Plumo's identity check catches it | Tools refuse until relink rewrites the pointer and `core.worktree` |
| What tools can do to Plumo's state | Nothing | Anything: commit, switch or create branches, rebase, change configuration, run the user's hooks |
| Safety of "bare on disk" | Kept | Given up for that vault: the directory records a path |

Rules when the pointer is on: Plumo generates it, never commits it, and removes it when sync is turned off or the vault is relinked (relink rewrites it). Before every sync Plumo re-checks what tools may have changed: the current branch is the vault's branch, HEAD descends from the last pushed commit, no merge, rebase, or lock is in progress, and the configuration values Plumo pins (`core.autocrlf=false`, `core.ignorecase`) are still set. Anything unexpected stops the sync with an explanation. A pointer found in a folder other than the bound one (a copy) is reported, not followed.

Trade-off: the pointer is the only way to give users their history in ordinary Git tools, and it costs exactly what it gives: tools can then change the repository under Plumo, and folder copies become dangerous. Default off; worth offering as an explicit advanced option.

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
  5. Only after the user confirms does Plumo update the binding (one atomic write) and, with the pointer on, rewrite the pointer and `core.worktree`.
- **Mass-deletion guard,** independent of the cause: a sync that would commit the deletion of every note, or of more than half of them and at least ten, stops and asks. Prototyped as a rule; thresholds to tune in M6.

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
- So vaults that need different access, separate sharing, or a different lifetime use a remote of their own. M7 offers both; the default for a user's personal vaults is one remote.
- Open for M7: how a new device lists vault names without fetching every vault (branch names carry only IDs).

### 6. Local app state and synchronized vault metadata

| Local app state (app support, never synchronized) | Synchronized vault metadata (`.plumo/` in the vault, committed) |
|---|---|
| Vault registry and locations | `vault.json`: format version and stable vault ID |
| Sync binding: binding ID, vault ID, Git directory, attached folder, remote, branch, `lastPushed`, first commit | `conflicts/<conflictId>.json`: conflict-copy records (format in the conflict-copy ADR) |
| The Git directory itself | |
| Sync records and journals, link-update journals, pending offers | |
| Indexes and caches; credentials (secure storage) | |

- **A narrowly scoped exception to ADR-007 is needed** and proposed: Plumo may write one folder, `.plumo/`, at the root of a vault, only once sync is enabled for it, holding only small, versioned, text metadata that must travel with the notes to every device. Never device paths, bindings, credentials, caches, indexes, journals, or local timestamps. Unknown fields and files are preserved. Plumo's tree and index already hide it. Turning sync off leaves it, so turning sync on again finds the same identity.
- Without the exception, identity would live only in Git refs or history: invisible to folder copies and other editors, and tied to Git rather than to the vault, against ADR-006's backend independence.
- **Conflict-copy identity becomes available atomically with the copy:**
  - the copy and its record are created in one commit (prototyped: they travel together);
  - applying files received by sync writes the record before the copy;
  - during an apply, a file whose name carries a conflict ID but whose record is not there yet is held back, never shown as an ordinary note;
  - outside an apply, only a record makes a file a copy, so a user's note that merely looks like one stays ordinary;
  - the apply step is journaled, so a crash leaves both or a resumable apply.

  Details belong to the conflict-copy ADR.
- **Duplicate identity:** a copy of a vault folder carries the same `vault.json`. Two registered folders with one vault ID are reported; the user chooses whether the copy becomes a new vault (new ID) or stays unsynced. Clone, duplicate, and fork rules are the conflict-copy ADR's (owner, 2026-11-22).

### 7. Existing repositories, nested repositories, and staging

- In the first sync release, Plumo does not enable sync for a vault whose root holds a `.git`. It says why and changes nothing. Folders inside a vault that hold their own `.git` are reported as not synced; their notes stay in the tree.
- Plumo stages only the vault's own paths, after the identity check; never "everything under the root".

## Consequences

- No migration on either platform. Turning sync on or off never touches a note.
- A conflict, failed push, or broken repository affects one vault.
- Plumo writes one hidden folder, `.plumo/`, into every synced vault (section 6).
- External tools see no repository unless the user turns the pointer on, with the costs in section 2.
- A folder copy carries notes and identity but no history; history comes back from the remote.
- The Git directory must be protected like user data (section 4): never cleared with caches, kept on vault removal unless the user says otherwise.
- Relink is a user-facing flow M6 must build, with the mass-deletion guard.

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
- Not validated: a physical arm64 device and release builds (planned, slice 8); the pointer file with GUI tools other than command-line Git; vaults inside OneDrive or Dropbox; Windows junctions and links; GitHub specifics of branch per vault (M7); recovery and relink with real network remotes (slices 4 and 7).

## Open questions for the owner

- Accept the scoped ADR-007 exception for `.plumo/` (section 6)?
- Offer the pointer file as an advanced option in the first sync release, or later?
- The mass-deletion guard's thresholds.
- Branch per vault on one remote as the default, with a separate remote per vault as the option for different access (section 5), to be confirmed in M7 with GitHub's limits in view.
- Should a later release adopt an existing repository in a vault (layout 1 as an explicit mode)?
