# ADR-006: Backend-independent merge and conflict-resolution engine

- Status: Proposed
- Date: 2026-11-15

## Context

The app must minimize visible conflicts while never losing user content. Git's normal three-way text merge handles non-overlapping edits, but concurrent appends at the same end-of-file insertion point can conflict. Git's built-in `union` merge driver keeps lines from both sides but does not guarantee useful ordering. The product may use non-Git synchronization backends in the future.

## Decision

Introduce an application-level `MergeEngine` that operates on base/local/remote snapshots and is independent of Git and hosting providers.

Use conservative merge tiers:
1. no divergence / one-sided change;
2. non-overlapping three-way changes;
3. identical changes;
4. later, a strict safe concurrent-append rule when both versions preserve the base byte-for-byte as a prefix and suffix boundaries are unambiguous;
5. all other ambiguous edits become recoverable user-visible conflicts.

Never silently use last-write-wins. Preserve base/local/remote versions before applying a resolution.

A backend must provide the common base or enough revision history to retrieve it. If it cannot, the app may retain the last synchronized base snapshot in app-managed sync metadata. If no common base is available, do not attempt unsafe automatic merging.

For concurrent append ordering, use deterministic ordering across clients. Git committer time may be a best-effort hint, with stable revision ID as tie-breaker; it is not a globally trustworthy clock. Keep this policy isolated and test it from both merge directions.

## Consequences

- Conflict logic can be reused with Git, WebDAV, or a future custom API when the backend provides adequate base/version semantics.
- Git remains a useful first transport/history implementation but does not define product conflict UX.
- The first sync milestone can provide normal three-way merging and safe manual conflict resolution; conservative append auto-merge can follow after thorough tests.
- No CRDT/OT or real-time collaboration is required.
- Conflict detection, merge rules, idempotency, deterministic ordering, and crash recovery become explicit testing responsibilities.

## Revisit when

- The app moves to structured block editing or real-time collaboration.
- A selected non-Git backend cannot meet the required base/version contract.
- Real-world tests show the proposed append rule causes ambiguous or surprising results.
