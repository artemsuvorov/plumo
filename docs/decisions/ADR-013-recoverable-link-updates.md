# ADR-013: Recoverable link updates

- Status: Accepted (2026-11-21, by the owner), for M4 slice 7; proposed 2026-11-20. Builds on ADR-011, section 8, which requires this ADR before link updates ship. Revised 2026-11-21 at the owner's request: platform-specific durability (section 10) and quarantine of unreadable records (section 7).
- Date: 2026-11-20
- Related: ADR-007 (app storage locations), ADR-011 (wiki links and link updates), ADR-012 (vault index), `docs/05-domain-and-filesystem.md` ("Encoding and line endings", "External changes"), `docs/16-conflict-resolution.md`

## Context

A rename or move can make links in many notes point at the wrong place. ADR-011 offers to rewrite them, but only if a multi-note update is recoverable as a whole (owner, 2026-11-19): per-note atomic writes keep every note complete, yet a crash halfway leaves some notes updated and some not, and nothing remembers which, or what the notes said before.

The owner's requirements for slice 7:
- a preview of the affected notes and links before anything is written;
- the original contents and the intended changes persisted in a journal before any note changes;
- atomic writes per file;
- an interrupted update detected on the next open, with finish and undo offered;
- recovery that can be repeated safely (idempotent), including recovery that is itself interrupted;
- external modifications detected and never overwritten silently;
- failures reported per note;
- every character preserved except the intended link targets;
- deterministic failure-injection tests at every stage. Data safety comes before convenience.

Slice 7 builds the machinery and the recovery UI. Slice 8 decides which links a rename or move affects and calls it.

## Decision

### 1. Terms

- A **link update** is one user-confirmed operation that rewrites link targets in one or more notes of one vault.
- Each changed note has an **entry**: its path, its original bytes, the **edits** (the target ranges to replace and their new text), and the SHA-256 of the original bytes and of the **updated bytes**.
- The **journal** is the durable record of one link update.

### 2. Plan and preview (nothing is written)

1. The caller names the candidate notes and, for each wiki link located in a note, the new target or nothing. Only the target range of a link is ever replaced (ADR-011, section 8.4); the heading, label, brackets, and everything else stay.
2. For each candidate note the planner reads its bytes, decodes them as the editor would (`decodeNote`), locates the links with the agreement check (`locateWikiLinksChecked`), and builds the edits. The updated bytes are `encodeNote(text with the edits applied, the same format)`, so the byte-order mark, line endings, trailing whitespace, and every other byte stay as they were. A note whose new text equals its old text has no entry.
3. A note is **excluded**, with its reason, when it is not valid UTF-8, when the parser and the locator disagree (ADR-011, section 3), or when it cannot be read. Excluded notes are never written.
4. The **preview** lists every entry with each link before and after, and every excluded note with its reason. Nothing is written until the user confirms.

The plan is pure: given the same bytes and the same choices it produces the same edits and the same hashes on every platform.

### 3. The journal

- **Where:** `link_updates/<vault id>/<update id>.json` under app support storage (ADR-007), never inside a vault, so it is never synced or indexed and never looks like a note.
- **What:** a format version, the update id, the vault id, when it was made, a short description (such as "Rename Plan to Roadmap"), its **status**, and the entries. An entry stores the path in its stored form (ADR-011, section 1a), the original bytes (base64, so they are exact), the original hash, the edits (UTF-16 offsets into the decoded text, the old target, the new target), the updated hash, and, once known, the outcome. A checksum over the rest makes a truncated or damaged journal detectable.
- **How:** every write of a journal is atomic (`writeFileAtomically`: write a temporary file, flush it, close it, then rename it over the journal). The rename happens only after the flush and the close succeeded. Temporary files end in `.plumo-tmp`; one found later is the leftover of a write whose rename never happened, so it is never the only copy of anything, and it is ignored and removed.
- **Durable before the notes:** on Android the folder of the journal is synced (`fsync` on the directory) after it is published, and every folder created for it is synced in its parent. On Windows no directory sync is used (section 10). A failed write, flush, close, rename, or sync throws, and the update stops before any note is written; a new journal whose sync failed is removed again, so it does not show as an interrupted update that changed nothing.
- **Quarantine:** `link_updates/<vault id>/quarantine/` holds records that could not be read and were dismissed (section 7). Files there are never active, never acted on, and never deleted by the app.
- **Status** is advisory: `applying`, `applied`, `undoing`, `undone`. It says what was being done, so an interrupted update can be recognized. What is safe to do to a note is never decided by the status, only by the note's current bytes (section 4).

### 4. The state of a note comes from its bytes

Before acting on an entry, inside one exclusive step of the vault's write queue (`SerializedVaultStorage.barrier`), the note's current bytes are read and compared:

| Current file | State | Finish | Undo |
|---|---|---|---|
| hash = original | not updated | write the updated bytes | nothing to do |
| hash = updated | updated | nothing to do | write the original bytes |
| missing | missing | leave it, report | leave it, report |
| anything else | changed elsewhere | leave it, report | leave it, report |

