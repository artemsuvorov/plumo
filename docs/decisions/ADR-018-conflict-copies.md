# ADR-018: Conflict copies

- Status: **Accepted** (2026-11-22, by the owner). Proposed and revised twice the same day with the owner's decisions (below). **Implementation is deferred to M6**; nothing in Plumo implements this yet.
- Date: 2026-11-22
- Implements: the user-facing conflict requirements approved for M5, with the owner's decisions of 2026-11-21 and 2026-11-22. Since M5 slice 9 they are specified canonically in `docs/16-conflict-resolution.md`, "User-facing conflict handling". Crash safety of creation and resolution is designed in `docs/18-sync-record-and-recovery.md`.
- Amends: ADR-015, section 6, and ADR-007's `.plumo/` exception, which allowed only small text metadata. `.plumo/conflicts/` also holds content-addressed snapshots of note versions and resolution events (section 4).
- Related:
  - ADR-006: the merge engine, and no merge without a base;
  - ADR-011: note identity, link resolution, backlinks;
  - ADR-012: the index;
  - ADR-013: the journal pattern;
  - ADR-014: the backend;
  - ADR-015: layout 2a, the stable vault ID, duplicate identity;
  - evidence: slices 5–8 of `docs/spikes/M5-git-backend.md`.

## Context

When two devices change one note in ways the merge engine cannot combine, Plumo must:
- keep both versions;
- let the user keep working;
- ask the user to choose;
- never decide by last writer, or by which device ran the sync.

The owner prefers keeping the other version as a **conflict copy**: an ordinary Markdown file in the vault, rather than only in Git history (2026-11-21). The copy must also:
- carry a portable identity;
- have a deterministic ID, the same on every device;
- become visible together with its identity;
- stay out of link resolution;
- survive crashes.

**Slice 5 prototyped:**
- the ID;
- one copy written identically by two devices;
- a third device recognizing the copy by its record;
- the link and backlink exclusions, with Plumo's own resolver.

**On accepting slice 5 (2026-11-22),** the owner decided that the lower-hash rule is a deterministic **placement** mechanism, never a resolution.

## Decision

### 1. When a conflict copy is made

The merge input of slice 5 gives each note a case. A conflict is recorded only for cases the merge engine (ADR-006) cannot resolve automatically.

| Case | Conflict when | Files while unresolved |
|---|---|---|
| `bothModified` | the three-way merge finds overlapping changes | the **placed** version at the note's path, the other as a **copy** |
| `addVsAdd` | both sides added different content at one path, or one renamed onto a path the other added | the placed version at the path, the other as a copy |
| `noBase` (reconnecting without history, ADR-015, section 4) | the two contents differ | the placed version at the path, the other as a copy. A file present on one side only is not a conflict copy: it is listed to keep or remove, as ADR-015 says |
| `deleteVsEdit` (either direction) | always (owner, 2026-11-21) | the **edited version at its own path** (its new path, if the editing side also renamed it), marked as in conflict. There is no copy, because there is no second content. The deletion is recorded, not applied |
| `renameVsEdit` | the renaming side also changed the content, so the rename is a guess | the edited version at the base path, the renamed version as a copy named after the rename destination |
| `renameVsRename` | always | the version whose destination sorts first, at that destination; the other as a copy named after its own destination |

- **Not a conflict:** in `renameVsEdit`, when the renaming side's content equals the base, the rename is certain. The merge engine applies both changes, the edited content at the new path.
- **Clean changes still apply:** every other change in the same sync goes through (doc 16: one conflict never blocks the vault).

### 2. Deterministic placement is not resolution

Wherever there are two contents, one rule that every device evaluates alike decides which version stays at the canonical path and which goes into the copy:
- **by content:** the version whose content hash (section 3) sorts first, as lower-case hex;
- **by path,** for `renameVsRename`: the destination path that sorts first, by UTF-8 bytes;
- `deleteVsEdit` and `renameVsEdit` place by operation, as in section 1, never by device.

