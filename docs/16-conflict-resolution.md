# 16 — Conflict Detection, Automatic Merging, and Recovery

**This document is the canonical specification of conflict handling** (since M5 slice 9, 2026-11-22). The user-facing requirements approved for M5 moved here from `docs/09-milestones.md` with the owner's decisions, in "User-facing conflict handling" below.

The decisions behind it are recorded in:
- ADR-006 (merge engine);
- ADR-014 (backend);
- ADR-015 (layout and identity);
- ADR-018 (conflict copies, accepted 2026-11-22).

They and this document must agree. A change to a decision goes through its ADR first. The sync step that carries a conflict safely through a crash is designed in `docs/18-sync-record-and-recovery.md`.

## Purpose

Conflict handling is a first-class application capability, not merely a Git UI or an error dialog. The product goal is to make conflicts uncommon and minimally disruptive while never silently discarding user content.

The desired experience is:

1. Merge changes automatically when the application can prove the result is safe.
2. Preserve and explain ambiguous changes without exposing raw Git terminology.
3. Ask the user only when an automatic decision could lose or distort information.
4. Make every resolution recoverable.

This document describes synchronization of saved files across devices. It does not introduce real-time multi-user collaboration.

## Core distinction: transport/history vs. merge semantics

Git is useful for transporting file changes and preserving revision history. It does not understand the meaning of a Markdown note. Its normal text merge handles non-overlapping changes, but overlapping changes need resolution. Two independently appended lines at the same end-of-file insertion point can therefore conflict even when a human would be happy to keep both.

Git also has a built-in `union` merge driver that keeps lines from both sides, but Git's documentation warns that the resulting line order can be random. Do not use it as the product's general conflict-resolution policy.

References:
- https://git-scm.com/docs/git-merge
- https://git-scm.com/docs/git-merge-file
- https://git-scm.com/docs/gitattributes#_built-in_merge_drivers

The application should own user-facing merge policy. Git may perform the first-pass merge and expose conflict stages, but the app-level merge engine must not be conceptually tied to Git.

## Terminology

- **Base version:** the last common version from which local and remote changes diverged.
- **Local version:** the version currently stored on this device.
- **Remote version:** the version currently available from the synchronization backend.
- **Merge:** combining compatible changes from local and remote into one new version.
- **Conflict:** a change combination for which the application cannot safely choose a single result.
- **Local and remote** are relative to the device looking at them: this device's version is the other device's remote. Nothing synchronized is ever named or ordered by them (ADR-018).
- **Conflict data** (ADR-018), synchronized in the vault under `.plumo/conflicts/`:
  - **identity record:** one per conflict, immutable, kept after resolution;
  - **conflict objects:** immutable SHA-256 content-addressed snapshots of the base (when present) and both divergent versions, plus anything a resolution removes;
  - **resolution events:** immutable, one per resolution on a device.
- **Placed version / conflict copy:** where the two versions sit while a conflict is unresolved. A deterministic rule decides which version sits at the note's path and which in the copy. That placement is never a resolution.
- **Sync record:** the device-local journal that makes a sync step or a resolution recoverable (doc 18). It is not synchronized.
- **Sync target:** the provider-side history a vault syncs with. With Git (ADR-015), the vault's own repository and its branch `vaults/<vaultId>`; there is one repository per vault, not a shared workspace.

## Desired merge policy

Use conservative tiers. The order matters: preserve user data first, optimize convenience second.

### Tier 0 — No divergence

If local and remote are identical, do nothing. Repeated synchronization must be idempotent.

### Tier 1 — One-sided change

If only local or only remote changed relative to the base, use the changed version. Do not create an unnecessary conflict.

### Tier 2 — Disjoint changes

If both sides changed the same file but modified independent regions, automatically merge them. This is the normal three-way text-merge case.

The M6 rules (owner, 2026-11-28):
- **A pure-Dart, line-based diff3** in the merge engine, with no Git or package dependency. `git merge-file` is a reference for tests, not a compatibility requirement; where they differ, this document decides, and the test says so.
- **Exact bytes.** Lines end after each LF and keep their terminators (CRLF, LF, or none at the end of the file); a byte-order mark belongs to the first line. Nothing is normalized before or after the merge.
- **Independent regions.** Two change hunks conflict when they overlap, or when they touch directly with no unchanged base line between them. Hunks separated by at least one unchanged base line merge.

### Tier 3 — Identical changes

If both sides made the same change, retain one copy of that change rather than treating it as a conflict. Tests must distinguish identical changes from two independent additions that merely happen to contain the same text where possible.

