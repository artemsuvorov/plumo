#!/usr/bin/env python3
"""
Enforce UTF-8 without BOM (and optionally ASCII-only) for text files.

USAGE:

```
# 1. Stop Git from doing its own conversion - .gitattributes is authoritative
git config --global core.autocrlf false

# 2. Install the pre-commit framework (Python tool)
pip install pre-commit        # or: pipx install pre-commit

# 3. Register the hook
pre-commit install

# 4. Renormalize the existing tree once
git add --renormalize .
git commit -m "chore: normalize line endings and encoding"

# 5. Verify everything passes
pre-commit run --all-files
```

"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

BOMS = (
	(b"\xef\xbb\xbf", "UTF-8 BOM"),
	(b"\xff\xfe", "UTF-16 LE BOM"),
	(b"\xfe\xff", "UTF-16 BE BOM"),
)


def check(path: Path, ascii_only: bool) -> str | None:
	try:
		data = path.read_bytes()
	except OSError as exc:
		return f"cannot read: {exc}"

	for bom, name in BOMS:
		if data.startswith(bom):
			return f"{name} detected; re-save as UTF-8 without BOM"

	try:
		text = data.decode("utf-8")
	except UnicodeDecodeError as exc:
		return f"not valid UTF-8: {exc}"

	if ascii_only:
		for lineno, line in enumerate(text.splitlines(), 1):
			for col, ch in enumerate(line, 1):
				if ord(ch) > 0x7F:
					return (
						f"non-ASCII character {ch!r} (U+{ord(ch):04X}) "
						f"at line {lineno}, column {col}"
					)
	return None


def main(argv: list[str] | None = None) -> int:
	parser = argparse.ArgumentParser()
	parser.add_argument("files", nargs="*")
	parser.add_argument(
		"--ascii",
		action="store_true",
		help="reject any non-ASCII character (disable this to allow Cyrillic)",
	)
	args = parser.parse_args(argv)

	failures = 0
	for name in args.files:
		problem = check(Path(name), args.ascii)
		if problem:
			print(f"{Path(name)}: {problem}", file=sys.stderr)
			failures += 1
	return 1 if failures else 0


if __name__ == "__main__":
	raise SystemExit(main())
