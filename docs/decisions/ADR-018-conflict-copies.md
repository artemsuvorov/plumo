# ADR-018: Conflict copies

- Status: **Proposed** (2026-11-22), for the owner's review.
- Date: 2026-11-22
- Implements: "Intended conflict handling" in the M5 plan (`docs/09-milestones.md`), with the owner's decisions of 2026-11-21 and 2026-11-22. When this ADR is accepted, those requirements move into `docs/16-conflict-resolution.md`.
- Related:
  - ADR-006: the merge engine, and no merge without a base;
  - ADR-007, as amended by ADR-015, section 6: the `.plumo/` exception;
  - ADR-011: note identity, link resolution, and backlinks;
  - ADR-012: the index;
  - ADR-013: the journal pattern;
  - ADR-014: the backend;
  - ADR-015: layout 2a, the stable vault ID, duplicate identity;
  - evidence: slices 5–8 of `docs/spikes/M5-git-backend.md`.

## Context

When two devices change one note in ways the merge engine cannot combine, Plumo must keep both versions, let the user keep working, and ask the user to choose. It must never decide by last writer or by which device ran the sync. The owner prefers keeping the other version as a **conflict copy**, an ordinary Markdown file in the vault, rather than only in Git history (2026-11-21). The copy must also:
- carry a portable identity;
- have a deterministic ID that is the same on every device;
- become visible together with its identity;
- stay out of link resolution;
- survive crashes.

Slice 5 prototyped this:
- the ID;
- one copy written identically by two devices;
- a third device recognizing the copy by its record;
- the link and backlink exclusions with Plumo's own resolver.

**The owner's decision on accepting slice 5 (2026-11-22):** the lower-hash rule is a deterministic **placement** mechanism, never a resolution.

## Decision

### 1. When a conflict copy is made

The merge input of slice 5 gives each note a case. A conflict record is made only for cases the merge engine (ADR-006) cannot resolve automatically:

| Case | Conflict when | Files while unresolved |
|---|---|---|
| `bothModified` | the three-way merge finds overlapping changes | the **placed** version at the note's path, the other as a **copy** |
| `addVsAdd` | both added different content at one path (or one renamed onto a path the other added) | placed version at the path, the other as a copy |
| `noBase` (ADR-015, section 4: reconnecting without history) | the two contents differ | placed version at the path, the other as a copy. A file on one side only is not a conflict copy: it is listed for keep or remove, as ADR-015 says |
| `deleteVsEdit` (either direction) | always (owner, 2026-11-21) | the **edited version at its own path** (its renamed path, if the editing side also renamed it), marked as in conflict. No copy, because there is no second content. The deletion is recorded, not applied |
| `renameVsEdit` | the renaming side also changed the content, so the rename is a guess | the edited version at the base path, the renamed version as a copy named after the rename destination. When the renaming side's content equals the base, the rename is certain and the merge engine applies both (edited content at the new path): no conflict |
| `renameVsRename` | always | the version renamed to the destination that sorts first at the destination's path, the other as a copy named after its own destination |

Every clean change in the same sync still applies (doc 16: one conflict never blocks the vault).

### 2. Deterministic placement is not resolution

For every case with two contents, which version sits at the canonical path and which goes into the copy is decided by one rule every device evaluates alike:
- **by content:** the version whose content hash (section 3) sorts first, as lower-case hex, stays at the path;
- **by path,** for `renameVsRename`: the destination whose path sorts first, by UTF-8 bytes, keeps its version;
- `deleteVsEdit` and `renameVsEdit` place by operation, as in section 1, never by device.

**That rule only places the two versions.** It has no meaning beyond "every device writes the same files":
- **The conflict stays unresolved,** listed and marked on both files, until the user chooses. Nothing about the placed version is presented as chosen, newer, or preferred. Both files show the same "in conflict" badge.
- **The UI labels the versions by origin,** "this device's version" and "the other device's version". The labels are computed on each device from its own side of the merge input; they are never written into a file or record.
- **No timeout, no "keep the placed one" default,** and no batch resolve that picks a side without the user choosing it for each conflict or explicitly for a listed group.
- **Both versions stay recoverable** until the user resolves and afterwards (section 8). For `deleteVsEdit`, the edited version stays as a file and the deletion is only recorded.

### 3. Identity

**Vault identity.** The stable vault ID from `.plumo/vault.json` (ADR-015), generated when sync is first enabled. It is never the device-local registry ID.

**Content hash.** SHA-256 of the file's exact bytes: no line-ending, BOM, or Unicode normalization, so CRLF and LF versions differ.
- It is backend-independent. The slice-5 prototype hashed Git blob IDs instead; Plumo uses SHA-256 of bytes, so a non-Git backend computes the same IDs (ADR-006).
- A deleted side has no hash: it is written as `null`.

