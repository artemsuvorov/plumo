# ADR-007: App storage locations, Android app-private vaults, and backup policy

- Status: Accepted. Amended by ADR-015 (2026-11-22), by ADR-018 (2026-11-22: conflict data in `.plumo/conflicts/`): a narrow exception for synchronized `.plumo/` metadata in synced vaults. Amended by ADR-016 (2026-11-22): on Windows, app-managed state moves to a configurable app data root (default `%LOCALAPPDATA%\Plumo\Data`) found through a fixed bootstrap. Implemented at startup on the `data-root` branch (2026-11-28): a new installation sets up the data root explicitly, and an installation with Roaming data keeps using it as it is until that data is moved (ADR-016, section 8; data-root slice 8). Android is unchanged.
- Date: 2026-11-15
- Resolves: D-01 in `docs/12-open-decisions.md`

## Context

Android user-selected folders are reached through the Storage Access Framework (SAF): URI/document-provider access with persisted grants instead of ordinary filesystem paths. That complicates every file operation and makes a Git working tree on that storage uncertain. The owner decided (D-01) that Android vaults live exclusively in app-private storage for the MVP. Windows keeps ordinary filesystem paths.

The app also owns state that is not note content (vault registry, indexes, caches, later sync bases and conflict records). `docs/04-architecture.md` requires that state to live outside vault trees.

## Decision

### Storage roots

| Purpose | API (`path_provider`) | Windows | Android |
|---|---|---|---|
| User content: vaults and Markdown files | `getApplicationDocumentsDirectory()` | the user's Documents folder | app-private `app_flutter/` |
| App-managed state: vault registry, indexes, caches, future sync/conflict metadata | Android: `getApplicationSupportDirectory()`. Windows: the app data root of ADR-016, never `path_provider`'s support directory, which creates the Roaming folder silently | `%LOCALAPPDATA%\Plumo\Data` by default, or a folder the user chose; an earlier installation's `%APPDATA%\io.github.artemsuvorov\Plumo` until its data is moved | app-private `files/` (unchanged) |

- New vaults are created as `<documents>/Plumo/<vault folder>/`. The folder name comes from the vault name given at creation and is validated as one safe path segment. It does not change if the vault's display name changes later. ID, folder name, display name, and collision rules are defined in "Vault identity and naming" in `docs/05-domain-and-filesystem.md`.
- On Windows the user may also register an existing folder anywhere through a directory picker.
- Android has no folder picker. User-selected SAF folders are not a vault location.
- The app never creates files or folders inside a vault tree for its own use. All app-managed state is in the support directory, keyed by the app-generated vault ID.
  - **One exception, from ADR-015 (accepted 2026-11-22):** once sync is enabled for a vault, Plumo may write a `.plumo/` folder at the vault root, holding only small, versioned, text metadata that must travel with the notes to every device (the stable vault ID and conflict-copy records). It is committed with the notes. **Amended by ADR-018 (accepted 2026-11-22):** `.plumo/conflicts/` also holds immutable, content-addressed snapshots of conflicting note versions and immutable resolution events, so that conflict recovery travels with the vault. Device-local data (registry, sync bindings, Git directories, journals, indexes, caches, credentials) stays in the support directory.
- Raw paths stay inside the storage adapter and the composition root. Domain and UI code use vault IDs and relative `VaultPath` values.

### Android backup

Android Auto Backup and device-to-device transfer are **explicitly disabled** for M1 (`android:allowBackup="false"` plus `dataExtractionRules` excluding every domain). This is a deliberate decision, not a platform default:

- Auto Backup has a small per-app quota, is opaque to the user, and restores whole app data later. That could restore a stale registry next to different vault contents.
- Future app-managed state will include credentials and sync metadata that must not leave the device that way.
- Relying on it would suggest a backup guarantee that does not exist.

**Disabled Android backup is not a backup solution and the app does not claim to provide one.** Before the first release, at least one of the following must exist and work on Android: export/import of vaults, or built-in sync (M6/M7). Treat this as a release blocker.

## MVP storage limitations (Android)

Until export/import or sync exists, an Android vault is a single copy on the device:

- **Loss:** uninstalling the app, "Clear storage" in system settings, a factory reset, or a lost/broken device deletes every Android vault. Nothing restores it, because backup is disabled.
- **No outside access:** other apps, file managers, and USB file transfer cannot read or write the vault files. (Only `adb run-as` on debuggable builds can, which is a developer tool.)
- **No export yet:** M1 provides no export, share, or import. These are planned features, not part of M1.

The files remain ordinary UTF-8 Markdown, so export and sync can copy them without conversion.

## Consequences

- One `dart:io`-based storage adapter serves both Windows and Android. No SAF adapter or platform channel is needed.
- A Git working tree on Android is an ordinary directory, which lowers M5 risk. M1 runs a small `git2dart` smoke test on Android to confirm this early.
- The `VaultStorage` port is kept: it holds the data-safety rules (relative paths, atomic writes, traversal prevention) and is the test seam. It is not a SAF abstraction any more.
- On Windows, the Documents folder may be redirected to OneDrive by the user's system. Vaults created there are then synced by OneDrive outside the app's control. Note this in the UI copy when sync arrives; M1 does not detect it.
- Release planning gains a hard dependency: export/import or sync before release.

## Revisit when

- Users need Android vault files visible to other apps. Prefer an explicit export/share or import feature first; reopen SAF only with a new spike.
- Export/import or sync ships: re-evaluate whether any Android backup participation is useful.