### Tier 4 — Safe concurrent append

The application should eventually support the important case where both devices append content to the end of the same Markdown note.

Example:

Base:

```markdown
# Ideas

Existing content.
```

Local:

```markdown
# Ideas

Existing content.
Windows addition.
```

Remote:

```markdown
# Ideas

Existing content.
Android addition.
```

Desired merged result:

```markdown
# Ideas

Existing content.
Windows addition.
Android addition.
```

This can be done conservatively without turning the whole editor into a CRDT:

1. Compare local and remote to their common base.
2. Confirm that both versions preserve the base byte-for-byte as an unchanged prefix.
3. Extract the appended suffix from each side.
4. Confirm that both suffixes are valid UTF-8 text and can be joined without changing the existing base content or producing malformed line boundaries.
5. Concatenate both suffixes according to a deterministic ordering policy.
6. Record that the merge was performed by the `concurrent-append` rule and retain the original inputs in recoverable metadata until the merged version is safely persisted.

If any precondition fails, do not guess. Fall back to a normal merge or present a conflict.

#### Ordering policy for concurrent appends

There is no objectively correct chronological order when devices have been offline and append concurrently. Commit timestamps are useful hints, but device clocks may be wrong, timestamps may tie, and Git commit timestamps are not a trusted global clock.

Recommended initial policy:

- Use a stable, deterministic ordering key so every device computes the same result from the same inputs.
- For Git, use commit committer timestamp as a best-effort primary ordering hint and commit object ID as a deterministic tie-breaker.
- For a future server-backed protocol, prefer a server-assigned monotonic revision/sequence when available.
- Never describe this as guaranteed real-world chronological ordering.
- Do not order by the local/remote role (`ours` before `theirs`), because the result could then differ depending on which device performs the merge.

The exact ordering policy is an open product decision. Keep it behind a small `AppendOrderingPolicy` so it can be changed and tested independently.

Do not attempt the append rule when:
- either side modified or removed any bytes in the base prefix;
- the file has incompatible encoding or line-ending transformations;
- the append boundary is ambiguous;
- one side renamed/deleted the file;
- metadata/front matter was modified in a way the rule does not understand;
- the app cannot establish a trustworthy common base.

A repeated identical line may represent either the same intended action or two intentional repeated entries. Do not silently deduplicate independent append operations unless the system can prove they represent the same operation/revision. Preserving both is safer than silently losing a user's entry, even if it occasionally requires cleanup.

### Tier 5 — Ambiguous overlapping changes

Examples:
- Both devices rewrite the same paragraph differently.
- One device deletes a paragraph while another edits it.
- Both change the same YAML/front matter field to different values.
- A note is renamed on one side and deleted on the other, or renamed and edited when the rename is uncertain (the renaming side changed the content too). A rename that left the content as in the base is certain: the edit applies at the new name.
- A binary attachment changes on both sides.

These require a visible conflict. Do not silently choose local, remote, newest timestamp, or whichever side Git calls `ours`.

#### Front matter

Proposed in ADR-019, section 11 (2026-11-22, under review). Front matter merges as text under the tiers above; there is no field-level YAML merge. It is never parsed and re-serialized to produce a merge result: its bytes come from the inputs (owner, 2026-11-28). In addition:
- An automatic merge (tiers 2–4) whose result has malformed front matter, or an unclosed block where any input had one (ADR-019, sections 2 and 3), is not accepted. The note becomes a visible conflict, even though the textual merge succeeded. Example: both devices add `status:` on different lines with different values; the lines merge cleanly into a block with a duplicate key.
- A one-sided change (tier 1) is not a merge, and its text is taken as written, malformed or not.
- A concurrent append (tier 4) keeps the base, block included, as an exact prefix on both sides, so it never touches front matter.

The merge engine implements this in M6, with base/local/remote fixtures.

## User-facing conflict handling

Approved by the owner for M5 (2026-11-21), with the decisions of 2026-11-22. The mechanisms are ADR-018's. Throughout:
- **never silently discard either side;**
- never write conflict markers into a note by default;
- never decide by last writer, by timestamp, or by which device started the sync.

### Automatic merges

- One-sided, disjoint, and identical changes are applied without asking.
- The status says that changes from both devices were combined, and can list the notes.
- The inputs stay recoverable until the merged result is durably stored and published (doc 18).

### Unresolved conflicts

- **The note stays readable and editable.** The other version is preserved and reachable on every device that has synced, not only in one device's app support. The note is marked as needing attention, with the reason.
- **Choices:**
  - keep this device's version;
  - keep the other device's version;
  - edit a merged result;
  - keep both as separate notes.