**Paths.** Vault-relative, as stored (ADR-011, section 1a), never `nameKey`-normalized. Both devices read them from the same committed trees, so they are identical.

**Conflict ID.** SHA-256, as lower-case hex, of a canonical descriptor:

```json
{"v":1,"vault":"<vault ID>","base":[<base path or null>,<base hash or null>],"sides":[[<op>,<result path or null>,<hash or null>],[...]]}
```

- `op` is one of `unchanged`, `added`, `modified`, `deleted`, `renamed`.
- `base` is `[null,null]` when there is no common base: add vs. add, or `noBase`.
- **The two sides are sorted** by their serialized form, so "local" and "remote" never appear and the ID is the same on both devices (owner, 2026-11-21).
- **Rename conflicts carry both result paths:** rename vs. rename has both destinations; rename vs. edit has the base path, the destination, and both resulting contents (owner, 2026-11-22).
- JSON with fixed key order, no whitespace, UTF-8.
- Slice 5 checked, on two independent device repositories and for every case, that both views give the same ID, and that two different conflicts on one note get different IDs.

**Copy name.** `<stem> (conflict <first 12 hex of the ID>)<extension>`, in the same folder as the path it is named after.
- The word "conflict" is fixed and not localized, so devices with different languages write the same name.
- The stem is the source path's file name without its extension.
- When the name would exceed 255 UTF-8 bytes, the stem is cut at a code-point boundary until it fits. The rule is deterministic.
- The name satisfies doc 05's portable name rules. Removing a forbidden trailing dot or space after cutting is part of the rule.
- **A copy sits beside its note, not in a hidden folder:** a dot-named folder would hide it from the tree and the index (slice 3).

**If the copy path is taken** by a file that is not this conflict's copy (a user's note that happens to have that name, or a `nameKey` collision under ADR-011):
- no copy is written;
- the conflict is held unresolved in the sync record, with both versions;
- it is reported as "the conflict copy could not be created".

It is never written under another name, which would differ between devices.

### 4. The record: synchronized, immutable, derived from the conflict alone

Each conflict has one record, `.plumo/conflicts/<conflictId>.json` (ADR-015, section 6), committed with the files:

```json
{"format":1,"conflictId":"…","kind":"bothModified","base":{"path":"Plan.md","hash":"…"},"sides":[{"op":"modified","path":"Plan.md","hash":"…"},{"op":"modified","path":"Plan.md","hash":"…"}],"placed":{"path":"Plan.md","hash":"…"},"copy":{"path":"Plan (conflict 3fa1c2…).md","hash":"…"}}
```

- **Only facts every device derives alike:** no device name, user name, clock, or local label. Keys in fixed order, no whitespace, LF, a final newline. So two devices that detect the same conflict write the same bytes, and Git merges the two additions as identical (slice 5, both candidates).
- `copy` is `null` for `deleteVsEdit`. `base` is `null` without a common base.
- **Immutable:** a record is written once and deleted on resolution, never edited. Edits by two devices can therefore never conflict on a record.
- **Format version:**
  - unknown fields are preserved;
  - a record with a higher `format` than the app knows still marks its files as in conflict (the paths are where every version has them);
  - such a conflict cannot be resolved until the app is updated.
- **Why a sidecar record, and not front matter or the name alone:**
  - the copy stays byte for byte the other version, so it can be compared and restored exactly;
  - front matter (D-07) is undecided and would change content;
  - a name can be typed by anyone, so the name is for people and other editors, and the record is what Plumo trusts (slice 3: a classifier recognizes a copy only by its record).

**What a record marks.** While a record exists:
- the file at `placed.path` is the conflicted note;
- the file at `copy.path` is a conflict copy;
- for `deleteVsEdit`, the file at `placed.path` is the surviving edit of a deleted note.

A copy stays a copy when the user edits it, for example to build a merged text: identity is by path, and the recorded hash describes the version as detected.

### 5. Copy and identity become visible together

- **On the device that detects the conflict:**
  - the sync record of slice 7 lists the record, the copy, and the placed version among its touched paths, with their bytes, before any file changes;
  - the apply step writes the record first, then the copy, then the placed version, inside Plumo's exclusive storage step;
  - the commit contains all three.