A note is written only when it holds exactly one of the two contents the journal knows, and only to the other one. Because the decision depends on nothing but the current bytes and the journal, finishing or undoing again after any interruption does exactly what is still left and nothing else: recovery is idempotent. A note changed by anything else (another program, sync, the user in the app) is never overwritten and is reported, and its original bytes stay in the journal.

Before writing the updated bytes, they are derived again from the original bytes and the edits and must hash to the recorded updated hash; otherwise the entry is treated as damaged and not written.

### 5. Applying an update

1. **Open notes.** Every affected note open in the app is saved first. A note that cannot be saved, has unsaved edits after saving, or waits for a Keep mine or Load from disk choice is excluded and reported.
2. **Check against the preview.** Each entry's file must still hash to the original hash the preview was built from; otherwise it is excluded ("changed since the preview").
3. **Journal first.** The journal is written with status `applying` and made durable as section 3 says. If any part of that fails (disk full, permission, a failed flush or directory sync), the update stops before any note changes and says so. Finish and undo likewise write their status first and stop before any note when that fails.
4. **Notes, one at a time,** in path order, each in its own exclusive step: check the state (section 4) and write the updated bytes atomically. A failed write is recorded for that note and the update continues with the next. Writes of other notes, such as autosave, can run between two entries; the exclusive step makes each check-and-write indivisible for this app.
5. After each written note, an open document of it compares itself with the file (`NoteDocument.checkDisk`): with no unsaved edits it shows the new text, otherwise it asks Keep mine or Load from disk. Nothing in the editor is lost silently.
6. **Report.** The journal is rewritten with status `applied` and each entry's outcome, and the result is shown per note: updated, already updated, changed since the preview, missing, could not be written (with the reason), or excluded at planning (with the reason).
7. The journal is **kept** until the user dismisses the update, so it can be undone until then. Dismissing deletes it.

There is no automatic rollback across notes after a partial failure (ADR-011, section 8.5): every note is complete, links that were not updated stay visible as unresolved or ambiguous, and the user can undo.

### 6. Undo

Undo rewrites the journal with status `undoing`, then restores each entry as section 4 says, one note at a time, then rewrites it with status `undone` and the outcomes, and reports per note. A note edited since the update is left alone. Undo is offered for an applied update until it is dismissed, and for an interrupted one.

### 7. Interrupted updates and recovery

When a vault opens, its journals are read.

- A journal with status `applying` or `undoing` was **interrupted**. The app shows a non-modal notice; its review lists each note with its current state (section 4) and offers **Finish**, **Undo**, and **Keep notes as they are**. Finish and Undo work as above and may themselves be interrupted; the next open offers the same choices again.
- A journal with status `applied` that was not dismissed offers **Undo** and **Dismiss**; one with status `undone` offers **Dismiss**.
- **Keep notes as they are** and **Dismiss** delete the journal and with it the stored original contents, so they ask for confirmation first when any note is not back to its original content.
- A journal that cannot be read, has an unknown format, or fails its checksum is never acted on; the notes are left alone. It is reported and stays **active** until the user dismisses it.
- **Dismissing an unreadable record quarantines it, never deletes it.** The app creates a new file in the quarantine folder named `<id>.<UTC time>.json`, exclusively (never over an existing file; a number is added while the name is taken), writes the record's exact bytes, flushes it, reads it back and compares, and syncs the folder (Android). Only then is the original removed. The user is told where it is kept. If any step fails, an incomplete copy is removed, the original stays where it was, still active, and the failure is shown; a complete copy left by a failed removal is kept as well.
- While a vault has an interrupted update or an unreadable record, a new link update in that vault is refused until the user decides; an unreadable record's state is unknown, so it is treated like an interrupted update. Updates that are applied and not yet dismissed do not block new ones: an older update's undo then finds its notes changed and leaves them alone.

### 8. Other rules

