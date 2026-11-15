# ADR-002: Markdown files are canonical note storage

- Status: Accepted
- Date: 2026-11-15

## Context

The owner wants portable, user-owned notes that can be opened outside the app and synchronized with existing tools/protocols.

## Decision

Store note bodies as ordinary UTF-8 Markdown files in a vault directory/tree. The app may maintain rebuildable local indexes and metadata separately, but those are not the canonical note content.

## Consequences

- Files remain portable and human-readable.
- Git-based synchronization is viable.
- Renames, external edits, path handling, and file watching/reconciliation must be handled carefully. Android storage location is decided in ADR-007.
- Rich editor features must preserve source Markdown rather than converting notes into a proprietary document model.