**That rule only places the two versions.** It means nothing beyond "every device writes the same files":
- **The conflict stays unresolved** until the user chooses. It is listed, and marked on both files with the same "in conflict" badge. Nothing presents the placed version as chosen, newer, or preferred.
- **Labels** (owner, 2026-11-28):
  - only the device that detected the conflict says "this device's version" and "the other device's version", from its merge input. It keeps which version was its own only in its device-local sync report;
  - every device that only received the conflict says "Version 1" and "Version 2", ordered by content hash. So does the detecting device once it can no longer reconstruct its detection context: in M6, once a later sync report has replaced that one;
  - provenance is never inferred from the Git reflog, which records local ref movements, not who wrote a version, and there is no device-provenance tracking;
  - labels are never written to synchronized files, conflict records, or objects, and no sync metadata or Git identity changes for them.
- **No default resolution:** no timeout, no "keep the placed one" default, and no batch resolve that picks a side unless the user chooses it, per conflict or explicitly for a listed group.
- **Every version stays recoverable,** before and after resolution (section 8). For `deleteVsEdit`, the edited version stays as a file and the deletion is only recorded.

### 3. Identity

- **Vault identity:** the stable vault ID from `.plumo/vault.json` (ADR-015), generated when sync is first enabled. It is never the device-local registry ID.
- **Content hash:** SHA-256 of the file's exact bytes, with no normalization of line endings, BOMs, or Unicode.
  - It is backend-independent. The slice-5 prototype hashed Git blob IDs; Plumo uses SHA-256 of the bytes, so a non-Git backend computes the same IDs (ADR-006).
  - A deleted side has no hash and is written as `null`.
- **Paths:** vault-relative, as stored (ADR-011, section 1a), never `nameKey`-normalized. Both devices read them from the same committed trees.
- **Conflict ID:** SHA-256, as lower-case hex, of a canonical descriptor:

  ```json
  {"v":1,"vault":"<vault ID>","base":[<base path or null>,<base hash or null>],"sides":[[<op>,<result path or null>,<hash or null>],[...]]}
  ```

  - `op` is one of `unchanged`, `added`, `modified`, `deleted`, `renamed`.
  - `base` is `[null,null]` when there is no common base.
  - **The two sides are sorted by their serialized form,** so "local" and "remote" never appear and both devices compute the same ID (owner, 2026-11-21).
  - **Rename conflicts carry both result paths** (owner, 2026-11-22). Rename vs. rename holds both destinations; rename vs. edit holds the base path, the destination, and both resulting contents.
  - The JSON has a fixed key order, no whitespace, and is UTF-8.
  - Slice 5 checked, on two independent device repositories and for every case, that both views give the same ID, and that two different conflicts on one note get different IDs.
- **Copy name** (owner, 2026-11-22): `<stem> (conflict <first 12 hex of the conflict ID>)<extension>`, beside the file it is named after, in the same folder.
  - The word "conflict" is fixed and not localized, so devices in different languages write the same name.
  - A name over 255 UTF-8 bytes has its stem cut at a code-point boundary until it fits, then loses any trailing dot or space that doc 05's portable rules forbid. The rule is deterministic.
  - Not in a hidden folder: a dot-named folder would hide the copy from the tree and the index (slice 3).
- **If the copy path is already taken** by a file that is not this conflict's copy (a user's note with that name, or a `nameKey` collision under ADR-011):
  - the step writes nothing: no copy, no record, no objects, and the note stays as this device had it (owner, 2026-11-28);
  - the step is blocked, and its blocked sync record (doc 18) keeps the base, both versions, and the file at the copy's name, so no version depends on objects that no record names;
  - every later sync and startup recovery report it as "the conflict copy could not be created", naming the path to free;
  - once the user renames or removes that file, retrying plans again from the current files and records the conflict as usual;
  - it is never overwritten and never written under another name, which could differ between devices.

### 4. Synchronized conflict data

Everything below lives in `.plumo/conflicts/`. It is committed with the notes and hidden from the tree and the index, like all of `.plumo/`. Every file is immutable: written once, never edited. Plumo never deletes one automatically.

```text
.plumo/conflicts/
  <conflictId>.json                          identity record, one per conflict
  objects/<sha256>                           content-addressed snapshots of note versions
  resolutions/<conflictId>-<eventId16>.json  resolution events, any number per conflict
```

