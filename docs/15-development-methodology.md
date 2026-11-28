# 15 — Development Methodology and Architectural Paradigms

## Purpose

This document defines how the project should be developed, not just how its code should be arranged. The goal is to preserve rapid iteration while preventing avoidable regressions in data handling, local storage, and synchronization.

The project is a solo-developer product with AI coding assistance. Use lightweight, explicit engineering practices. Prefer short feedback loops and demonstrable increments over process ceremony or speculative architecture.

## Recommended approach at a glance

- **Product delivery:** iterative, milestone-based development using small vertical slices.
- **Architecture:** pragmatic layered architecture, organized by feature, with ports-and-adapters boundaries around platform and external systems.
- **Domain modeling:** selective DDD. Use a clear domain vocabulary and explicit models/invariants; do not implement enterprise DDD ceremony.
- **Code structure:** feature-first, with presentation/application/domain/data separation only where it adds clarity.
- **Testing:** risk-based testing pyramid; test-first for domain rules and dangerous state transitions; test-alongside or test-after for routine UI work.
- **Integration:** continuous integration from the beginning; keep the main branch buildable.
- **Change management:** small pull-request-sized changes, even when working alone; use ADRs for decisions that are costly to reverse.
- **AI collaboration:** AI proposes and implements bounded changes; the developer owns design decisions, review, and validation.

## 1. Product-development methodology: iterative vertical slices

Do not plan the entire application as one large implementation phase. Work through milestones from `docs/09-milestones.md`, but keep each milestone decomposed into small vertical slices.

A vertical slice should cross the minimum necessary layers to deliver one observable behavior. For example:

- Select a vault folder -> validate access -> list its notes -> display them in the UI.
- Create a note -> write a Markdown file -> refresh the note list -> reopen it successfully.
- Follow a wiki link -> resolve the target -> navigate to the target note.
- Press Sync -> inspect local state -> fetch/integrate remote state -> report a safe result.

Avoid building all models, interfaces, repositories, and UI shells in advance without a working path through them.

### Iteration loop

1. Choose one small user-visible behavior or technical risk.
2. Write acceptance criteria and identify failure cases.
3. Inspect existing code, package APIs, and platform constraints.
4. Decide which tests should express the behavior.
5. Implement the smallest complete slice.
6. Run formatting, static analysis, relevant tests, and the affected platform build.
7. Manually exercise the workflow where platform behavior matters.
8. Record meaningful discoveries; update the relevant document or ADR if a decision changed.
9. Merge/keep the change only when the project remains in a working state.

A milestone is complete when its acceptance criteria are met, not merely when its planned code has been written.

## 2. Architecture: pragmatic DDD, feature-first, ports and adapters

### Use DDD selectively

DDD is useful because the application has concepts whose meaning must remain consistent across UI, storage, and synchronization. Adopt:

- Ubiquitous language: use the same terms in code, UI, tests, and documentation.
- Explicit domain concepts: `Vault`, `Note`, `Folder`, `NoteLink`, `SyncWorkspace`, `SyncSession`, and provider/account concepts where justified.
- Entities and value objects when identity or validation rules matter.
- Domain services for rules that do not naturally belong to one entity.
- Repositories at meaningful data-access boundaries.
- Explicit invariants and state transitions for destructive or distributed workflows.
- Conceptual bounded contexts where they clarify ownership, such as notes/vaults, links, search, sync, and accounts.

Do not automatically adopt:

- A large aggregate hierarchy.
- A use-case class for every simple method.
- Domain events for every state change.
- CQRS, event sourcing, or a message bus in the initial product.
- A generic framework for future features that do not exist.

### Important domain distinction

A `Vault` is a logical collection of notes and folders. A `SyncWorkspace` is a synchronization boundary, potentially backed by one Git repository and containing one or more vault directories. They are not synonyms and should not be coupled by the domain model.

The exact ownership and mapping rules remain subject to the decisions in `docs/12-open-decisions.md`.

### Feature-first organization

Organize code primarily around product capabilities, then separate layers inside a feature when the feature has enough complexity. A possible direction is:

```text
lib/
  app/                  # composition root, routing, theme, app shell
  core/                 # small shared primitives, errors, utilities
  features/
    vaults/
      presentation/
      application/
      domain/
      data/
    notes/
      presentation/
      application/
      domain/
      data/
    links/
    search/
    sync/
    accounts/
```

