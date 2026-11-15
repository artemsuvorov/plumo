# ADR-003: Evaluate Git as the first built-in synchronization backend

- Status: Proposed / pending platform proof of concept
- Date: 2026-11-15

## Context

The owner wants built-in sync without a separate client. Git is familiar, distributed, has history, supports existing hosting providers, and can synchronize plain text files.

## Decision

Git is the preferred first synchronization backend, but final package/implementation selection is blocked on a Windows + Android proof of concept. Keep sync orchestration and provider-specific account/repository management separate from the editor and note storage model.

## Consequences

- The user-facing language is Sync, not Git.
- The product supports eventual sync, not smooth real-time collaboration.
- Conflict handling is a mandatory safety feature and must be owned by an application-level merge/conflict subsystem, not delegated entirely to Git defaults.
- The application should automatically merge only changes proven safe, including a future strict concurrent-append rule; ambiguous conflicts must preserve all versions.
- A backend-independent merge engine requires base/local/remote snapshots. Non-Git providers must supply revision history or the app must retain the last common snapshot.
- A native Git implementation/package must be validated on Android as well as Windows.
- GitHub repository provisioning is provider-specific; generic Git remotes should remain possible.

## Revisit when

No maintained Git implementation meets required Windows/Android behavior, or operational complexity makes another sync protocol materially better.
