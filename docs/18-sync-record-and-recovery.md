# 18 — Sync Record and Recovery (design for M6)

- Status: design for M6, from M5 slice 9 (2026-11-22). Nothing in Plumo implements it yet.
- **Evidence:** the spike's `spikes/git_backend/lib/sync_recovery.dart` and `lib/plumo_sync_hooks.dart`; slices 6–8 of `docs/spikes/M5-git-backend.md`. Simulated crashes were tested at 12 points per candidate, and real process kills at 5 cases per candidate.
- **Decisions it builds on (unchanged):**
  - ADR-006: merge engine, no merge without a base;
  - ADR-013: the journal pattern;
  - ADR-014: git2dart behind Plumo's ports, one worker isolate per repository;
  - ADR-015: layout 2a, the identity check, the mass-deletion guard, the Git directory as durable state;
  - ADR-016: the data root's sync area;
  - ADR-018: conflict data.
- **Requirements it meets:** `docs/16-conflict-resolution.md`, the canonical conflict specification.

## Purpose

A sync step changes three things that cannot be updated atomically together:
- note files in the vault;
- the provider's history (with Git: objects, the index, the vault branch);
- Plumo's own derived state (index, relocation offers).

The process can be killed between any two writes. The **sync record** makes the step recoverable:
- it is written before anything changes, and holds every byte needed to finish the step or to undo exactly its own writes;
- on the next start, recovery reads it and either completes the step or rolls back sync's own writes and stops, keeping both versions.

Nothing is reported as synced or resolved before it is durable.

## Scope

- **Sync steps:** integrating remote changes into the vault, with merges, conflict copies, and the conflict data of ADR-018.
- **Conflict resolutions** (ADR-018, section 7): the same record type with no remote side.
- **Not in the record:**
  - committing the device's own local changes before a sync (a single atomic history update in the provider);
  - pushing (section 6);
  - relinking and duplicate-identity choices (ADR-015, single atomic binding writes).

## Provider-independent model

The record and its runner never use Git terms. They reach the provider only through a port. The spike's `SyncRepository` is its Git form.

| Port operation | Meaning | Git implementation (ADR-014) |
|---|---|---|
| `revisionOf(target)` | The current revision of the vault's sync target, as an opaque ID | Resolve `refs/heads/vaults/<vaultId>` |
| `prepareResult(paths, parents, anchor)` | Record exactly the bytes now on disk at `paths` as a new revision with these parents, kept reachable under `anchor` until the step ends | Stage `paths` from disk; write the tree; create the commit with `refs/plumo/sync/<id>` as its update ref; drop a stale anchor first |
| `advance(target, expected, next)` | Move the target to `next` only if it is still at `expected` | `git_reference_create_matching` |
| `discardPrepared(paths, revision)` | Forget any prepared state for `paths`, back to `revision` (never by re-reading the disk) | Reset index entries to the start commit |
| `dropAnchor(anchor)` | Release the anchor | Delete `refs/plumo/sync/<id>` |
| `publish(target)` | Send the target to the remote, without force; a refusal is a result, not an error | Push `vaults/<vaultId>`, checking the push-update-reference result |

**Alongside the port:**
- the `HistoryReader` of slice 5 supplies base, local, and remote versions with renames;
- `SyncHooks` connect Plumo's state: link-update journals (ADR-013), relocation offers (ADR-011, section 8), and the index.

**A provider without history** (WebDAV, a custom API) implements the same port with its own conditional publish and a retained base (`docs/16-conflict-resolution.md`, "Backend independence"). The record does not change.

## The record

**Location:** the sync area of the app data root (ADR-016; app support on Android), one folder per binding, `<sync>/<bindingId>.record/`:
- `record.json`: the record;
- `versions/<sha256>`: the bytes of every original and planned version, each written and flushed before the record that names it;
- `last-report.json`: the last completed step's report (section 7).

**Every file is written atomically** with Plumo's `writeFileAtomically`. It never lives in the vault; ADR-018's synchronized conflict data is part of the planned vault content, not of the record.