**Identity record** (`<conflictId>.json`). It is written when the conflict is detected and **kept after resolution** (owner, 2026-11-22), so the identity that marks the copy is never lost.

```json
{"format":1,"conflictId":"…","kind":"bothModified","base":{"path":"Plan.md","hash":"…"},"sides":[{"op":"modified","path":"Plan.md","hash":"…"},{"op":"modified","path":"Plan.md","hash":"…"}],"placed":{"path":"Plan.md","hash":"…"},"copy":{"path":"Plan (conflict 3fa1c2…).md","hash":"…"}}
```

- **Only facts every device derives alike:** no device name, user name, clock, or local label. Keys in a fixed order, no whitespace, LF, a final newline. Two devices that detect the same conflict write the same bytes, and Git merges the two additions as identical (slice 5, both candidates).
- `copy` is `null` for `deleteVsEdit`, and `base` is `null` without a common base.

**Objects** (`objects/<sha256>`). Each holds the exact bytes of one note version, named by the SHA-256 of those bytes, with no extension. Other editors therefore never take it for a note, and identical content is stored once, whichever conflicts refer to it.
- **At detection, Plumo stores the base (when there is one) and both divergent versions** (owner, 2026-11-22). They are reachable on every synced device from the vault's own data. The record refers only to bytes the vault holds, so recovery never depends on the backend's history (ADR-006), even after the user edits a conflicted file.
- **Deduplicated:** identical content is one object, across versions and conflicts. For `deleteVsEdit` the deleted side has no object.
- **Retained after resolution, with no automatic garbage collection** (owner, 2026-11-22). Nothing counts references in order to delete objects.
- **At resolution,** the current bytes of every file the resolution removes or overwrites are stored, if not already there, because the user may have edited them since detection.
- **Every read checks the hash against the name.** A mismatch is reported as damaged recovery data, and the version is then looked up in sync history.
- Two devices store the same bytes under the same name, so their additions merge as identical.

**Resolution events** (`resolutions/<conflictId>-<eventId16>.json`). Each is a separate, immutable event, written by the device where the user resolved, and committed with the resolution's file changes (owner, 2026-11-22).

```json
{"format":1,"conflictId":"…","choice":"keepVersion","kept":[{"path":"Plan.md","hash":"…"}],"removed":[{"path":"Plan (conflict 3fa1c2…).md","hash":"…"}],"resolvedAt":"2026-11-22T14:03:00Z"}
```

- `choice` is one of section 7's choices.
- `kept` lists the files and versions the resolution left in place.
- `removed` lists what it deleted or overwrote; each one is in `objects/`.
- **The name** is the conflict ID plus the first 16 hex of the SHA-256 of the event's bytes. Two devices that resolve the same conflict therefore add two differently named events, never a file conflict, and both are kept.
- **`resolvedAt`** is the resolving device's clock in UTC, ISO 8601, written once and never changed (owner, 2026-11-22).
  - **Used only to choose which events the 90-day "Recently resolved conflicts" list shows** (section 8).
  - **Never used** for conflict identity, event names, ordering, merging, choosing a winner, or deleting data. Records and objects carry no time.
  - **Clock skew:** devices' clocks can be wrong or change. A resolution can appear in the list late or briefly; it can also drop out early, or be dated in the future. A time in the future is shown as written, flagged "date uncertain", and kept in the list until it is 90 days old by this device's clock. Because nothing else depends on the time, skew changes only the list, never what is kept. Every event stays reachable under "All resolved conflicts".
- **Paths stay short:** `resolutions/` names are 86 characters, records 69, objects 64. This keeps Windows path lengths within reach for vaults in ordinary locations.

**Format versions:**
- unknown fields are preserved;
- a record or event with a higher `format` than the app knows still marks its files;
- the app does not resolve such a conflict until it is updated.

**Why sidecar files, and not front matter or the name alone:**
- a copy stays byte for byte the other version;
- front matter (D-07) is undecided and would change content;
- anyone can type a name. The name is for people and other editors; the record is what Plumo trusts (slice 3).

### 5. State and marking