- **On a device that receives them:** the apply step orders `.plumo/conflicts/` writes before every other path, so a copy never exists on disk without its record. Both come in one commit (slice 3's follow-up showed they travel together).
- **Held back, never shown as ordinary:**
  - during an apply, a file whose name matches the copy pattern but whose record is not yet written is not reported to the index or the tree until the step ends;
  - after a crash, the sync record's recovery (slice 7) completes or rolls back the step before the vault is shown;
  - **outside an apply,** a file without a record is an ordinary note, whatever its name.
- **The index reads the records first,** on a rebuild as on a change. It is derived data (ADR-012), so a rebuild gives the same copy set.

### 6. Exclusions and marking

| | Conflicted note (placed version, or the surviving edit) | Conflict copy | Record |
|---|---|---|---|
| Tree, tabs, title bar | Shown, with an "in conflict" badge | Shown beside its note, with the same badge and its relation ("other version of Plan") | Hidden (dot folder) |
| Wiki-link resolution (ADR-011, section 4) | A candidate, as before | **Never a candidate:** a link never resolves to a copy, so no link becomes ambiguous through it | — |
| `[[` suggestions, quick open | Offered | Not offered. Reachable from its note's conflict banner and from the conflicts list | — |
| Backlinks (ADR-011, section 7) | Counted | **Links inside a copy are not counted** as backlinks of the notes they point to | — |
| Rename and move link updates (ADR-011, section 8; ADR-013) | As any note | Neither rewritten nor counted | — |
| Full-text search | Found | Found, marked, and grouped after ordinary results, so the other version can always be found | — |
| Relocation offers | Counted from current files | Not counted | — |

Slice 5 validated the link and backlink exclusions with Plumo's `NoteLinkResolver` and wiki-link locator. Without the exclusion, the copy resolved and counted as a backlink.

**While a conflict is unresolved:**
- both files can be read and edited, and edits sync normally;
- renaming or moving either file, or a folder containing one, is refused with "Resolve the conflict first", because records are immutable and name their paths;
- deleting either file in Plumo is offered only as a resolution (section 7).

**A file changed by another program:** if an external tool deletes or moves a recorded file, the conflict shows "a file of this conflict is missing". Its versions remain in sync history (section 8), and the user resolves from there.

### 7. Resolution

Resolution is always the user's explicit action. It runs as one exclusive storage step under a journal (the sync record's pattern):
- the files are written;
- the record is deleted;
- everything goes into one commit, which then syncs like any change.

Other devices receive it as ordinary one-sided changes.

| Case | Choices |
|---|---|
| `bothModified`, `addVsAdd`, `noBase` | **Keep this device's version** or **keep the other device's version** (written to the note's path; the copy is removed); **edit a merged result** (written to the note's path; the copy is removed); **keep both as separate notes** (the user names the copy, which becomes an ordinary note) |
| `deleteVsEdit` | **Keep the edit** (the note stays as an ordinary note); **accept the deletion** (the note is deleted) |
| `renameVsEdit` | Keep the edited version at the old name; keep the renamed version at the new name; keep both; or a merged result at either name |
| `renameVsRename` | Keep either name, with its content; or keep both |

- **Labels are by origin** (section 2). The placed file is never preselected.
- **Links are never rewritten by a resolution.** A choice that changes a note's path (keeping a rename) is a relocation, and ADR-011, section 8 offers Update links as usual.
- **Two devices resolving the same conflict:**
  - **the same way:** identical changes, merged cleanly;
  - **differently, or one resolving while the other edits a conflicted file:** an ordinary new conflict, with its own ID and record. Nothing is lost, because every version is in a file or in history.
- **Several conflicts:** each has its own record and is resolved on its own. The list is derived from the records in the vault, so it survives a restart and is the same on every synced device.

### 8. Recovery guarantee and retention

- **While unresolved:** both divergent versions are files in the vault, synchronized to every device that syncs, readable from the app and from other editors. The base, where there is one, is shown from sync history through the record's base hash. ADR-015, section 4 keeps that history and never prunes it. See open question 1.
- **After resolution:** the version not kept is no longer a file, but it is never irrecoverable:
  - the commit before the resolution still holds it;
  - **"Recently resolved conflicts"** lists resolutions found in sync history (commits that deleted a record under `.plumo/conflicts/`), on every device, since history syncs;
  - for each, it can show and restore either version and the base;
  - restoring writes the chosen bytes as a new note or over the current one, after confirmation, as an ordinary change.
- **Retention:**
  - unresolved conflicts never expire;
  - resolved conflicts stay reachable as long as sync history exists, which Plumo never prunes;
  - the list shows at least the last 90 days of resolutions in M6, and older ones remain in history;
  - once the M8 trash exists, a resolution also moves the discarded version there (decided in M8);
  - removing a vault's Git directory with the user's consent (ADR-015, section 4) is the only way this history leaves a device. The remote keeps it.
- **Availability:**
  - a device sees a conflict's versions after its next successful sync, not before;
  - an offline device keeps its own version unchanged until then;
  - Plumo never says that a copy exists everywhere.

### 9. Crash safety