- **One update at a time per vault** in the app; a second request waits for the first to finish.
- **Removing a vault** from the app while it has an active journal, readable or not, is refused with an explanation, because the journal may hold the only copy of the original contents. A record whose quarantine failed is still active and still blocks removal. Quarantined records do not block removal, and removal never deletes them: `link_updates/` is not part of the app data deleted with a vault, nor of the clean-up of data left by removed vaults. They stay under app support (on Android until the app's data is cleared or the app is uninstalled). A vault added again gets a new id, so old records are never mixed with its new updates.
- **Index.** Note writes go through the serialized storage, so the index hears about them like any other write. The journal is not indexed.
- **Sizes.** The journal holds the whole original of every changed note. Link updates touch only notes that link to the renamed note, so this is small in practice; it is not compressed.

### 9. Failure points and what recovery finds

| Interrupted | Notes on disk | Journal | Next open |
|---|---|---|---|
| During planning or preview | unchanged | none | nothing to do |
| While writing the journal | unchanged | none, or a leftover temporary file (ignored and removed) | nothing to do |
| The journal's flush or directory sync fails | unchanged (no note is written) | none (a new journal is removed again), or the earlier version, or the new status of an existing one | nothing to do, or the same choices as before |
| While quarantining an unreadable record | unchanged | the record, still active; perhaps a complete copy in quarantine | the record is offered again |
| After the journal, before or between note writes | some original, some updated, never partial | `applying` | interrupted: Finish, Undo, or Keep |
| During one note's write | that note old or new, never partial (atomic rename) | `applying` | as above |
| After the last note, before `applied` is written | all updated | `applying` | interrupted; Finish finds nothing left |
| During an undo | some updated, some original | `undoing` | interrupted: Finish, Undo, or Keep |
| During recovery itself | as above | `applying` or `undoing` | the same choices again |

### 10. Limits

- **Other programs.** The check and the atomic replace are one step for this app only. Another program writing the same file in the few milliseconds between them can still be overwritten, as with autosave (`docs/05-domain-and-filesystem.md`, "External changes").
- **Durability by platform.** What the journal survives before any note is written:

  | | App crash, kill, termination | Power loss or OS crash |
  |---|---|---|
  | Android | guaranteed | guaranteed as far as the device honors `fsync`: the journal file is flushed (`fsync`) before its rename, and its folder is synced (`fsync` on the directory) after it |
  | Windows | guaranteed | **not guaranteed** |

  Windows: the file is flushed (`FlushFileBuffers`) before its rename, and the rename uses `MoveFileExW` with `MOVEFILE_WRITE_THROUGH`. Microsoft documents that flag's guarantee only for a move done as copy and delete, and documents no user-mode way to make a same-volume rename durable short of flushing the whole volume (which needs administrator rights). Flushing a directory handle works on NTFS in practice but is undocumented, so the app does not rely on it (owner, 2026-11-21). After a power cut on Windows, the journal's rename may be lost while a later note's rename is kept: notes are never partial, but the update may not be recognized as interrupted, and its original contents may be lost. A crash or kill of the app, which is what recovery is for, is covered on both platforms, and so is a full disk.
- **Untested hardware behavior.** Real power cuts are not tested; the guarantee depends on the storage honoring flushes.
- **Renamed notes.** Entries are keyed by path. A note renamed or moved by another program before recovery is reported as missing and left alone.

### 11. Tests required by this decision

- Planning: edits only at target ranges; byte-for-byte preservation with a byte-order mark, CRLF, mixed line endings, trailing whitespace, and non-ASCII text; excluded notes (disagreement, invalid UTF-8); a note without changes has no entry; deterministic plans.
- Journal: round trip; checksum, truncation, unknown format, and corrupt base64 detected and never acted on; temporary files ignored.
- Durability: the data is flushed before the journal is published; a failed flush or directory sync of the journal (new, or a status rewrite) stops an apply, a finish, and an undo before any note is written; every created folder is synced in its parent; on Android the real directory sync succeeds on a folder and reports a missing one; on Windows none is used.
- Quarantine: exact bytes kept, including bytes that are not UTF-8; names already taken are never overwritten; a copy that cannot be made, or made durable, leaves the record active and no incomplete copy; a record that cannot be removed stays active and keeps blocking updates and vault removal; quarantined records survive later dismissals, listings, and vault removal.
- Deterministic failure injection: the update runs with an injected crash at every step in turn (each journal write, each note's check and write, each status change), and a fresh instance then recovers with Finish and with Undo. Recovery is itself crashed at every one of its steps and run again. In every combination the notes end exactly all updated (Finish) or all original (Undo), apart from notes changed externally, which are left untouched, and no note is ever partial.
- External changes before apply, between notes, and before recovery are left alone and reported.
- Per-note write failures, a failed journal write (nothing changes), and a failed status write (the update shows as interrupted and finishing does nothing more).
- Open notes: saved first; unsaved or conflicted notes excluded; documents adopt the new text afterwards.
- On Windows and Android: an interrupted update found after a restart and finished or undone through the UI.

## Reasons

- Deriving each note's state from its bytes, not from bookkeeping written after each note, removes the window in which a note is written but its record is not. The journal is written once before the notes and once after, and recovery cannot act on a stale record.
- Storing exact original bytes, not text, makes undo byte-identical without relying on the decoder and encoder to round-trip.
- Writing only between the two known contents is the conservative rule from `docs/16-conflict-resolution.md`: never discard a version that is not provably ours.
- Keeping the journal outside the vault keeps notes portable and the journal out of sync and search.

## Consequences

- ADR-011, section 8, gains an undo: a link update can be undone until it is dismissed. ADR-011's "no undo for a link update in M4" consequence no longer holds.
- Every link update writes one extra file holding the changed notes' originals until it is dismissed.
- Removing a vault waits until its link updates are dismissed; quarantined records outlive it.
- On Windows the guarantee is scoped to crashes and termination; power loss during an update can lose its record.
- The recovery notice and review are part of the vault-open flow on both platforms.
