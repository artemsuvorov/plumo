# ADR-016: Configurable application data root on Windows, and portable mode

- Status: Proposed (2026-11-22), for the owner's review. Nothing is implemented; Plumo still uses `getApplicationSupportDirectory()`.
- Date: 2026-11-22
- Amends (if accepted): ADR-007 (storage roots on Windows), ADR-015 (where Git directories live)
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

## Decision (proposed)

### 1. One application data root for all device-local data

A single **app data root** holds every piece of persistent, device-local Plumo data:
- registry and settings;
- workspace state;
- SQLite indexes;
- link-update journals and offers;
- sync bindings and Git directories (ADR-015);
- logs, when they exist;
- any later metadata.

Vault Markdown files stay where they are; they are never inside the data root, and the data root is never inside a vault.

Inside the root, data is grouped by how it may be treated:

| Group | Contents | May be discarded? |
|---|---|---|
| Durable | registry, settings, workspace state, link-update journals, offers, sync bindings, **Git directories** | Never automatically. Git directories are durable data, not cache (ADR-015, section 4) |
| Rebuildable | SQLite indexes, caches | Yes, rebuilt from the notes (ADR-012) |
| Logs | diagnostics, bounded in size | Yes, by age or size |

"Clear cache" and index rebuilds touch only the rebuildable group.

### 2. Where the root is