This is an illustrative structure, not a requirement to create empty folders up front. Small features may initially have fewer layers. Extract a layer when it gives a real boundary, reusable behavior, or test seam.

### Ports and adapters

Use ports-and-adapters (hexagonal architecture) for boundaries that are external, platform-specific, security-sensitive, or likely to be substituted:

- Vault/file access: local filesystem on Windows and Android app-private storage (ADR-007).
- Git engine: selected Dart/FFI implementation.
- Remote hosting: GitHub/GitLab APIs for repository provisioning and metadata.
- Authentication and credential storage.
- Search index persistence.
- Clock/ID generation where deterministic tests need control.

Do not create interfaces for every class. A boundary is justified when it protects domain/application code from an external API, enables a meaningful fake, or supports a realistic substitution.

### Dependency direction

Presentation depends on application-facing abstractions. Application workflows depend on domain concepts and ports. Infrastructure implements ports. Domain rules must not import Flutter widgets, GitHub DTOs, SQLite types, or Android document-provider types.

Avoid leaking `dart:io File` and raw paths outside the storage adapter; domain and UI code use vault IDs and vault-relative paths.

## 3. Programming and state-management style

- Prefer explicit, readable Dart and composition over inheritance.
- Keep data flow unidirectional: user action -> application/controller operation -> state update -> UI renders state.
- Make asynchronous states explicit; avoid scattered booleans for complex workflows.
- Model sync and vault lifecycle as state machines once transitions become non-trivial.
- Keep widgets focused on rendering and interaction; move workflows and domain rules out of widget build methods.
- Use immutable state/value objects when they reduce accidental mutation and make transitions easier to reason about.
- Handle expected failures as typed/actionable outcomes; do not silently swallow I/O, permission, auth, or sync failures.
- Never block the Flutter UI isolate with long-running Git, indexing, or large-file operations.
- Do not select a state-management package solely because it is fashionable. Choose one after a small prototype and document the decision.

## 4. TDD and test-first policy

Do not enforce strict TDD for every line of code. Use risk-based test-first development.

### Test-first (strong expectation)

Write failing tests before or alongside implementation for:

- Domain invariants and lifecycle transitions.
- Vault path/identity and file mutation rules.
- Markdown parsing extensions, wiki-link parsing and resolution.
- Rename/move/delete behavior affecting links and indexes.
- Search indexing correctness and rebuild equivalence.
- Sync planning, state transitions, retries, idempotency, merge/conflict handling, and recovery.
- Authentication state, token handling boundaries, callback validation, and permission failures.
- Any operation that could silently lose, overwrite, expose, or corrupt user data.

Use a red -> green -> refactor loop where it provides value: write a behavior-focused failing test, implement the smallest passing change, then improve the design while keeping tests green.

### Test-alongside or test-after is acceptable

For routine presentational work, such as spacing, colors, simple dialogs, and static layout, implement a small UI slice and add widget tests for meaningful behavior. Do not write brittle tests for every trivial widget or private implementation detail.

### Test behavior, not implementation shape

Tests should assert observable contracts and invariants. Avoid tests that merely mirror private method calls or enforce the current class structure. A refactor should not require rewriting tests when externally observable behavior has not changed.

## 5. Data-safety engineering for synchronization

Conflict resolution is a high-risk domain. Follow `docs/16-conflict-resolution.md` as the behavioral specification.

- Treat the merge engine as a pure, deterministic component over base/local/remote snapshots wherever possible.
- Make merge rules explicit, ordered, individually testable, and conservative. A failed precondition means “not safe to auto-merge”, not “pick a side”.
- Keep the merge engine independent of Git and hosting providers. Put base retrieval, revision metadata, conditional writes, and transport in adapters/coordinators.
- Test convergence: given the same three snapshots and metadata, every client must produce the same bytes and decision.
- Test idempotency: re-running synchronization after a completed merge must not duplicate content.
- Preserve conflict inputs before applying a result. Make writes/recovery transactional to the extent the platform permits.
- Do not let timestamps silently decide overlapping edits. Timestamps may support deterministic append ordering as a heuristic, with a stable tie-breaker and documented clock-skew limitation.
- Add new automatic merge rules only when their safety conditions can be stated and tested. Do not grow a generic semantic merge framework speculatively.