**Contents:**
- `format`, `kind` (`sync` or `resolution`), and the step's random ID;
- the binding ID and the stable vault ID (ADR-015). Recovery refuses to run against a vault folder whose identity does not match;
- `target`, `start` (the target's revision when the step began), and for `sync` also `remote`, the fetched revision being integrated;
- **touched paths:** for each vault-relative path, the SHA-256 of its original bytes and of its planned bytes, either of which may be absent (does not exist before, or is deleted). A move is a deletion of the old path plus a write of the new one, so every path has a plain before and after;
- `offersBefore`: the relocation offers pending at the start, read from the store without counting (section 7);
- `state`; once created, `result` (the prepared revision); and `blockedPaths`.

**Conflict data in the plan.** ADR-018's files are ordinary touched paths, planned like any note:
- objects under `.plumo/conflicts/objects/`;
- identity records `.plumo/conflicts/<conflictId>.json`;
- resolution events under `.plumo/conflicts/resolutions/`;
- conflict copies and placed versions.

All of them except events are deterministic, so recovery can check them byte for byte like any other path. An object that already exists with the right bytes is original equal to planned, and is skipped. **A resolution event's bytes are fixed when the record is written,** so a re-run reuses the same event, never a new one.

## States

| State | Meaning | Written when |
|---|---|---|
| `prepared` | Record and versions written; no vault file changed yet | before the exclusive step |
| `applying:n` (not stored) | inside Plumo's exclusive storage step, after the n-th write | — |
| `applied` | every planned path written | at the end of the exclusive step |
| `result created` (not stored) | the result revision exists under its anchor; the record does not name it yet | — |
| `committed` | the record names the result revision | after `prepareResult` |
| `advanced` (not stored) | the target moved from `start` to `result` | — |
| `recounted` (not stored) | offers recounted and the report saved | — |
| `done` | record, versions, and anchor removed; the report remains | — |
| `blocked` | rolled back, with another program's change kept; waits for the user | by recovery |

The unstored states are crash points that recovery recognizes from the disk and the provider, so no extra write is needed for them. All 12 points were crash-tested in slice 7, and 5 combinations with real process kills in slice 8, for both candidate libraries.

## The step

1. **Preflight**, before any change. Any failure ends the step with a visible reason:
   - the identity check (ADR-015, section 3);
   - no duplicate identity (section 3a);
   - no existing record (a new sync never starts beside one);
   - no unfinished or unreadable link-update journal (ADR-013), and a successful read of the journal folder;
   - open notes saved.
2. **Local changes:** the device's own changes are recorded as a revision on the target (Git: stage the vault's own paths, commit), outside the record.
3. **Fetch** the remote revision (`HistoryReader` and transport).
4. **Merge input and plan:**
   - slice 5's merge input goes through the merge engine (doc 16), giving one-sided changes, clean merges, and conflicts with their ADR-018 data;
   - **the mass-deletion guard** (ADR-015, section 3): if the plan deletes more than half of the tracked notes, the step stops before the record and asks.
