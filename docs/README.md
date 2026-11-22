# Local-first Notes — Project Documentation

This directory is the working documentation pack for a personal, local-first Markdown knowledge-base application targeting Windows and Android.

It is intended primarily as context for AI coding agents (especially Claude Code), architecture discussions, and milestone planning. It is not a substitute for inspecting the repository, running the application, reading package documentation, or testing platform behavior.

## Start here

1. Read [`CLAUDE.md`](./CLAUDE.md) before making code changes.
2. Read [`docs/00-project-brief.md`](./docs/00-project-brief.md) and [`docs/02-requirements-and-non-goals.md`](./docs/02-requirements-and-non-goals.md).
3. For implementation, read the relevant focused document rather than loading everything into context.
4. Check [`docs/12-open-decisions.md`](./docs/12-open-decisions.md) before treating a provisional choice as settled.

## Document index

| Document | Purpose |
|---|---|
| `CLAUDE.md` | Compact agent entry point and working rules |
| `docs/00-project-brief.md` | Product summary, user context, goals, constraints |
| `docs/01-product-philosophy.md` | Product principles and design philosophy |
| `docs/02-requirements-and-non-goals.md` | Functional scope, priorities, acceptance criteria |
| `docs/03-user-workflows.md` | Core workflows from the user's perspective |
| `docs/04-architecture.md` | Proposed application architecture and boundaries |
| `docs/05-domain-and-filesystem.md` | Vault, note, file format, links, metadata, Android storage |
| `docs/06-sync-git-auth.md` | Synchronization model, Git, hosting, authentication, conflicts |
| `docs/07-ui-ux.md` | UX direction, navigation, responsive platform behavior |
| `docs/08-tech-stack.md` | Flutter/Dart stack and candidate libraries |
| `docs/09-milestones.md` | Rapid, testable delivery milestones |
| `docs/10-testing-quality.md` | Testing strategy and quality gates |
| `docs/11-ai-agent-workflow.md` | How coding agents should plan, implement, and report work |
| `docs/12-open-decisions.md` | Unresolved questions and validation tasks |
| `docs/13-user-engineering-background.md` | Relevant developer background and communication preferences |
| `docs/14-references.md` | Official documentation and package links checked while preparing this pack |
| `docs/15-development-methodology.md` | Iterative delivery, pragmatic DDD, architecture paradigms, TDD policy, CI, AI workflow |
| `docs/16-conflict-resolution.md` | **Canonical conflict specification:** backend-independent model, safe auto-merge tiers, user-facing conflict handling and recovery guarantee, append merging, tests |
| `docs/17-visual-design-and-workspace.md` | Visual direction, design tokens, workspace model (tabs, splits, panels), M3.5 concept |
| `docs/18-sync-record-and-recovery.md` | Provider-independent sync record, sync step, recovery, publishing, conflict data in the record (design for M6) |
| `docs/design/workspace-concept.html` | Static visual concept for M3.5; open in a browser |
| `docs/refs/` | Reference screenshots for the visual direction |
| `docs/decisions/` | Lightweight architecture decision records (ADRs) |

## Status conventions

- **Settled principle**: a product requirement or preference stated clearly by the project owner.
- **Provisional decision**: current recommended approach; validate before making it expensive to change.
- **Open decision**: needs a spike, prototype, or explicit owner decision.
- **Out of scope**: intentionally excluded from the current product, not necessarily impossible forever.

## Important caveat

The source code and observed runtime behavior become the operational truth as development proceeds. These documents are context and guardrails. When code, a test, a current official platform requirement, or a verified package behavior contradicts a document, investigate the discrepancy and update the document rather than blindly following stale prose.

## Key architecture decisions

- `ADR-001` — Flutter/Dart and cross-platform client.
- `ADR-002` — Markdown files and local-first data ownership.
- `ADR-003` — Git as the proposed first synchronization backend.
- `ADR-004` — Real-time collaboration is out of scope.
- `ADR-005` — Web is not an MVP target.
- `ADR-006` — Backend-independent merge engine and safe conflict resolution.
- `ADR-007` — App storage locations, Android app-private vaults, and backup policy.
- `ADR-008` — Markdown rendering and editing: parser adapter, own widgets, styled text field.
- `ADR-009` — Bundled fonts (Inter, JetBrains Mono) and one outline icon set behind `PlumoIcons`.
- `ADR-010` — A split view of our own, with keyboard-resizable dividers, instead of `multi_split_view`.
- `ADR-011` — Wiki links: path identity, syntax, resolution, heading anchors, and offered link updates.
- `ADR-012` — Per-vault index and search on SQLite FTS5 through `package:sqlite3`, rebuildable and never blocking note writes.
- `ADR-014` — Git backend (Accepted): git2dart (libgit2) behind Plumo's own ports, pinned, in one worker isolate per repository, TLS verification never disabled; git_dart not adopted.
- `ADR-015` — Sync layout: one repository per vault, its Git directory in app support and bare on disk; synchronized `.plumo/` metadata in the vault (a narrow ADR-007 exception).
- `ADR-016` — A configurable application data root on Windows (default `%LOCALAPPDATA%\Plumo\Data`, fixed bootstrap beside it), a verified, self-cleaning migration, recovery states; portable mode in M8.
- `ADR-017` — M7 GitHub auth: a public GitHub App with device flow and no client secret, Repository creation instead of Administration, expiring user tokens in secure storage, repository listing and private creation, credentials only through a transport callback.
- `ADR-018` — Conflict copies (Accepted; implementation in M6): deterministic, symmetric conflict IDs; immutable synchronized identity records, content-addressed version snapshots, and resolution events; deterministic placement that is never resolution; link and index exclusions; renames blocked until resolution; recovery data that never expires.
