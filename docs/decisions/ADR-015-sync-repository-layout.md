# ADR-015: Sync repository layout

- Status: Proposed (2026-11-22), for the owner's review. Not accepted; nothing in Plumo depends on it yet.
- Date: 2026-11-22
- Related: D-02 in `docs/12-open-decisions.md`, ADR-003 (Git first), ADR-007 (app storage locations), the M5 plan in `docs/09-milestones.md`, slice 3 of `docs/spikes/M5-git-backend.md` (the evidence), ADR-014 (backend, to come), the conflict-copy ADR (to come)

## Context

Sync needs a Git repository for each vault's notes. Where it lives decides whether existing vaults must move, what turning sync off does, what other tools see, how failures spread, and whether Git can pick up files that are not notes. The owner prefers setting up one remote for several vaults (D-02), asked that no layout be assumed, and required that any migration be explicit, recoverable, and non-destructive (2026-11-22).

Four layouts were compared with small real repositories in M5 slice 3: `.git` in the vault (1), a Git directory outside the vault (2), a parent repository containing the vault (3), and a shared workspace of several vaults (4). The comparison and the evidence are in the spike document.

## Decision (proposed)

1. **One repository per vault, with its Git directory outside the vault (layout 2a).**
   - The Git directory lives in app support, under a sync-binding ID (for example `<support>/sync/<bindingId>.git`), never inside a vault (ADR-007).
   - The vault folder is the working tree. Plumo writes no `.git` file or folder into it.
   - Vaults stay where they are on both platforms. Enabling sync never moves a vault.
2. **Plumo always opens a repository by its Git directory and passes the working tree itself,** from the vault registry. It never searches upward for a repository. (git_dart's `Repository.open` walks up into a parent repository; git2dart's separate-workdir init writes a `.git` file, so a bare init plus `core.worktree` or an explicit working tree is used instead.)
3. **Identity check before every sync.** The vault folder must exist, and the vault identity stored in it must match the binding. Otherwise sync stops and says why. A moved vault already makes Git refuse to open; a binding that points at the wrong folder would otherwise look like every note deleted.
4. **Synchronized vault metadata lives in a `.plumo/` folder at the vault root, tracked in the repository.** It holds the stable vault identity and conflict-copy identity (the conflict-copy ADR decides the format). Plumo's tree and index already hide dot-named entries. This is synchronized data that belongs to the vault, unlike app-managed state (registry, indexes, bindings), which stays in app support. ADR-007's rule needs that distinction written into it if this is accepted.
5. **One remote for several vaults: a branch per vault** (`vaults/<vaultId>`), each pushed by that vault's own repository. A new device lists the vaults from the remote's branches and takes the ones the user picks. Histories, working trees, merges, and failures stay separate. Whether the M7 GitHub flow uses this or one remote repository per vault is decided in M7; both fit this layout.
6. **Turning sync off** removes the binding. The Git directory is kept (or deleted on request) in app support. No note, folder, or file in the vault changes, and nothing is pushed.
7. **Vaults with their own `.git`, and nested repositories:** in the first sync release, Plumo does not enable sync for a vault whose root holds a `.git`. It says why, and changes nothing. Folders inside a vault that hold their own `.git` are reported as not synced; their notes stay in the tree.
8. **Only the vault's own paths are staged,** after the identity check. Never "everything under the root".

## Consequences

- No migration on either platform; existing vaults sync where they are.
- Turning sync off or on never touches a note.
- A conflict, failed push, or broken repository affects one vault.
- A copy of a vault folder carries its notes and its `.plumo/` identity, but no history. History comes back from the remote. Clearing app support loses local history, never notes; re-binding is a first sync against existing files.
- External Git tools see no repository in the vault. A later, explicit option could write a `.git` file (layout 2b) for users who want that.
- A folder copy duplicates the vault identity. Plumo must notice two registered folders with one identity and ask whether the copy becomes a new vault (with a new identity) or stays unsynced. This ADR names the case; the conflict-copy ADR defines identity rules for clone, duplicate, and fork (owner, 2026-11-22).
- Plumo writes one hidden folder, `.plumo/`, into every synced vault.

## Alternatives considered

- **1: `.git` in the vault.** Best for external tools, and a folder copy carries the history. Rejected as the default: the repository can be changed under Plumo by other tools, an existing repository's history and configuration would become Plumo's to commit into, file-sync tools such as OneDrive can corrupt a live `.git`, and Git data would sit inside the vault. Could come back later as an explicit "use this existing repository" mode.
- **3: parent repository.** On Windows, the parent is whatever folder holds the vault, so everything beside it is one add away from being committed. Avoiding that means moving the vault into a new parent. Nothing is gained over 2a.
- **4: shared workspace.** Meets "one setup for several vaults", keeps metadata outside vaults, and gives Android a natural root. Rejected because:
  - existing Windows vaults must be copied into the workspace;
  - there is no safe way to stop syncing one vault (untracking deletes it on other devices; a sparse checkout deletes it on this one);
  - one conflict stops the merge for every vault;
  - files beside the vaults depend on an allow-list that git_dart does not honor.

  Branch-per-vault keeps the one-setup benefit without these costs.

## Open questions for the owner

- Accept `.plumo/` inside synced vaults, amending ADR-007, or keep identity elsewhere (only in Git history or refs, which external copies and other editors do not see)?
- Branch per vault on one remote, or one remote per vault created by M7? Decide in M7 with GitHub's limits in view.
- Should a later release adopt an existing repository in a vault (layout 1 as an explicit mode)?
- Where exactly the binding record lives, and its format (part of the M6 sync-record design).