5. **Prepare:** write the versions, then the record (`prepared`).
6. **Apply, in one exclusive storage step** (Plumo's `SerializedVaultStorage` barrier, slice 6):
   - check the journals again;
   - check that every touched path still holds its original bytes. If any does not, nothing is written, the record is removed, and the next sync starts from the new state;
   - write in ADR-018's order: objects, identity records, resolution events, copies, then the other paths, deletions included;
   - every change goes through Plumo's atomic writes and change stream, so the index and open `NoteDocument`s see it;
   - mark `applied`.
7. **Create the result, in a second exclusive step:**
   - check the journals again;
   - check that every touched path holds its planned bytes;
   - `prepareResult` from the bytes on disk, with parents `start` and `remote` (a resolution has `start` only);
   - mark `committed`.
8. **Advance** the target by compare-and-swap from `start` to `result`. If the target moved, the record goes to recovery as inconsistent (rule 3 below) and nothing else changes.
9. **Recount offers and report** (section 7); the report is saved atomically.
10. **Done:** drop the anchor, remove the record and its versions.
11. **Publish** (section 6).

## Recovery

It runs on every start of the vault's sync subsystem before anything else, and on demand. Like every sync operation, it runs on the binding's worker isolate (ADR-014, section 4).

1. **No record:** nothing to do.
2. **An unreadable or inconsistent record or version** (a hash that does not match): report "Interrupted sync could not be recovered automatically". Change nothing, and keep the record for diagnosis. **This is never treated as a crash point to roll forward from:** power loss can leave files at different points (`docs/spikes/M5-git-backend.md`, "Power-loss limitations").
3. **The target is neither at `start` nor at `result`:** someone else moved it. Report it as inconsistent and change nothing.
4. **Committed, and the target is at `result`:** the crash came after the advance. Recount, report, and finish.
5. **An unfinished link-update journal:** wait (`SyncWaiting`) and change nothing until it is finished or undone.
6. **Otherwise,** classify every touched path from disk as **original**, **planned**, or **neither**:
   - **All original or planned: finish.** Apply what is missing (paths already planned are skipped), drop any stale anchor, prepare the result, advance by compare-and-swap, recount, report, done.
   - **Any `neither`** (changed by another program, or by a link update that ran in between): **roll back and block.**
     - Undo sync's own writes only: restore originals where the disk holds the planned bytes, and remove planned files that did not exist before.
     - Leave every `neither` file untouched.
     - `discardPrepared` for every touched path, back to `start`, and drop the anchor.
     - Keep the record as `blocked`, with both versions, as a protected conflict. M6 shows it with the paths and offers to retry (a new plan from the current files, which turns the edited files into ordinary conflicts) or to restore a version from the record.

     A blocked record prevents new syncs of that vault until the user acts.

**Re-runs:**
- recovery run twice finds nothing the second time;
- a crash during recovery is recovered by the next start, and converges to the same end state (slice 7: a second crash during recovery; slice 8: recovery killed with a real process kill).

## Publishing

- A push happens after `done`, never inside the record. It needs no recovery of its own: the binding's `lastPushed` (ADR-015, section 4) shows what is not yet on the remote, and a failed or killed push is simply retried.
- **"Committed locally, not yet synced"** is shown until a push succeeds.
- **A refused push** (the remote moved on) starts a new sync step: fetch, a new merge input from the new remote revision, a new record. Plumo never forces a push.
- **Distinct, visible results** (doc 16; ADR-014, section 6): offline, connection failure, authentication refused, TLS failure, refused because the remote moved, and disk errors.

## Offers, journals, and the report

- **Journals** (ADR-013) are checked before the record, inside the apply step, and inside the result step, so no link update can begin between the check and the writes, and a half-applied update is never committed. A link update rewriting a touched file after the apply is caught as `neither` (slice 7).
- **Relocation offers** (ADR-011, section 8) are recorded at prepare time without counting, and recounted from the current files after the advance. Every offer pending before the step appears in the report as one of:
  - `pending:` with its new counts;
  - `no longer offered, no broken links left`;
  - `new:`.

  Nothing is accepted or dropped silently.
- **An incoming remote rename creates no local offer** (owner, 2026-11-28). Whether it should offer to update local links that still point to the old name is deferred to M8. Sync never rewrites links by itself: it applies remote changes as their exact bytes and the index is updated from the applied files.
- **The report** also lists what the step did: notes added, changed, deleted, merged, and conflicts recorded. It is saved atomically before the record is removed, so a crash after the advance gives the same report. The UI says when an interrupted sync was completed on start.

## Conflict resolution as a record

A resolution (ADR-018, section 7) is a record of `kind: resolution`:
- `start` is the target's revision and there is no `remote`;
- the touched paths are the resolution's files, the objects of what it removes or overwrites, and its event;
- steps 5–10 apply as above, with a single parent; it is then published like any change;
- a crash at any point either finishes the resolution with exactly the recorded event, or rolls it back and blocks.

The identity record is never a touched path of a resolution: it is immutable and stays (ADR-018).

## Concurrency

- **One step at a time per binding,** guaranteed by the worker's serialized queue and the record's existence.
- **Plumo's own edits during a step are never blocked.** They queue behind the exclusive steps and go into the next sync (slice 6).
- **Other programs are not excluded.** Their writes are caught by the checks in steps 6–7 and by recovery's classification. On Windows, a file another program holds open can make a write fail; that fails the step, which then recovers.

## Durability and limits

- **Real process termination is covered** (slice 8). Power loss is best effort:
  - Dart cannot flush a directory after a rename;
  - Windows depends on the drive honoring flushes;
  - after power loss, the record, notes, and provider data can each be at a different point.
- **Hence rule 2 of recovery:** an unreadable or mismatched record or provider object is reported, never guessed.
- **Before release,** Plumo's `writeFileAtomically` is reviewed for directory flushes on Android (M8).

## Tests M6 must carry over or add

- **Carried over from the spike, adapted to Plumo's sync code, on both platforms:**
  - the 12-point crash matrix;
  - the second-crash convergence;
  - the external-edit rollback;
  - the journal and offer tests;
  - the real-kill matrix on the Windows release build.
- **New:**
  - conflict data and resolutions under the record, with a kill at every write, including objects and events (ADR-018, "Validation");
  - mass-deletion guard placement;
  - refused push, then a new step;
  - an unreadable record and a mismatched version;
  - a blocked record's retry and restore;
  - recovery on the worker isolate at start;
  - real kills on Android, where possible.