- **Unresolved:** a record exists and no resolution event names its conflict ID.
- **Resolved:** at least one event exists. Several events (two devices resolving independently) are all shown.
- **While unresolved:**
  - the file at the record's `placed` path is the conflicted note, badged "in conflict";
  - for `deleteVsEdit`, it is the surviving edit of a deleted note;
  - the file at `copy.path` is the conflict copy.
- **A file at a recorded `copy.path` is a conflict copy for as long as the record exists, resolved or not.** Normally a resolution removes or renames it. If it is still there after a resolution (edited on a device that had not yet received the resolution, which syncs as a new conflict, section 7), it remains excluded from links. The user keeps it under a new name, or discards it into the objects.
- **A copy stays a copy when the user edits it,** for example to build a merged text. Identity is by path; the recorded hash describes the version as detected.
- **Outside an apply step, a file with no record naming its path is an ordinary note,** whatever its name.

### 6. Visible together, and excluded

**Write order, on the device that detects the conflict and on every device that receives it:** objects, then the record, then the copy, then the placed version, then (on resolution) the event with its file changes.
- On the detecting device, these are written inside Plumo's exclusive storage step, journaled by the sync record (slice 7). On a receiving device, the apply step orders `.plumo/conflicts/` paths before every other path.
- The commit always holds them together: a record with its objects and copy; an event with its file changes and objects. Slice 3's follow-up showed that a copy and its record travel together.
- **During an apply,** a file whose name matches the copy pattern but whose record is not yet written is not reported to the index or the tree until the step ends.
- **After a crash,** recovery completes or rolls back the step before the vault is shown (section 9).
- **The index reads records and events first,** on a rebuild as on a change. It is derived data (ADR-012), so a rebuild gives the same marking.

**Exclusions:**

| | Conflicted note (placed version, or surviving edit) | Conflict copy | `.plumo/conflicts/` |
|---|---|---|---|
| Tree, tabs, title bar | Shown, badged "in conflict" while unresolved | Shown beside its note, badged, with its relation ("other version of Plan") | Hidden (dot folder) |
| Wiki-link resolution (ADR-011, section 4) | A candidate, as before | **Never a candidate:** no link resolves to a copy, so a copy never makes a link ambiguous | Never |
| `[[` suggestions, quick open | Offered | Not offered. Reachable from the note's conflict banner and the conflicts list | Never |
| Backlinks (ADR-011, section 7) | Counted | **Links inside a copy are not counted** as backlinks of the notes they point to | Never |
| Rename and move link updates (ADR-011, section 8; ADR-013) | As any note | Neither rewritten nor counted | Never |
| Full-text search | Found | Found, marked, grouped after ordinary results | Not indexed |
| Relocation offers | Counted from current files | Not counted | Never |

Slice 5 validated the link and backlink exclusions with Plumo's `NoteLinkResolver` and wiki-link locator. Without the exclusion, the copy resolved and counted as a backlink.

**Renames and moves are blocked until resolution** (owner, 2026-11-22):
- while a conflict is unresolved, renaming or moving its placed file or its copy, or a folder that contains either, is refused with "Resolve the conflict first";
- records are immutable and name the paths;
- deleting either file in Plumo is offered only as a resolution (section 7);
- if another program deletes or moves a recorded file, the conflict shows "a file of this conflict is missing", its versions are in `objects/`, and the user resolves from there.

### 7. Resolution

Resolution is always the user's explicit action. It runs as one exclusive storage step under a journal (the sync record's pattern):
1. store the objects of what it removes or overwrites;
2. write the event;
3. write, delete, or rename the files;
4. commit all of it together;
5. sync it like any change.

Other devices receive it as ordinary one-sided changes. The identity record stays.

| Case | Choices (`choice`) |
|---|---|
| `bothModified`, `addVsAdd`, `noBase` | **Keep either version** ("this device's" and "the other device's" where this device detected the conflict, otherwise "Version 1" and "Version 2"): written to the note's path, copy removed (`keepVersion`; `kept` holds its hash). **Edit a merged result**: written to the note's path, copy removed (`merged`). **Keep both as separate notes**: the user names the copy, which becomes an ordinary note (`keepBoth`) |
| `deleteVsEdit` | **Keep the edit**: the note stays, as an ordinary note (`keepEdit`). **Accept the deletion**: the note is deleted; its version stays in `objects/` (`acceptDelete`) |
| `renameVsEdit` | Keep the edited version at the old name, or the renamed version at the new name (`keepVersion`); keep both (`keepBoth`); or a merged result at either name (`merged`) |
| `renameVsRename` | Keep either name with its content (`keepVersion`), or keep both (`keepBoth`) |

