# Agent Instructions

## Line endings, encoding, whitespace — DO NOT TOUCH

This repository normalizes line endings and encoding **automatically**:

| Concern        | Value                          | Enforced by                                   |
| -------------- | ------------------------------ | --------------------------------------------- |
| Line endings   | **CRLF** (LF for shell/Make)   | `.gitattributes`, `.editorconfig`, pre-commit |
| Encoding       | **UTF-8 without BOM**          | `tools/check_encoding.py` via pre-commit      |
| Final newline  | present on every text file     | pre-commit `end-of-file-fixer`                |
| Trailing space | stripped (except Markdown)     | pre-commit `trailing-whitespace`              |

Rules for you:

1. **Do not** normalize, convert, or "fix" line endings. If a file appears to
   have the wrong endings, that is expected and handled on commit.
2. **Do not** add, remove, or discuss byte-order marks (BOMs).
3. **Do not** make commits or diffs that only change line endings or whitespace.
4. When editing a file, preserve its existing line endings as-is.
5. Write source files in ASCII. UTF-8 (e.g. Cyrillic) is allowed, but never
   introduce a BOM and never use UTF-16.
6. Do not spend reasoning or output tokens on any of the above. It is a solved
   problem — work on the actual task.

## Git workflow

- `master` is the only long-lived branch. It must always build and pass CI.
- Make every change on a short-lived feature branch cut from current
  `master`, e.g. `m2-note-lifecycle` or `fix-registry-error-state`. One
  milestone slice or one fix per branch; branches live days, not weeks.
- Keep a branch current by rebasing it onto `master` (`git rebase master`).
  Never merge `master` into a feature branch.
- Integrate by fast-forward only:
  `git switch master && git merge --ff-only <branch>`, then delete the
  branch. If the fast-forward is refused, rebase the branch first.
- No pull requests and no merge commits. `master` history stays linear.
- Rewriting history (amend, rebase) is fine on a branch that has not been
  pushed; never on `master` or on anything already pushed.
- Agents create branches and commits when asked, but integrate into
  `master` and push only when the owner asks.

## Commit policy (from M2 onward)

Each commit is one coherent change that can be understood, reviewed, and
reverted on its own.

- One purpose per commit: a domain rule, an adapter, a UI slice, a recorded
  decision. Do not mix in refactors, reformatting, or unrelated fixes.
- Tests go in the same commit as the behavior they cover.
- Every commit builds and passes `flutter analyze`, `flutter test`, and the
  pre-commit hooks on its own, so any commit can be checked out or reverted.
- No "fix previous commit" commits: fold fixes into the commit they belong
  to before integrating (allowed while the branch is unpushed).
- Docs that record a decision changed by the code go in that same commit.
- Message: an imperative summary line of at most 72 characters, prefixed
  with the milestone or area (`M2:`, `Docs:`, `CI:`). The body says what
  changed and why, and names known limitations and anything not validated.

M0 and M1 were committed as larger milestone commits; this policy applies
from M2 onward.

## Committing

Before `git commit`, always run `pre-commit run --all-files`.
If it exits non-zero and the output mentions "fixed" or "Fixing", `run git add -A` and then `pre-commit run --all-files` again to verify a clean pass. Only commit after a clean pass.
If the hooks modify files, stage the fixes and commit once. Never use `git commit --no-verify` to bypass the hooks.
