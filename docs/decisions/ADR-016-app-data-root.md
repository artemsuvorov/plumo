# ADR-016: Configurable application data root on Windows, and portable mode

- Status: Accepted (2026-11-22, by the owner). Proposed 2026-11-22; revised the same day at the owner's request: the retired root is a temporary rollback copy that Plumo deletes itself after a verified migration (section 7), the data-root manager is independent of the sync type (sections 1 and 7), the bootstrap is separate from every data root (section 3), one instance owns a root during a move, and the new root starts read-only until it passes validation (section 7); then, for the data-root milestone, reinstall recovery without a bootstrap (section 5) and a precise prepare for snapshot consistency (sections 1 and 7); and finally a startup and migration protocol in place of locks across a restart (section 4) and an explicit Browse for existing data folder (section 5). Implemented by the data-root milestone, accepted by the owner on 2026-11-28, except portable mode (section 6), which is deferred to M8. What was clarified while building it is in `docs/09-milestones.md` (data-root milestone), and what it is proven against is in `docs/10-testing-quality.md`.
- Date: 2026-11-22
- Amends (if accepted): ADR-007 (storage roots on Windows), ADR-015 (the sync subsystem's data lives in its area of the data root)
- Related: ADR-012 (indexes), ADR-013 (link-update journals), `lib/main.dart` (the composition root)

## Context

The owner does not want Plumo to put persistent data unconditionally under the user profile on C: (2026-11-22). Git repositories and their history (ADR-015) can grow large, and users should be able to choose another drive. The owner treats a configurable data root as a user-facing requirement.

### What Plumo does today

- `lib/main.dart` is the only place that knows platform directories. It takes one directory, `getApplicationSupportDirectory()`, and puts all device-local state under it:
  - `vault_registry.json`
  - `settings.json`
  - `workspace/` (saved layouts)
  - `indexes/` (SQLite, WAL mode, ADR-012)
  - `link_updates/` (journals, ADR-013)
  - `link_offers/`
- On Windows, `path_provider_windows` 2.3.0 maps that call to the **Roaming** known folder plus the executable's `CompanyName` and `ProductName`: `%APPDATA%\io.github.artemsuvorov\Plumo`. It creates the folder if it is missing, without telling the caller. ADR-007 records this path.
- Vaults are created under `getApplicationDocumentsDirectory()\Plumo\` (Documents), or wherever the user picks on Windows. That is unaffected by this ADR.
- No logs and no Git repositories exist yet. ADR-015 puts Git directories under `<support>/sync/`.

### Why Roaming is wrong for this data

Roaming AppData is meant for small settings that follow a user between domain computers. Large, frequently written SQLite databases and Git object stores do not belong there, and they are device-local by design (ADR-015: bindings and Git directories are per device). On machines with roaming profiles they would be copied at every sign-in and sign-out.

## Decision

### 1. One application data root, subsystem-owned areas beneath it

A single **app data root** holds every piece of persistent, device-local Plumo data. Vault Markdown files stay where they are: they are never inside the data root, and the data root is never inside a vault.

**The data-root manager is generic.** It finds the root, checks it, locks it, and moves it. It does not know what any subsystem keeps, and it treats every area's contents as opaque files.

**Each subsystem owns one area** (a folder under the root) and registers it with the data-root manager through a small contract:
- **name and folder:** for example `vaults` (registry), `settings`, `workspace`, `indexes`, `links` (journals and offers), `sync`, `logs`;
- **group:** durable, rebuildable, or logs (below);
- **prepare:** make the area a consistent snapshot (owner, 2026-11-22):
  - stop new writes;
  - flush pending writes;
  - checkpoint SQLite (`wal_checkpoint(TRUNCATE)`) and close;
  - stop every background operation that could modify the area, and keep it stopped while the data is being copied.

  For example, the sync subsystem pauses and closes its provider's storage;
- **validate (given a root):** check its own data there and answer valid, rebuildable, or invalid with a reason. Only the subsystem knows what valid means for it.

| Group | Examples | May be discarded? |
|---|---|---|
| Durable | registry, settings, workspace state, link-update journals and offers, **sync data** | Never automatically |
| Rebuildable | indexes, caches | Yes; rebuilt from the notes (ADR-012) |
| Logs | diagnostics, bounded in size | Yes, by age or size |

"Clear cache" and index rebuilds touch only the rebuildable group.

**Sync data is opaque here.** The sync subsystem owns its area, and below it each sync provider keeps its state as it needs to. With the first provider, Git (ADR-015), that is bindings and Git directories. The data-root architecture makes no assumption about Git or any other provider. The sync subsystem validates its state through a provider abstraction; with Git, that is the provider's own check that each repository opens and its recorded commits exist. A later provider brings its own storage and its own validation, and nothing in this ADR changes.

### 2. Where the root is

- **Windows, standard installation:** `%LOCALAPPDATA%\Plumo\Data` by default (not Roaming). The user can choose another folder anywhere else, for example `D:\PlumoData`, on a local drive (network shares are refused in the first release, section 7).
- **Windows, portable mode** (section 6, deferred to M8): `data\` beside the executable, only when explicitly enabled.
- **Android: unchanged.** The root is `getApplicationSupportDirectory()` (app-private `files/`), as ADR-007 says, and is not user-configurable. Android's own storage settings handle moving an app to adoptable storage. No Android path changes, and no vault moves.

### 3. Bootstrap: the minimum in a predictable place

- Standard installation: `%LOCALAPPDATA%\Plumo\bootstrap.json`, in a fixed location on the user's local profile, holding only:
  - a format version;
  - the root mode (`default` or `custom`);
  - the custom root's path;
  - the root's ID (below);
  - the state of a root change in progress, if any.
- Nothing else goes there: no vault list, no settings, no credentials.
- **The bootstrap is independent of every data root** (owner, 2026-11-22). The fixed layout is:

  ```text
  %LOCALAPPDATA%\Plumo\bootstrap.json    the bootstrap, fixed
  %LOCALAPPDATA%\Plumo\Data\            the default data root
  ```

  The bootstrap is never inside a data root, never copied by a root change, and never touched by retired-root cleanup. A custom root may be anywhere else, but never `%LOCALAPPDATA%\Plumo` itself or a folder that contains the bootstrap. The bootstrap is written atomically (temporary file, flush, rename) and, with the instance lock beside it (section 4), is all Plumo keeps outside the data root on Windows.
- Portable mode needs no bootstrap outside the executable's folder (section 6).

### 4. Every root identifies itself

- Each root holds `plumo-data.json`: a format version, a random root ID created with the root, and its creation time.
- At startup Plumo resolves the root from the bootstrap and checks that the marker exists and its root ID matches the bootstrap's. Only then does any subsystem open its area.
- Stored data refers to the root's contents by relative path only. Subsystems refer to their own files relative to the root (the sync subsystem's bindings, for example). Vault locations stay absolute, because vaults are independent of the root. A root can then be moved as a whole without rewriting files.
- **One Plumo process per root.** Two locks, both taken at every start: the instance lock beside the bootstrap, and a lock file in the root, held while the app runs. Together they stop a second instance (another window, another Windows account pointing at the same root, or later a portable copy) from writing the same data. A second instance reports the root as busy.

**Startup and migration protocol** (owner, 2026-11-22). An operating-system lock is released when its process exits, so no lock can span a restart. Exclusive ownership comes from locks taken at every start plus migration state persisted on disk:
1. **Every Plumo instance first takes the instance lock** (`%LOCALAPPDATA%\Plumo\instance.lock`, beside the bootstrap, an exclusive operating-system lock) before it reads the bootstrap or opens any application data. If it cannot, it reports that Plumo is already running and opens nothing.
2. It reads the bootstrap. If a root change is recorded as not complete, the instance enters **migration recovery** and opens no store normally. Recovery resumes, rolls back, or continues cleanup as the recorded state says, before anything else.
3. It takes the **root lock** (`plumo.lock` in the root) of the root it will use; in migration recovery, of both the source and the destination.
4. It checks the root's marker and its **migration lease** (`migration.json` in the root): a persistent record, written into both roots when a move starts and removed when it completes or is rolled back. It names the move and its state, and it is excluded from the copy and the hashes, like the lock file. A root with a lease of an incomplete move is never opened normally, whoever finds it: another Windows account, a later portable copy, or an instance whose bootstrap was lost. That instance enters migration recovery if its bootstrap names the move, and otherwise reports the folder as busy with an unfinished move.
5. Only then are stores opened.

**Before the restart** of a move, the bootstrap's state and both leases are written and flushed. The process then exits and its locks are released. The next instance follows steps 1 to 5: it takes the locks again, finds the move incomplete, and continues it in the read-only verification phase. A competing instance that starts in the gap either gets the instance lock first, finds the same state, and continues the same recovery, or reports busy. None opens the source or the destination normally until the move is complete. The source therefore stays unmodified and a valid rollback target without any lock spanning the restart.

### 5. Missing, unavailable, or unexpected root: a recovery state, never a silent start

Plumo must never create an empty root in place of a missing one, because that looks exactly like data loss.

| Situation at startup | What Plumo shows |
|---|---|
| Configured root's drive or folder is missing (unplugged drive, network share down, renamed folder) | "Plumo's data folder is not available" with the path. Options: **Try again**; **Browse for existing data folder** (validated as below; a folder with a different root ID needs the user's confirmation); **Use a different data folder** (explicit, see below). Nothing is created. |
| Folder exists but has no marker, or another root's ID | "This is not Plumo's data folder." The same options. |
| Root is read-only or full | An error state with the reason. No writes are attempted that could leave partial files. |
| Bootstrap unreadable | Do not overwrite it. Offer **Browse for existing data folder** or an explicit new data folder. |
| A root holds the lease of an unfinished move | Migration recovery if the bootstrap names the move; otherwise "This data folder is in the middle of a move" and nothing is opened. |
| Root is locked by another instance | "Plumo is already running with this data folder." |

- "Use a different data folder" can mean **start a new, empty root**. Only the user can choose that, explicitly, with a warning that the registry, settings, and sync history in the missing root will not be there. Vault folders are never touched; they can be added again, and their `.plumo/vault.json` identities let sync reconnect (ADR-015, section 4).
- **A missing bootstrap does not prove a fresh installation** (owner, 2026-11-22). After a Windows reinstall, the bootstrap on C: is gone while a custom root on another drive survives.
  - With no bootstrap, Plumo creates nothing. It looks for a marked root at the default location and for legacy Roaming data, then shows a setup screen: use an existing data folder (offered first, preselected when one was found, and always with **Browse for existing data folder**), move data from an earlier version, or set up a new data folder.
  - An existing folder is accepted only after the checks below, including the read-only verification phase (section 7); only then is a new bootstrap written.
- **Browse for existing data folder** (owner, 2026-11-22): automatic discovery cannot find an arbitrary location, such as a custom root on D: after a Windows reinstall. So the setup screen and every recovery screen offer an explicit **Browse for existing data folder** (a folder picker). A picked folder is adopted only after checking:
  - **its marker:** present and readable;
  - **its format version:** supported (one from a newer Plumo is refused with "update Plumo first");
  - **its state:** not `retired` (its successor is named), no lease of an unfinished move (migration recovery is offered instead), not locked by another instance;
  - **its location:** a local folder (network shares refused);
  - **its contents:** every registered subsystem validates its area in the read-only verification phase.

  Only then is a bootstrap written that points at it. If the bootstrap still names another root ID, the user confirms that this is a different data folder. Nothing in the folder is changed by the checks.
  - A new, empty root is created only when the user chooses it.
- Because `path_provider` creates folders silently, Plumo resolves the Windows root itself (known-folder lookup without creating anything), and creates directories only after the checks above.

### 6. Portable mode (evaluated; deferred to M8 by the owner, 2026-11-22)

- **Enabled only explicitly:** a marker file beside the executable (for example `plumo-portable.json`) switches it on. Plumo never infers portable mode from the install directory being writable.
- **The root is `data\` beside the executable.** If the marker is present but the folder is not writable (for example a portable copy placed under Program Files, or on read-only media), Plumo shows an error state. It never falls back silently to `%LOCALAPPDATA%`.
- **Leaves no trace on the machine:** no bootstrap in `%LOCALAPPDATA%`, nothing in the registry, no other Plumo data.
- **Program Files stays fully supported** for standard installations: the executable folder is never written to, and no elevation is needed.
- **Vault paths:** a portable copy on a USB stick changes drive letter between machines. Vaults inside the portable folder (for example a `vaults\` folder beside `data\`) are stored relative to the executable; vaults elsewhere keep absolute paths and may need Relink (ADR-015, section 3) on another machine.
- **Credentials do not travel:** secure storage (Windows Credential Manager and DPAPI) is per user and machine. On another computer the user connects their account again. Tokens are never written into `data\`.
- **Risks:**
  - removable media disappear mid-write (the missing-root state, journals);
  - FAT32 and exFAT give weaker durability and no permissions;
  - FAT32 limits files to 4 GB (large sync data could reach that);
  - antivirus scanning of an executable folder.
- **Decision (owner, 2026-11-22): deferred to M8.** The root resolver is designed so portable mode is only another way to find the root; it is implemented and tested with M8 packaging.

### 7. Changing the root: copy, verify, switch, restart, clean up

The old root is a **temporary rollback copy, not a backup** (owner, 2026-11-22). Plumo removes it itself once the new root is proven, and never asks the user to delete it.

A root change runs while nothing else has the data open. The user chooses "Change data location" in Settings; Plumo restarts into a migration step before the composition root opens any store.

**Only one Plumo instance may own a data root during a move.** The moving instance holds the instance lock and the root locks of the source and the destination. When the move starts, it writes the migration lease into both roots and the move's state into the bootstrap. Across the restart, ownership is kept by the startup protocol of section 4, not by a lock: the next instance reacquires the locks and continues the move. Any other instance finds the move incomplete and enters migration recovery or reports busy. It never opens either root normally, and only the instance in migration recovery writes the bootstrap.

0. **Check the destination:**
   - it is empty or new, writable, and not inside a vault, the current root, the executable's folder, or the folder that holds the bootstrap;
   - it is on a local drive: **network shares are refused in the first release** (owner, 2026-11-22);
   - it has enough free space for the root's size plus a margin;
   - warn about removable drives and FAT32 or exFAT;
   - a probe file can be written, flushed, renamed, and deleted.

   Then record the change in the bootstrap (state `copying`, old and new paths, a new root ID); the bootstrap still points at the old root.
1. **Copy and verify the entire data root.** The move runs in a dedicated startup mode with no background work scheduled. Every registered subsystem runs **prepare** (section 1). The source's file list, sizes, and hashes are recorded and compared again after the copy, and any change aborts the move. The source root stays exclusively owned until the destination has passed the read-only verification phase: by its lock while this process runs, and by the startup protocol and the migration lease across the restart (section 4). Then every file and folder of every area is copied, without following links and keeping relative paths, and checked: the same file list, and the same size and SHA-256 for every file. The new root's marker is written and read back.
2. **Validate:** each registered subsystem runs **validate** against the new root. A rebuildable area that fails may be dropped and marked for rebuild; a durable area that fails stops the migration.
3. **Switch the bootstrap atomically** (temporary file, flush, rename) to the new root, with the state `switched`, still naming the old root.
4. **Restart into a read-only verification phase on the new root** (owner, 2026-11-22). Plumo opens every store and each subsystem validates again in normal operation, but **editing, autosave, sync, index writes, and every other write to the new root stay disabled** until all of them pass. The user sees that Plumo is checking the moved data. No user change can be written before this step succeeds, so switching back to the original never loses one.
5. **Mark the migration complete, enable normal operation, and delete the retired root.**
   - The bootstrap records `complete`, and the old root's marker is changed to `retired`.
   - Plumo then deletes the retired root in the background.
   - It deletes a folder only if its marker carries the old root ID and the state `retired`. A folder whose marker is gone or different is not deleted; the cleanup is dropped and logged, because the folder may hold something else.

**Failures:**
- **Before step 3:** the bootstrap still names the original root, which is untouched. Plumo keeps using it, says the move did not succeed (in plain terms, with the reason), and deletes the partial copy inside the destination only.
- **At step 4:** the bootstrap is switched back atomically to the original root, which was never written to after the copy. The new copy is discarded, and the user is told the move was undone.
- **Interrupted at any point** (crash, power loss): the bootstrap's state says where it stopped. The next start resumes, rolls back, or continues cleanup accordingly.

**Cleanup that cannot finish** (files locked by antivirus or an indexer, a drive offline):
- The bootstrap keeps a pending-cleanup entry.
- Plumo retries at later starts and when idle, with growing intervals.
- Partial deletion is harmless, because the folder is already retired.
- There is at most one retired root at any time: a new root change first finishes the previous cleanup or abandons it under the rule above. Retired roots never accumulate.
- The user is never asked to delete anything. Diagnostics may mention a cleanup still pending.

**What the user sees:** that Plumo is moving its application data, its progress, and the result. Moving data, checking it, done, or the move was undone with a plain reason. No folder structure, subsystem names, Git, repositories, or other sync-backend terms. Detailed reasons go to logs.

**Pointing at an existing root** (moved by hand, or kept on D: across a Windows reinstall, when the bootstrap is gone; section 5) is accepted through **Browse for existing data folder** after the checks of section 5, including the read-only verification phase. No copy is made. After a reinstall, a root on another drive comes back with vaults, settings, and sync data intact.

### 8. Upgrading existing installations

Installations created before this ADR keep their data in the Roaming folder. On the first start of a version with this change, if no bootstrap exists but the Roaming folder holds Plumo data:
- Plumo moves it to the default root (`%LOCALAPPDATA%\Plumo\Data`) with the lifecycle of section 7, including the automatic removal of the Roaming copy after the new root is verified;
- if the move fails, Plumo keeps running from the Roaming folder, which is untouched, and tries again at a later start.

## Effects on other decisions

- **ADR-007:** the Windows row of "Storage roots" changes from `getApplicationSupportDirectory()` (Roaming) to the app data root, default `%LOCALAPPDATA%\Plumo\Data`, configurable, found through the fixed bootstrap `%LOCALAPPDATA%\Plumo\bootstrap.json`. The rule that app-managed state never lives in a vault stays, as does ADR-015's narrow `.plumo/` exception. Android's rows are unchanged, and so are vault locations on both platforms.
- **ADR-015:** the sync subsystem owns the `sync` area of the data root (durable). How its provider lays out data there is ADR-015's: with Git, bindings and Git directories under `<data root>/sync/`, named relative to the root. The sync subsystem implements prepare and validate through its provider abstraction. A missing root stops sync for every vault with the recovery state above; it is never read as "no sync data", which would start a re-initialization. Changing the root moves sync data like any durable area, with sync paused, and nothing Git-specific is part of the general data-root architecture.
- **ADR-012 and ADR-013:** indexes and journals are areas of their subsystems and move with the root, unchanged in format. The index area is rebuildable; journals are durable and validated by their subsystem.
- **`lib/main.dart`:** `getApplicationSupportDirectory()` is replaced by a root resolver that runs first (Windows: bootstrap, marker, lock; Android: the support directory) and can stop startup in a recovery state before any store opens. All stores already receive their directories from the composition root. Each subsystem gains its area registration (prepare and validate); feature code otherwise does not change.

## Consequences

- Users can put Plumo's growing data on any drive, and keep it across Windows reinstalls.
- Startup gains a resolution step and new error states that need UI and tests on Windows.
- Settings gains "Data location" with a guided, restartable migration that cleans up after itself.
- Every subsystem with persistent data must implement prepare and validate, and new subsystems register an area instead of picking folders of their own.
- Packaging (M8) must check behaviour under MSIX if Plumo is ever packaged that way. MSIX redirects writes to `%LOCALAPPDATA%` into the package's own folder, so the default root's real location differs; custom roots on other drives still need testing there.

## Alternatives considered

- **Keep `getApplicationSupportDirectory()` (Roaming).** Rejected: Roaming is unsuitable for large device-local data, and it puts the data on C: with no choice.
- **Use `%LOCALAPPDATA%` with no choice.** Fixes Roaming, not the drive.
- **A separate, configurable location only for sync data.** Splits durable data across two roots that can go missing independently, and makes bindings refer across roots. Rejected for one root with groups.
- **Store the root path in the Windows registry.** Works, but is invisible to users and to portable mode; a small JSON bootstrap in a known folder is simpler to inspect and back up.
- **Infer portable mode when the executable folder is writable.** Rejected: an installation in a writable folder would silently store data there.

## Decisions on the open questions (owner, 2026-11-22)

- **Implementation:** before M6, so the first sync data lands in the data root.
- **Portable mode:** deferred to M8 (section 6).
- **Network shares:** refused as a data root in the first release (section 7).
- **Retired data:** cleaned up automatically after a successful restart and verification (section 7).
- **Bootstrap:** fixed at `%LOCALAPPDATA%\Plumo\bootstrap.json`, separate from every data root; the default root is `%LOCALAPPDATA%\Plumo\Data` (section 3).
- **Android:** its storage design is unchanged (section 2).