- **Choices are written without origin.** "This device's" and "the other device's" are labels on the device where the user chooses. The event names the kept version only by its hash and path, so it reads the same on every device.
- **The placed file is never preselected.**
- **Links are never rewritten by a resolution.** A choice that changes a note's path (keeping a rename) is a relocation, and ADR-011, section 8 offers Update links as usual.
- **Two devices resolving the same conflict:**
  - the same way: identical file changes merge cleanly, and both events are kept;
  - differently, or one resolving while the other edits a conflicted file: the files diverge, and the next sync records a new conflict, with its own ID and record. The old conflict shows both events. Nothing is lost, because every version is a file or an object.
- **Several conflicts:** each has its own record and is resolved on its own. The list is derived from records and events in the vault, so it survives a restart and is the same on every synced device.

### 8. Recovery and retention

- **While unresolved:**
  - both divergent versions are files in the vault on every device that has synced, readable from the app and from other editors;
  - the base and both detected versions are also objects;
  - so the user reaches every version from the vault's own data, never only from Git history and never only from one device's app support (M5 plan, recovery guarantee).
- **After resolution:** every version not kept is an object, referenced by the event.
  - **"Recently resolved conflicts"** shows every event whose `resolvedAt` is within the last **90 days** by this device's clock (owner, 2026-11-22; skew in section 4). For each, it shows and can restore the base, both detected versions, and anything the resolution removed.
  - **Restoring** writes the chosen bytes as a new note, or over the current one after confirmation, as an ordinary change.
  - Older resolutions are not shown in that list but remain under "All resolved conflicts".
- **Recovery data does not expire** (owner, 2026-11-22). Records, events, and objects are never removed automatically, by age, by size, or on resolution.
  - The space they take is shown in the vault's sync settings.
  - Removing them is only ever an explicit user action, with a preview and a confirmation. Whether and how it is offered is for M8, with the trash. No such action exists in M6.
  - Turning sync off or removing a vault leaves them in the vault (ADR-015).
- **Availability:**
  - a device sees a conflict's versions after its next successful sync, not before;
  - an offline device keeps its own version unchanged until then;
  - Plumo never says that a copy exists everywhere.

### 9. Crash safety

- **Creation and resolution are both journaled:** as sync-record steps (slice 7), or as an equivalent resolution journal in the sync area of the app data root (ADR-016). The journal holds the original and planned bytes of every touched path, objects, record, and event included, before anything changes.
- **Recovery,** as in slice 7:
  - it classifies each touched path as original, planned, or changed by another program;
  - it then rolls forward, or rolls back sync's own writes and blocks;
  - a re-run finds the step done or finishes it;
  - it never leaves a copy without its record, a record without its objects, or an event without its file changes;
  - it never creates a second copy, record, or object, because all three are deterministic;
  - a re-run of a resolution that already wrote its event reuses it, never a second one: the journal holds the event's bytes.
- The write order (section 6) covers a crash between files during a receiving device's apply.

### 10. Cross-device and identity cases

- **Two devices, one conflict:** the same ID, copy path, record, and objects, so one logical copy (slice 5).
- **Copies of copies:** a later conflict on a copy or a conflicted note is a new conflict, with its own record, handled by the same rules. Not prototyped.
- **Moving or relinking a vault** (same vault ID, ADR-015, section 3a): all conflict data stays valid.
- **Copying a vault as a new vault** (a new vault ID, section 3a):
  - the copy keeps its records, events, and objects unchanged, and its open conflicts stay open there;
  - IDs are names and are never re-derived, so an old ID that hashes the old vault ID stays correct;
  - new conflicts in the copy hash its new vault ID;
  - the two vaults no longer share history, so their conflicts never interact.