- **Creation and resolution are both journaled.** They are sync-record steps (slice 7), or an equivalent resolution journal in the sync area of the app data root (ADR-016). Each holds the original and planned bytes of every touched path, the record included, before anything changes.
- **Recovery,** as in slice 7:
  - every touched path is classified as original, planned, or changed by another program;
  - it rolls forward, or rolls back sync's own writes and blocks;
  - a re-run finds the step done or finishes it;
  - it never leaves a copy without its record, or a record without its files;
  - it never creates a second copy, because the bytes and paths are deterministic.
- The record-first write order (section 5) covers a crash between files during a receiving device's apply.

### 10. Cross-device and identity cases

- **Two devices, one conflict:** the same ID, copy path, and record bytes, so one logical copy (slice 5).
- **Copies of copies:** a later conflict on a copy or on a conflicted note is a new conflict with its own ID and record, handled by the same rules. Not prototyped.
- **Moving or relinking a vault** (same vault ID, ADR-015, section 3a): records stay valid.
- **Copying a vault as a new vault** (a new vault ID, section 3a):
  - the copy keeps its records and files as they are, and its open conflicts stay open there;
  - IDs are names, never re-derived, so an old ID hashing the old vault ID is correct;
  - new conflicts in the copy hash its new vault ID;
  - the two vaults no longer share history, so their conflicts never interact.
- **Two folders with one vault ID:** nothing syncs until the user chooses (ADR-015, section 3a). The records travel with each folder unchanged.
- **A fork or second remote of the same vault:** the same vault ID. It counts as a duplicate identity under ADR-015, section 3a, and records behave as for a copy once it is made independent.
- **Reconnecting without history** (ADR-015, section 4): conflicts are `noBase`, with `base: null`.

## Consequences

- A vault can hold extra Markdown files during a conflict. Other editors see them by name, and Plumo shows and excludes them by record.
- **A device may see its own edit at the copy path.** The UI must say "this device's version" plainly, wherever it sits (section 2).
- Renames of conflicted files wait for resolution.
- The index, the link resolver, the tree, quick open, and the link updater all gain one input: the set of recorded copies.
- **The recovery view after resolution depends on sync history.** A non-Git backend must supply history, or keep resolved versions in the sync area (ADR-006).

## Alternatives considered

- **"This device's version stays":** each device would write a different copy, and the copies would then conflict with each other (slice 5).
- **Both versions as copies, with the note left at the base:** a third state the user never wrote. For `addVsAdd` and `noBase` there is no base at all, and every link to the note would open old content.
- **Conflict markers in the note:** rejected by doc 16; they break rendering and other editors.
- **Copies in a dedicated folder:** a visible folder separates the versions from their context; a hidden one hides them from the user and the index.
- **Identity in front matter, or in the name only:** see section 4.
- **Only Git history, no copy:** rejected by the owner (2026-11-21). The other version must be a file on every device.
- **Device-local conflict state:** fails the portable-identity requirement. A receiving device would show an ordinary-looking copy.

## Validation

- **Prototyped in M5, on two independent device repositories with command-line Git as the oracle,** for both candidates:
  - every slice-5 case with symmetric IDs;
  - one logical copy from two devices;
  - a third device recognizing it by record;
  - the link and backlink exclusions with Plumo's resolver;
  - record-before-copy order;
  - the crash and real-kill recovery of the apply step (slices 7 and 8).
- **Not validated in M5, required as M6 tests before release:**
  - copies for `deleteVsEdit`, `renameVsEdit`, `renameVsRename`, `addVsAdd`, and `noBase`;
  - SHA-256-of-bytes IDs, which replace the prototype's Git blob IDs;
  - kills during copy creation and during each resolution;
  - every resolution choice;
  - "Recently resolved conflicts" and restore;
  - copies of copies;
  - name truncation and taken copy paths;
  - receiving devices running in separate processes;
  - the refused-rename rule;
  - more than two devices diverging at once.

## Open questions for the owner

1. **The base and "never only in Git history".** The M5 plan's guarantee says that while a conflict is unresolved, every version, the base included, exists in a form the user can reach on every device, "never only in Git history". This ADR keeps the two divergent versions as files and shows the base from sync history, which every synced device has and Plumo never prunes. The alternative is to also commit the base's bytes as `.plumo/conflicts/<conflictId>.base` until resolution. That widens ADR-015's narrow exception from small metadata to note contents. Which do you want?
2. Accept the copy name `<stem> (conflict <12 hex>)<ext>`, beside the note, with the fixed English word?
3. Accept refusing renames and moves of conflicted files until resolution?
4. Is a 90-day "Recently resolved conflicts" list enough for M6, with older resolutions in history until the M8 trash?
