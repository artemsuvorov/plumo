# M4 spike: index and search engine (D-09)

- Date: 2026-11-19
- Code: `spikes/index_spike/` (a separate Flutter project; its dependencies are not Plumo dependencies)
- Raw reports: `spikes/index_spike/results/windows-release.json`, `spikes/index_spike/results/android-emulator-x86_64-release.json`
- Decision: ADR-012

## Question

Can SQLite with FTS5, through `package:sqlite3` without Drift (the owner's preference), serve as Plumo's per-vault index for links, backlinks, and full-text search on Windows and Android, in release builds? How does it compare with an in-memory index? The owner asked for evidence on these points:
- SQLite and FTS5 work in Windows and Android release builds;
- Unicode and Cyrillic search;
- an index updated step by step equals a rebuilt one;
- a corrupt index is detected and rebuilt.

## Candidates

- **A: SQLite FTS5.** `sqlite3` 3.9.1 (MIT). Through a Dart build hook it bundles a prebuilt SQLite 3.54.1 (public domain) that is compiled with FTS5. One database per vault holds three tables:
  - `notes`: path, title, title key, size, modification time, SHA-256;
  - `links`: source note and lower-cased target;
  - an FTS5 table over title and body with `tokenize = 'unicode61 remove_diacritics 2'`.
  It runs in WAL mode, with `PRAGMA user_version` as the schema version.
- **B: in memory.** An inverted index of lower-cased words, prefix search over a sorted word list, and a JSON snapshot of every note's text for restarts.

Both ran in a background isolate (`Isolate.run`), as the app's indexer would, so loading SQLite outside the UI isolate is covered too.

## Corpus

The corpus has 5,000 generated notes, 15.7 MB of Markdown in 15 folders, nested two deep. The notes mix English, Russian, and a long tail of rare synthetic words, so that some queries are selective and others match most notes. About 5% of titles repeat in another folder, and about 2% of words are wiki links. The generator is deterministic, so every platform indexes the same text.

## Where it ran

| Run | Build | Result |
|---|---|---|
| Host (`flutter test`, 500 notes) | debug, Windows | all checks pass |
| Windows 11 x64 | **release** (`flutter build windows --release`) | all checks pass |
| Android emulator, API 37, x86_64 | **release** APK (`flutter build apk --release`) | all checks pass |
| Physical arm64 device | — | **not run** (none available; the same open item as M1–M3.5) |

The release APK contains `libsqlite3.so` for arm64-v8a, armeabi-v7a, and x86_64, each about 1.7 MB uncompressed. On Windows, `sqlite3.dll` (1.7 MB) sits beside the executable. The first build downloads the prebuilt library from the package's GitHub releases. The download is checked against SHA-256 hashes shipped in the pub package and cached under `.dart_tool`.

## Checks (identical on Windows and Android, release)

| Check | Result |
|---|---|
| SQLite and FTS5 available | SQLite 3.54.1; `ENABLE_FTS5` compiled in; the `trigram` tokenizer is also available |
| Unicode and Cyrillic | Matching ignores case for Cyrillic (`СПИСОК` finds `список`), prefixes work (`спис`), and `ёжик`/`ЁЛКА` match. **ё and е, й and и stay distinct in every `remove_diacritics` mode**, so `ежик` does not find `ёжик` and `мой` does not find `мои`. Mode 2 folds Latin accents (`cafe` finds `café`); mode 0 does not. `straße` is not `strasse`. CJK text without spaces is one token: `日本` finds `日本語のノート` by prefix, `ノート` does not. |
| Query input never becomes FTS syntax | User words are quoted (`"word"*`), so `NOT`, `OR`, `near(`, `*`, `-`, `^`, `:`, and quotes are searched as text or ignored; nothing throws |
| Incremental equals rebuild | 400 notes, then 74 operations (edits, renames, moves, deletes, creations), one transaction each. Every row, every link, and the results of 9 queries equal a fresh rebuild, and the in-memory candidate agrees. **The first run failed**: results with equal scores came back in a different order, because row IDs differ between the two indexes. Ordering by score and then by path fixed it. |
| Corrupt index detected and rebuilt | Garbage header: `SQLITE_NOTADB` (26) on open. Truncated file: `SQLITE_CORRUPT` (11). Scrambled pages in the middle: found only by `PRAGMA quick_check`. Newer schema version: refused by the version check. An empty file is a valid empty database (not an error; reconciliation fills it). After deleting the database and its `-wal` and `-shm` files, every case rebuilds and passes the integrity checks. |
| Index write failures are catchable | Read-only database: `SqliteException` 8. Write lock held by another connection: `SqliteException` 5 after the busy timeout. Both are ordinary exceptions the indexer can catch and turn into "index dirty". |

## Measurements (5,000 notes, one run each)

| | Windows release | Android emulator release |
|---|---|---|
| List and stat every file (reconciliation) | 330 ms | 193 ms |
| Read, decode, and hash every file | 2,161 ms | 1,543 ms |
| A: insert all notes (one transaction) | 1,672 ms | 3,631 ms |
| A: database size (15.7 MB of notes) | 32.0 MB | 32.0 MB |
| A: reopen and load every note's file state | 12 ms | 15 ms |
| A: update one note (own transaction) | 2.3 ms | 2.2 ms |
| A: selective query (`kalomiru`, 70 hits) | 0.4 ms | 0.5 ms |
| A: broad query (`architecture sync release`, 3,914 hits, top 50) | 8.9 ms | 14.9 ms |
| A: Cyrillic query (`ёжик заметка`, 905 hits) | 2.2 ms | 4.4 ms |
| A: query with snippets (top 50) | 27 ms | 28 ms |
| A: backlinks of one note | 0.03 ms | 0.08 ms |
| A: `quick_check` plus FTS5 integrity check | 679 ms | 868 ms |
| B: build | 15.4 s | 16.6 s |
| B: restart (load snapshot, rebuild words) | 15.9 s | 13.4 s |
| B: update one note | 15.5 s | 12.8 s |
| B: broad query | 54 ms | 76 ms |

Notes on the numbers:
- B is a straightforward implementation: Unicode word splitting with a regular expression, and the word table rebuilt after a change. It could be made perhaps ten times faster. Even so, it would still have to read and split every note on every start, hold all text in memory, and maintain its own persistence and integrity. A needs none of that and reopens in about 15 ms.
- Times are from release builds, one run each. The emulator is x86_64 on a desktop CPU, which says little about a mid-range arm64 phone.
- A first full index costs about 3.8 s on Windows and 5.2 s on the emulator for 5,000 notes. This is background work. After that, opening a vault costs a reconciliation (a stat of every file, about 0.2–0.3 s) plus reading only the files whose size or time changed.

## Findings that shape the design

1. **SQLite FTS5 meets every requirement tested**, in release builds on both platforms, with no Drift and no native build setup in the project.
2. **Tokenizer: `unicode61 remove_diacritics 2`.** It folds Latin accents and keeps ё/е and й/и distinct. Russian has no stemming, so `заметки` does not find `заметка` except by prefix (`замет`). CJK search works only by prefix of a whole run of text; the `trigram` tokenizer would allow substring search but needs three characters and a larger index. That is accepted for M4 and documented.
3. **Ordering needs a deterministic tie-break** (path) for incremental and rebuilt indexes to agree. The app's consistency test must compare ordered results, as the spike does.
4. **Corruption shows three ways**: an exception on open, an exception during use, or only in `quick_check`. Recovery is the same for all three: close, delete the database with its `-wal` and `-shm` files, and rebuild. The full check costs under a second for 5,000 notes, so it fits a background step after opening a vault, not every query.
5. **Failures are ordinary exceptions** (`SqliteException` with a result code), so "index failure never blocks a note write" becomes catch, mark dirty, and reconcile later.
6. **Snippets come from the stored body**, which keeps Markdown markers (`# Бюджет [ёжик]`). The app should clean snippets for display (drop markers, collapse line breaks) rather than index a second, plain-text copy.
7. **Size:** the database is about twice the size of the notes, because FTS5 stores a copy of each body for snippets. A contentless table would halve it but lose `snippet()`. That is acceptable for app support storage; revisit if large vaults show it matters.
8. **Single writer:** a second connection waiting on the write lock fails after the busy timeout. One index isolate should own the database connection and serialize writes and queries.

## Not covered

- A physical arm64 Android device and a low-end phone.
- Vaults much larger than 5,000 notes, and very large single notes.
- Background indexing interleaved with the UI (only isolate loading is proven).
- The real link locator and resolver (ADR-011; the spike used a simple regular expression for link targets).
- Windows Defender or other scanners holding the index file during writes.