- **Two folders with one vault ID:** nothing syncs until the user chooses (ADR-015, section 3a). Each folder carries its conflict data unchanged.
- **A fork, or a second remote of the same vault:** the same vault ID, handled as a duplicate identity (ADR-015, section 3a). Its conflict data behaves as for a copy once it is made independent.
- **Reconnecting without history** (ADR-015, section 4): conflicts are `noBase`, with `base: null` and no base object.

## Consequences

- **More files during a conflict:** a vault can hold extra Markdown files while a conflict is open. Other editors see them by name; Plumo shows and excludes them by record.
- **A growing `.plumo/conflicts/`:** it grows with every conflict and never shrinks by itself. Notes are small text, so this is expected to stay small, but its size is shown, and cleanup is an explicit M8 question.
- **A device may see its own edit at the copy path.** Where it detected the conflict, the UI says "this device's version" plainly, wherever that version sits; elsewhere the labels are neutral (section 2).
- **Renames of conflicted files wait** for resolution.
- **One new input everywhere:** the index, the link resolver, the tree, quick open, and the link updater all gain the set of recorded copies.
- **Recovery is backend-independent:** it needs no Git history, so a non-Git backend gets it for free (ADR-006).
- **`.plumo/` holds more than small metadata:** content snapshots and dated events. That amends ADR-015, section 6 and ADR-007.

## Alternatives considered

- **Deleting the record on resolution** (the first draft): the identity marking a copy would be lost exactly when a late edit of the copy, or a second device, still needs it. Rejected by the owner (2026-11-22).
- **Resolution written into the record:** the record would no longer be immutable, and two devices resolving would conflict on it.
- **The base only in Git history** (the first draft): rejected by the owner (2026-11-22). The base is a synchronized object.
- **"This device's version stays":** each device would write a different copy, and the copies would then conflict (slice 5).
- **Both versions as copies, with the note left at the base:** a third state the user never wrote. For `addVsAdd` and `noBase` there is no base at all, and links would open old content.
- **Conflict markers in the note:** rejected by doc 16.
- **Copies in a dedicated folder:** a visible folder separates them from their context; a hidden one hides them from the user and the index.
- **Identity in front matter, or in the name only:** see section 4.
- **Device-local conflict state:** fails the portable-identity requirement.

## Validation

**Prototyped in M5,** on two independent device repositories with command-line Git as the oracle, for both candidates:
- every slice-5 case, with symmetric IDs;
- one logical copy from two devices;
- a third device recognizing it by record;
- the link and backlink exclusions with Plumo's resolver;
- the record-before-copy write order;
- the crash and real-kill recovery of the apply step (slices 7 and 8).

**Not validated in M5, required as M6 tests before release:**
- objects and resolution events, and keeping records after resolution;
- copies for `deleteVsEdit`, `renameVsEdit`, `renameVsRename`, `addVsAdd`, and `noBase`;
- SHA-256-of-bytes IDs, in place of the prototype's Git blob IDs;
- kills during creation and during each resolution;
- every resolution choice;
- two devices resolving differently;
- "Recently resolved conflicts" and restore;
- copies of copies;
- name truncation, and taken copy paths;
- the blocked-rename rule;
- receiving devices in separate processes;
- more than two devices diverging at once;
- path lengths on Windows.

## Owner's decisions (2026-11-22, on the first draft)

- **The base** is preserved as a synchronized, content-addressed snapshot under `.plumo/conflicts/objects/` (sections 4 and 8).
- **Copies are named** deterministically beside the original, with a short conflict-ID suffix (section 3).
- **Rename and move of unresolved conflicting files are blocked** until resolution (section 6).
- **Recently resolved conflicts are shown for 90 days;** the underlying recovery data does not expire (section 8).
- **The immutable identity record is kept** on resolution, and resolution is a separate immutable event (sections 4 and 5).

## Owner's decisions (2026-11-22, on the revision)

- **Every version is an object:** the base (when there is one) and both divergent versions are stored as immutable SHA-256 content-addressed objects, deduplicated, retained after resolution, with no automatic garbage collection yet (section 4).
- **Resolution events carry a UTC timestamp**, used only for the 90-day list. It is never used for conflict identity, winner selection, or deleting data, and possible clock skew is documented (section 4).
- **This ADR is accepted.** Implementation is deferred to M6, with the tests listed under "Validation".
