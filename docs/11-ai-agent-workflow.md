# 11 — AI Agent Workflow

## Purpose

AI assistants are development accelerators and thought partners, not autonomous product owners. They should help with research, design reviews, small implementation slices, test generation, debugging, and documentation while preserving owner control over key decisions.

## Before implementation

For a task larger than a trivial fix, the agent should:
1. Inspect the codebase and current state; do not assume the repository matches documentation.
2. Identify the active milestone and relevant acceptance criteria.
3. Read only the relevant docs/ADRs needed for the task.
4. Check current official docs and package APIs when platform/provider/package details matter.
5. Identify the smallest testable vertical slice.
6. Note assumptions and risks, especially for filesystem, Git, OAuth, and lifecycle behavior.
7. Present a short plan before a multi-file or architectural change.

Do not produce a huge implementation plan for every minor task. Do not ask for clarification when a safe, reversible assumption is available; record the assumption and continue.

## During implementation

- Implement the smallest complete workflow, not a large scaffold of unused abstractions.
- Keep APIs explicit and narrow.
- Use mocks/fakes at real external boundaries.
- Add tests with the behavior, not weeks later.
- Avoid copying code from outdated package examples without verifying against the current package version.
- Do not invent package APIs. Inspect package documentation/source or run a minimal experiment.
- Do not update dependency versions indiscriminately.
- Keep native platform code isolated and explain why it is needed.
- Do not let generated code or code assistants introduce secrets, permissive scopes, or insecure redirects.

## Architecture review questions

When proposing a design, consider:
- Does this keep note bodies as ordinary files?
- Does it work offline?
- Does it accidentally couple UI to Git or GitHub?
- Does it keep raw paths inside the storage adapter and app metadata outside vaults (ADR-007)?
- Can it be tested without a real account/network?
- Are indexes and metadata rebuildable?
- What happens if the app closes halfway through the operation?
- What happens if two devices changed the same file?
- Is the abstraction solving a real substitution/testing/platform problem?
- Is there a simpler implementation for the current scope?

## Use AI-generated code carefully

AI-generated code is a draft. The owner/agent must review:
- asynchronous lifecycle and cancellation
- file write atomicity and error paths
- credentials and permissions
- resource disposal
- merge/conflict semantics
- UI state transitions
- package license and platform support

Do not accept code merely because it compiles. Run tests and build the actual targets.

## Documentation upkeep

Documents are concise working context. Update them when:
- a provisional decision becomes settled
- a prototype disproves an assumption
- a package/provider/platform limitation is discovered
- a milestone is completed or re-scoped

Do not dump every implementation detail into the docs. Source code, tests, and concise ADRs should carry detailed behavior.

## Completion report template

At the end of each task, report:
- what changed
- why this approach was chosen
- files/modules affected
- tests/builds run and results
- limitations or unverified platform behavior
- any decisions the owner needs to make
- recommended next vertical slice

## Parallel agents

Parallelize only tasks with clean boundaries (e.g. Markdown parser tests versus UI mockups). Do not let multiple agents independently change shared architecture or package versions without coordination. One agent should own integration and review. Avoid parallel Git/OAuth implementation until the contracts are stable.