- **Windows, standard installation:** `%LOCALAPPDATA%\Plumo` by default (not Roaming). The user can choose another folder, for example `D:\PlumoData`.
- **Windows, portable mode** (section 6): `data\` beside the executable, only when explicitly enabled.
- **Android: unchanged.** The root is `getApplicationSupportDirectory()` (app-private `files/`), as ADR-007 says, and is not user-configurable. Android's own storage settings handle moving an app to adoptable storage. No Android path changes, and no vault moves.

### 3. Bootstrap: the minimum in a predictable place

- Standard installation: `%LOCALAPPDATA%\Plumo\bootstrap.json`, always on the user's local profile, holding only:
  - a format version;
  - the root mode (`default` or `custom`);
  - the custom root's path;
  - the root's ID (below);
  - the state of a root change in progress, if any.
- Nothing else goes there: no vault list, no settings, no credentials.
- With the default root, the bootstrap sits inside the root itself.
- Portable mode needs no bootstrap outside the executable's folder (section 6).

### 4. Every root identifies itself

- Each root holds `plumo-data.json`: a format version, a random root ID created with the root, and its creation time.
- At startup Plumo resolves the root from the bootstrap and checks that the marker exists and its root ID matches the bootstrap's. Only then does anything open (registry, indexes, journals, Git).
- Stored data refers to the root's contents by relative path only. Bindings name their Git directory relative to the root. Vault locations stay absolute, because vaults are independent of the root. A root can then be moved as a whole without rewriting files.
- **One Plumo process per root.** A lock file in the root, held while the app runs, stops a second instance (an installed and a portable copy, or two windows) from writing the same data. A second instance reports the root as busy.

### 5. Missing, unavailable, or unexpected root: a recovery state, never a silent start

Plumo must never create an empty root in place of a missing one, because that looks exactly like data loss.

| Situation at startup | What Plumo shows |
|---|---|
| Configured root's drive or folder is missing (unplugged drive, network share down, renamed folder) | "Plumo's data folder is not available" with the path. Options: **Try again**; **Locate the data folder** (pick a folder; accepted only if its marker carries the expected root ID); **Use a different data folder** (explicit, see below). Nothing is created. |
| Folder exists but has no marker, or another root's ID | "This is not Plumo's data folder." The same options. |
| Root is read-only or full | An error state with the reason. No writes are attempted that could leave partial files. |
| Bootstrap unreadable | Do not overwrite it. Offer to locate the data folder or start a new one. |
| Root is locked by another instance | "Plumo is already running with this data folder." |

- "Use a different data folder" can mean **start a new, empty root**. Only the user can choose that, explicitly, with a warning that the registry, settings, and sync history in the missing root will not be there. Vault folders are never touched; they can be added again, and their `.plumo/vault.json` identities let sync reconnect (ADR-015, section 4).
- First launch is the only time a root is created without asking: no bootstrap exists, and the default location has no marker.
- Because `path_provider` creates folders silently, Plumo resolves the Windows root itself (known-folder lookup without creating anything), and creates directories only after the checks above.

### 6. Portable mode (evaluated; proposed as an explicit, later mode)

- **Enabled only explicitly:** a marker file beside the executable (for example `plumo-portable.json`) switches it on. Plumo never infers portable mode from the install directory being writable.
- **The root is `data\` beside the executable.** If the marker is present but the folder is not writable (for example a portable copy placed under Program Files, or on read-only media), Plumo shows an error state. It never falls back silently to `%LOCALAPPDATA%`.
- **Leaves no trace on the machine:** no bootstrap in `%LOCALAPPDATA%`, nothing in the registry, no other Plumo data.
- **Program Files stays fully supported** for standard installations: the executable folder is never written to, and no elevation is needed.
- **Vault paths:** a portable copy on a USB stick changes drive letter between machines. Vaults inside the portable folder (for example a `vaults\` folder beside `data\`) are stored relative to the executable; vaults elsewhere keep absolute paths and may need Relink (ADR-015, section 3) on another machine.
- **Credentials do not travel:** secure storage (Windows Credential Manager and DPAPI) is per user and machine. On another computer the user connects their account again. Tokens are never written into `data\`.
- **Risks:**
  - removable media disappear mid-write (the missing-root state, journals);
  - FAT32 and exFAT give weaker durability and no permissions;
  - FAT32 limits files to 4 GB (a Git pack could reach that);
  - antivirus scanning of an executable folder.
- **Recommendation:** design the root resolver for it now (it is only another way to find the root), and implement and test it after the configurable root, around M8 packaging. Not needed for the first sync release.

### 7. Changing the root: copy, verify, switch, keep the original

A root change runs **while nothing else has the data open**. The user chooses "Change data location" in Settings; Plumo restarts into a migration step before the composition root opens any store. No editor, index, journal, or Git operation runs during it.

1. **Check the destination:**
   - the folder is empty or new, writable, and not inside a vault, the old root, or the executable's folder;
   - it has enough free space for the root's size plus a margin;
   - warn about removable drives, network shares, and FAT32 or exFAT;
   - test-write, flush, rename, and delete a probe file.
2. **Record the change in the bootstrap:** state `copying`, the old and new roots, and a new root ID for the destination. The bootstrap keeps pointing at the old root.
3. **Prepare:** SQLite databases are checkpointed and closed (WAL), so their files are complete.
4. **Copy** every file and folder (durable, rebuildable, and logs), without following links, preserving relative paths.
5. **Verify:**
   - the same file list;
   - the same size and SHA-256 for every file;
   - each Git directory opens and resolves its HEAD and the binding's last pushed commit;
   - each SQLite database passes an integrity check (or is dropped and marked for rebuild, since indexes are rebuildable);
   - the new marker is written and read back.
6. **Switch:** the bootstrap is rewritten atomically (temporary file, flush, rename) to point at the new root, with the state `switched`.
7. **Keep the original:**
   - the old root is left complete, with a note marking it `retired` and naming its successor;
   - its lock is released;
   - it is never deleted automatically;
   - Plumo offers to delete it only after the new root has been used successfully (for example after a later launch), and only on the user's explicit request.

- **Interruption:** at any point before step 6 the bootstrap still names the old root, so the next start resumes or discards the partial copy (it is only ever deleted inside the destination, never at the source). After step 6 the new root is in use and the old one is intact.
- **Failure at any step** leaves the old root in use and says what failed.
- **Pointing at an existing root** (a root the user moved by hand, or one kept on D: across a Windows reinstall) is accepted through "Locate the data folder" when its marker is valid. No copy is needed. After a reinstall, a root on another drive therefore comes back without any recovery: vaults, bindings, and Git history are all intact.

### 8. Upgrading existing installations

Installations created before this ADR have their data in the Roaming folder. On first start of a version with this change:
- if no bootstrap exists but the old Roaming folder holds Plumo data, Plumo offers to move it to the default root (`%LOCALAPPDATA%\Plumo`) with the same copy, verify, switch steps;
- the Roaming folder is kept until the user removes it;
- declining keeps using the old folder as a custom root; nothing is lost either way.

## Effects on other decisions

- **ADR-007:** the Windows row of "Storage roots" changes from `getApplicationSupportDirectory()` (Roaming) to the app data root, default `%LOCALAPPDATA%\Plumo`, configurable. The rule that app-managed state never lives in a vault stays, as does ADR-015's narrow `.plumo/` exception. Android's rows are unchanged, and so are vault locations on both platforms.
- **ADR-015:** Git directories move from `<support>/sync/<bindingId>.git` to `<data root>/sync/<bindingId>.git`, in the durable group. Bindings name them relative to the root. A missing root stops sync for every vault with the recovery state above; it is never read as "no repository", which would start a re-initialization. Changing the root copies Git directories like any durable data, with sync paused.
- **ADR-012 and ADR-013:** indexes and journals move with the root, unchanged in format. Journals are durable and are verified on copy.
- **`lib/main.dart`:** `getApplicationSupportDirectory()` is replaced by a root resolver that runs first (Windows: bootstrap, marker, lock; Android: the support directory) and can stop startup in a recovery state before any store opens. All stores already receive their directories from the composition root, so no feature code changes.

## Consequences

- Users can put Plumo's growing data on any drive, and keep it across Windows reinstalls.
- Startup gains a resolution step and new error states that need UI and tests on Windows.
- Settings gains "Data location" with a guided, restartable migration.
- Packaging (M8) must check behaviour under MSIX if Plumo is ever packaged that way. MSIX redirects writes to `%LOCALAPPDATA%` into the package's own folder, so the default root's real location differs; custom roots on other drives still need testing there.

## Alternatives considered

- **Keep `getApplicationSupportDirectory()` (Roaming).** Rejected: Roaming is unsuitable for large device-local data, and it puts the data on C: with no choice.
- **Use `%LOCALAPPDATA%` with no choice.** Fixes Roaming, not the drive.
- **A separate, configurable location only for Git directories.** Splits durable data across two roots that can go missing independently, and makes bindings refer across roots. Rejected for one root with groups.
- **Store the root path in the Windows registry.** Works, but is invisible to users and to portable mode; a small JSON bootstrap in a known folder is simpler to inspect and back up.
- **Infer portable mode when the executable folder is writable.** Rejected: an installation in a writable folder would silently store data there.

## Open questions for the owner

- When to build it: before M6, so the first Git directories land in the right place (recommended), or as part of M6.
- Whether portable mode is in scope for the first release, or later as recommended.
- Whether a custom root on a network share is allowed (with a warning) or refused.
- How long the retired root is kept before Plumo offers deletion.
