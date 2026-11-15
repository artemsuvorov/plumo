# ADR-004: Real-time collaborative editing is out of scope

- Status: Accepted for initial product scope
- Date: 2026-11-15

## Context

The application's primary use case is one owner editing notes across several devices. Multi-user simultaneous editing is not a current requirement.

## Decision

Support synchronization and safe conflict detection/resolution, but do not implement real-time collaboration, CRDTs, Operational Transformation, live cursors, or presence indicators.

## Consequences

- Git or another file-level synchronization backend remains viable.
- Non-overlapping edits should merge automatically where safe; overlapping edits may require a manual resolution UI.
- Conservative application-level merging (for example, two independent appends at EOF) may improve UX without introducing CRDT/OT or live collaboration.
- The architecture should not confuse saved-file synchronization with live collaborative document editing.
- Revisit only if simultaneous multi-user editing becomes a real product requirement.