## 6. Continuous integration and branch hygiene

### Which tests to run, and when

- **During implementation: targeted tests.** Run the tests for the code being changed (a test file or a feature directory, for example `flutter test test/features/notes`), plus the formatter and analyzer. Run an integration test only when the change touches what it covers. This keeps the feedback loop short.
- **Before each commit:** formatter, analyzer, `flutter test`, and `pre-commit run --all-files`, as the commit policy in `AGENTS.md` requires. The unit and widget suite is fast enough to run whole.
- **Before a milestone is declared complete: the complete test suite.** That is everything above plus the integration tests on every supported target: `flutter test integration_test -d windows` and `flutter test integration_test -d <android-device-id>`, and the release builds. A milestone is not complete while any of these has not been run; say so explicitly instead of assuming.
- Record what was and was not validated in the milestone's validation status in `docs/09-milestones.md`. Validation on a physical arm64 Android device is recorded there as outstanding; an emulator run, locally or in CI, does not close it.

### Continuous integration

CI runs the **complete automated suite on every push to `master`** (and on demand for a feature branch). The workflow is `.github/workflows/ci.yaml`:

- Quality job (Linux): `dart format --output=none --set-exit-if-changed lib test integration_test`, `flutter analyze`, `flutter test`, and the pre-commit hooks.
- Windows job: the unit and widget tests again (the Windows-only ones run only here), the integration tests on Windows desktop, then the release build.
- Android build job: the debug APK.
- Android emulator job: the integration tests on an x86_64 emulator. It is a separate job because it is the slowest and the most likely to fail for infrastructure reasons.

The platform jobs run only after the quality job passes.

**Platform-specific tests declare their platform.** The quality job runs the unit and widget tests on Linux, while local development is on Windows, so a test that passes locally can still fail in CI. Code that exists only on one platform is tested in files marked `@TestOn('windows')` (or the platform it needs), which CI then runs in that platform's job. An example is the Windows data root, with its drive letters, known folders, and Windows locks. Tests of behavior every platform shares, Android included, stay unmarked so that Linux CI covers them. A single test that only needs a platform-specific detail, such as a Windows error code, uses `skip:` instead. Because integration happens by fast-forward without pull requests, CI on `master` is a check after the fact: run the complete suite locally before integrating a milestone, and treat a red `master` as the first thing to fix.

Keep `master` buildable. Use short-lived feature branches, rebase them onto `master`, and integrate by fast-forward only; no pull requests or merge commits. The exact rules are in "Git workflow" in `AGENTS.md`.

## 7. AI-assisted development workflow

AI-generated code is untrusted until reviewed and tested.

For a task involving more than a trivial isolated edit, the agent should:

1. Read `CLAUDE.md` and only the relevant focused documents.
2. Inspect current code, dependencies, platform support, and tests before proposing changes.
3. State the smallest vertical slice and relevant risks.
4. Identify tests that should be added or changed.
5. Implement only the agreed scope.
6. Run formatter, analyzer, relevant tests, and affected builds.
7. Report exactly what was run, what passed, what was not run, and remaining risks.

Do not accept a claim that code is tested when the agent has only inspected it or generated tests without executing them. Never fabricate command output.

## 8. Architecture decision records

Use a lightweight ADR when a decision is expensive to reverse or materially affects platform compatibility, data portability, security, or synchronization semantics.

Good ADR topics include:

- Android vault access strategy.
- Git implementation/library and repository layout.
- OAuth/provider authorization model.
- Markdown syntax and note identity/link resolution policy.
- Search index technology.
- State-management approach, if it materially shapes features.

Do not write an ADR for every package or small refactor. Keep ADRs short: context, options, decision, consequences, validation status, and revisit triggers.

## 9. Practices explicitly not required

- Scrum ceremonies, story points, velocity tracking, or sprint bureaucracy for a solo project.
- Full enterprise DDD.
- Strict TDD for every UI element.
- CQRS or event sourcing.
- Microservices or a backend server in the initial architecture.
- 100% test coverage.
- Snapshot/golden tests for every screen.
- Premature plugin architecture or generalized provider frameworks.

The guiding principle is disciplined pragmatism: add process and abstractions where they materially reduce risk or improve iteration speed.
