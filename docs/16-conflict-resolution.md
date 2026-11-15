# 16 — Conflict Detection, Automatic Merging, and Recovery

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
- **Conflict record:** durable recovery data containing the base, local, remote, metadata, and resolution state.
- **Sync workspace:** the repository or remote container that synchronizes one or more vaults.

## Desired merge policy

Use conservative tiers. The order matters: preserve user data first, optimize convenience second.

### Tier 0 — No divergence

If local and remote are identical, do nothing. Repeated synchronization must be idempotent.

### Tier 1 — One-sided change

If only local or only remote changed relative to the base, use the changed version. Do not create an unnecessary conflict.

### Tier 2 — Disjoint changes

If both sides changed the same file but modified independent regions, automatically merge them. This is the normal three-way text-merge case.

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
- A note is renamed on one side and edited/deleted on the other.
- A binary attachment changes on both sides.

These require a visible conflict. Do not silently choose local, remote, newest timestamp, or whichever side Git calls `ours`.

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

1. Save editor buffers and create a stable local snapshot before sync.
2. Fetch remote refs/objects.
3. Determine local/remote divergence and common base.
4. Let Git merge clearly non-overlapping changes where practical, or pass base/local/remote blobs to the app merge engine.
5. For conflicts, attempt only explicitly supported safe rules (eventually including strict concurrent append).
6. Persist a conflict record before altering or replacing any conflicted working-tree file.
7. Apply clean merge results and stage/commit the merge using the selected Git library.
8. Push only after local integration succeeds.
9. If push fails because the remote advanced again, fetch and repeat from the new base; do not overwrite the newer remote revision.

Do not rely on custom Git merge drivers as the primary application merge mechanism. Git custom drivers are configured in repository/local Git configuration and require driver availability on each client; that is an awkward dependency for a self-contained Windows/Android Flutter application and would couple merge semantics to Git. They may be explored as an implementation detail only if the chosen Git library and packaging model support them reliably.

## User experience

The UI should avoid presenting raw conflict markers or Git jargon as the normal experience.

For an automatically resolved merge, show a low-noise status such as:

> Synced. Changes from both devices were combined.

For a conflict requiring the user:
- identify the note and the reason;
- show local and remote versions with useful context, and base/diff context when helpful;
- allow the user to keep local, keep remote, edit a merged result, or preserve both versions as separate recoverable notes/files;
- make it clear that local editing remains available while the conflict is unresolved;
- never hide unresolved conflicts behind a generic “Sync failed” message.

Do not block the whole vault because one note conflicts. Other independent files should synchronize when it is safe to do so.

Before accepting a resolution:
- preserve the original base/local/remote snapshots in a conflict record or backup;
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

### Initial synchronization milestone
- Preserve a common base and both divergent versions.
- Use standard three-way merge for non-overlapping text changes.
- Detect same-region conflicts.
- Provide a basic safe conflict UI or an explicit recovery workflow.
- Do not silently select a side.

### Follow-up UX milestone
- Introduce the backend-independent merge input/output contract.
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
- backend without common-base information must not attempt unsafe auto-merge.
