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

## Committing

Before `git commit`, always run `pre-commit run --all-files`.
If it exits non-zero and the output mentions "fixed" or "Fixing", `run git add -A` and then `pre-commit run --all-files` again to verify a clean pass. Only commit after a clean pass.
If the hooks modify files, stage the fixes and commit once. Never use `git commit --no-verify` to bypass the hooks.