- **The other version is kept as a conflict copy** (owner, 2026-11-21), an ordinary Markdown file beside the note (ADR-018, sections 1–3).

### Cases

| Case | Handling (ADR-018, section 1) |
|---|---|
| Overlapping edits | A conflict: one version at the path, the other as a copy |
| Delete vs. edit (either direction) | **A conflict requiring resolution** (owner, 2026-11-21), never an automatic choice. The edited version stays at its own path, marked as in conflict; the deletion is recorded, not applied. Choices: keep the edit, or accept the deletion (the edited version stays recoverable) |
| Rename vs. edit | Certain rename (renaming side's content equals the base): both apply, the edited content at the new name. Uncertain: a conflict with both contents kept. Sync never rewrites links by itself |
| Rename vs. rename; add vs. add at one path | A conflict; both contents kept |
| No common history (ADR-015, section 4) | Differing files are conflicts. Files on one side only are listed to keep or remove; nothing is deleted or resurrected silently |

### Deterministic placement is not resolution

Which version sits at the note's path and which in the copy is decided by a rule every device evaluates alike (the lower content hash; for rename vs. rename, the destination that sorts first), so that every device writes the same files. It does not choose a winner (owner, 2026-11-22):
- **the conflict stays visibly unresolved,** listed and marked on both files, until the user chooses;
- **versions are labelled by origin only where this device detected the conflict** ("this device's version", "the other device's version"); a device that only received it, or no longer has its detection context, says "Version 1" and "Version 2", ordered by hash (owner, 2026-11-28; ADR-018, section 2). Labels are never stored in synchronized data;
- **nothing is resolved by default,** by timeout, or in a batch the user did not choose;
- **both versions stay recoverable,** before and after resolution, delete vs. edit included.

### Conflict copies

- **Distinguishable:** named `<stem> (conflict <12 hex of the conflict ID>)<extension>` beside the original, with the fixed word "conflict" (owner, 2026-11-22). Marked in the tree, search, and tabs. The name alone never makes a file a copy; its identity record does.
- **Portable, synchronized identity** (owner, 2026-11-21): the identity record travels with the notes, so a device that receives a copy recognizes it and applies the same exclusions without having detected the conflict itself.
- **Deterministic, symmetric conflict ID** (owner, 2026-11-21 and 2026-11-22): a SHA-256 over the stable vault ID, the base path and content hash (or an explicit "none"), and both sides' operations, result paths, and content hashes, sorted so that local and remote never appear. Rename conflicts carry both result paths. Devices that detect the same conflict write the same copy, record, and objects: one logical copy.
- **No link or index ambiguity:**
  - a wiki link never resolves to a copy;
  - copies are not offered by `[[` suggestions or quick open;
  - links inside a copy are not counted as backlinks;
  - link updates after a rename or move neither rewrite nor count a copy;
  - search finds copies, marked and grouped after ordinary results.
- **Portable and synced:** an ordinary Markdown file other editors can open, synced like any note. Creating it never changes the original note's path.
- **Copy and identity become visible together:** objects, then the record, then the copy, then the placed version, on the creating device and on every receiving one. A copy is never shown, listed, linked, suggested, or indexed as an ordinary note before its record is present.
- **Crash-safe creation and resolution:** both go through the sync record (doc 18). A re-run finishes the step or finds it done; it never leaves a copy without its record or a record without its copy, and never creates a second copy.
- **Renames and moves are blocked until resolution** (owner, 2026-11-22), for the conflicted note, its copy, and folders containing either.
- **Offline devices:** a conflict's versions reach a device on its next successful sync, not before. Plumo never claims a copy exists everywhere.

### Recovery guarantee

From the moment a sync detects a conflict, through its resolution, and after it, every version involved stays recoverable from the vault's own synchronized data on every device that synced. That covers this device's version, the other device's, and the base where there is one. It never depends only on Git history, or only on one device's app support.
- **While unresolved:** both versions are files, and the base and both versions are also conflict objects (owner, 2026-11-22).
- **Resolving never irrecoverably discards a version:**
  - the identity record stays;
  - a separate immutable resolution event names what was kept and what was removed;
  - everything removed is a conflict object.
- **Retention** (owner, 2026-11-22):
  - "Recently resolved conflicts" shows resolutions from the last 90 days;
  - recovery data never expires and is never collected automatically;
  - any removal is a future explicit user action (M8, with the trash).
- **Timestamps:** the UTC time in a resolution event only selects what the 90-day list shows. It is never used for identity, winner selection, or deleting data. Device clocks can be skewed (ADR-018, section 4).

### Several conflicts, interruption, and editing during sync

- **Several conflicts in one sync:**
  - each note is independent, and unrelated notes still sync;
  - conflicts are listed together and resolved one at a time;
  - the list is derived from the vault's conflict data, so it survives a restart and is the same on every synced device.
- **Interrupted sync** (process killed, power loss, network drop, failed push):
  - local notes stay intact;
  - the next start finishes or safely rolls back the step from its sync record (doc 18);
  - nothing is shown as synced or resolved before it is durable;
  - a re-run never duplicates merged content;
  - the user is told when an interrupted sync was completed.
- **Editing during sync is never blocked.** Open notes are saved before the sync takes its snapshot; later edits go into the next sync. When sync changes a file under an open note:
  - a note without unsaved edits reloads;
  - a note with unsaved edits goes through the merge, never through the plain keep-mine or load-from-disk choice, which would discard a side.

## Conflict Engine boundaries

The merge engine should be a domain/application service with no dependency on Flutter, Git, GitHub, WebDAV, SQLite, or platform filesystem APIs.

Conceptual input:

```text
MergeInput
  resourceId / relativePath
  baseSnapshot
  localSnapshot
  remoteSnapshot
  localRevisionMetadata
  remoteRevisionMetadata
  contentKind
```

Conceptual output:

```text
MergeResult
  CleanMerge
    mergedContent
    appliedRules[]
    provenance

  NeedsUserResolution
    baseContent
    localContent
    remoteContent
    conflictRegions[]
    reason
```

Use immutable snapshots or content hashes plus a means to retrieve their bytes. Keep the API outcome-oriented; do not expose Git stage numbers or commit internals to the UI.

Suggested internal components, only when justified by implementation:
- `ThreeWayMergeEngine`
- `AppendMergeRule`
- `AppendOrderingPolicy`
- `ConflictClassifier`
- `ConflictRecordRepository`
- `ConflictRecoveryService`

Do not build a generic rule engine before there are multiple real merge rules.

## Backend independence: what a backend must provide

An app-level merge engine can be reused with Git and non-Git backends, but only if the backend/sync layer can provide enough version information.

A safe three-way merge requires:
- the common base content or a reliable reference to it;
- the current local content;
- the current remote content;
- stable remote revision/version metadata for conditional updates and retry safety.

Git can normally identify a merge base through its commit history. A simpler file-sync backend such as WebDAV may expose only the latest file and an ETag; an ETag detects change but does not, by itself, provide the old common-base content needed for a three-way merge.

For a non-Git backend, the application may need a local `SyncBaseStore` that retains the last successfully synchronized snapshot (or a content-addressed reference to it), plus the remote version token. Alternatively, the server can retain revision history and expose a common base. This metadata belongs in app-managed sync state, not inside the user's Markdown body. It must be recoverable or safely invalidatable; do not treat it as canonical note content.

A backend that cannot provide a common base must report that it cannot safely auto-merge divergent edits. In that case, preserve both versions and ask the user. Never use last-write-wins as a substitute for missing version history.

The generic synchronization contract should describe capabilities rather than pretending all providers have Git semantics. For example:
- retrieve remote changes/current versions;
- identify or retrieve a common base where supported;
- conditionally publish a merged or updated version;
- expose stable revision identifiers;
- report capabilities/limitations.

Keep these operations in the backend adapter/coordinator, not in the Markdown editor.

## Git-specific integration

For the first Git backend:

The order validated in M5 (slices 5–8) and specified in `docs/18-sync-record-and-recovery.md`:

1. Check the vault's identity and pending link-update journals, and save open editor buffers.
2. Commit this device's own changes.
3. Fetch the remote branch.
4. Build the merge input (base, local, and remote versions with renames) from Git history, and pass it to the app's merge engine. **libgit2's merge and checkout are not used** (ADR-014, section 1).
5. For conflicts, apply only explicitly supported safe rules (eventually including strict concurrent append); everything else becomes ADR-018 conflict data.
6. Write the sync record, with every original and planned version, before any vault file changes.
7. Apply every change through Plumo's serialized, atomic storage in one exclusive step, conflict data first.
8. Create the merge commit from exactly the bytes written, and advance the branch by compare-and-swap.
9. Push only after local integration succeeds. If the push is refused because the remote advanced, fetch and run a new step from the new base; never overwrite the newer remote revision, never force.

Do not rely on custom Git merge drivers as the primary application merge mechanism. Git custom drivers are configured in repository/local Git configuration and require driver availability on each client; that is an awkward dependency for a self-contained Windows/Android Flutter application and would couple merge semantics to Git. They may be explored as an implementation detail only if the chosen Git library and packaging model support them reliably.

## User experience

The UI should avoid presenting raw conflict markers or Git jargon as the normal experience.

For an automatically resolved merge, show a low-noise status such as:

> Synced. Changes from both devices were combined.

For a conflict requiring the user:
- identify the note and the reason;
- show local and remote versions with useful context, and base/diff context when helpful;
- allow the user to keep this device's version, keep the other device's, edit a merged result, or keep both as separate notes (see "User-facing conflict handling");
- make it clear that local editing remains available while the conflict is unresolved;
- never hide unresolved conflicts behind a generic “Sync failed” message.

Do not block the whole vault because one note conflicts. Other independent files should synchronize when it is safe to do so.

Before accepting a resolution:
- preserve the original base and both versions as conflict objects (ADR-018);
- write the resolved file atomically where supported;
- update indexes only after successful persistence;
- mark the conflict resolved only after the result is safely committed/published or otherwise durably stored.

## Recovery and safety requirements

- Never overwrite a file that changed locally after the sync snapshot was taken without detecting that new change.
- Never discard a local or remote version merely because a merge operation returned success.
- Persist enough information to recover after process death during merge/apply/push.
- Make sync operations for one workspace mutually exclusive.
- Use temp files/atomic replacement where supported and a journal/recovery record where it is not.
- Distinguish “saved locally”, “merge completed locally”, and “remote sync completed”.
- A successful local merge followed by a failed push must remain recoverable and retryable.
- Re-running sync must not duplicate previously merged append content.

## Explicit non-goals

- Real-time collaborative editing.
- CRDT/OT implementation in the MVP.
- Automatic semantic rewriting of arbitrary paragraphs.
- Blind timestamp-based last-writer-wins.
- Conflict-free merging of arbitrary binary files.
- A promise that every conflict can be resolved automatically.

CRDTs or operation-based editing may be revisited if real-time collaboration becomes a product requirement or if the app adopts structured blocks with stable identities. They are not a prerequisite for safe file synchronization.

## Implementation staging

### Initial synchronization milestone (M6)
- The backend-independent merge input/output contract (drafted in M5 slice 5).
- Preserve a common base and both divergent versions as conflict data (ADR-018).
- Use the line-based three-way merge of tier 2 for non-overlapping text changes.
- Detect same-region conflicts.
- Conflict copies, the conflicts list, and the resolution choices of "User-facing conflict handling".
- The sync record and recovery (doc 18).
- Do not silently select a side.

### Follow-up UX milestone (M8)
- Implement and test the strict concurrent-append rule.
- Add deterministic append ordering and record which rule produced a merge.
- Verify the exact same output is produced whichever device initiates synchronization.

### Later, only if justified
- Improve paragraph/block-level merging.
- Consider structured block IDs or operation logs.
- Re-evaluate CRDTs only if the product requirements move toward real-time collaboration.

## Required tests

At minimum, see `docs/10-testing-quality.md`. Particularly important scenarios:
- two devices append different lines at EOF from the same base;
- same append merge initiated from either device produces byte-identical output;
- append with and without trailing newline;
- LF/CRLF combinations and UTF-8 edge cases;
- append on one side plus edit to an earlier non-overlapping region on the other;
- append plus overlapping edit must not be incorrectly auto-merged;
- same exact line independently appended, with the chosen duplicate policy;
- commit timestamps tied, skewed, or missing;
- remote advances again between fetch and push;
- crash after conflict backup but before apply;
- crash after local merge but before push;
- repeated sync after a successful append merge does not duplicate text;
- backend without common-base information must not attempt unsafe auto-merge;
- the same conflict detected on two independent device repositories gives one ID, one copy, one record, and identical objects, and Git merges the two devices' conflict data without a conflict;
- every ADR-018 case (both modified, add vs. add, no base, delete vs. edit both ways, rename vs. edit certain and uncertain, rename vs. rename) creates the specified files and data;
- every resolution choice, including two devices resolving differently;
- a process kill at every write of creation and resolution (doc 18);
- copies excluded from link resolution, suggestions, backlinks, and link updates, on a receiving device that did not detect the conflict;
- renames and moves of conflicted files refused;
- clock skew in resolution events changes only the 90-day list.
