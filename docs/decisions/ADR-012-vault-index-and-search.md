# ADR-012: Vault index and search on SQLite FTS5

- Status: Accepted (2026-11-19, by the owner, with ADR-011). The rebuild-concurrency rule and separate timings were added at acceptance, at the owner's request.
- Date: 2026-11-19
- Decides: D-09 (search engine)
- Spike: `docs/spikes/M4-index-and-search.md`, code in `spikes/index_spike/`
- Related: ADR-007 (app storage locations), ADR-011 (wiki links), `docs/04-architecture.md` ("Indexing"), `docs/05-domain-and-filesystem.md` ("Backlink and search indexes")

## Context

M4 needs a derived, per-vault index of notes, headings, wiki links, and text, for backlinks, link resolution, quick open, and full-text search. The owner prefers SQLite FTS5 without Drift, subject to a spike, and requires:
- an index failure never blocks a note write;
- SQLite/FTS5 availability is tested in Windows and Android release builds;
- Unicode and Cyrillic search, incremental-versus-rebuild consistency, and corruption recovery are tested;
- per-vault index data is removed when a vault is removed.

Correctness of resolution, indexing, and recovery comes before search features.

The spike passed every check in release builds on Windows and on the Android emulator. SQLite reopens a 5,000-note index in about 15 ms. The in-memory alternative must read and split every note on every start (over 13 s in the spike's simple implementation).

## Decision

### Engine and dependencies

- SQLite through `package:sqlite3`, pinned to an exact version (3.9.1 at the time of the spike). It bundles a prebuilt SQLite 3.54.1 compiled with FTS5, through a Dart build hook. No Drift, no code generation, and no `sqlite3_flutter_libs`, which is retired.
- `package:crypto` for SHA-256 content hashes.
- Both are new Plumo dependencies and are added in M4 slice 3, when the index arrives.

### Location and lifetime

- One index per vault: `<app support>/indexes/<vault id>/index.sqlite`, together with SQLite's `-wal` and `-shm` files in the same folder. It is never stored inside a vault (ADR-007).
- **Removing a vault** closes its index and deletes `indexes/<vault id>/` together with the vault's other app-managed data (the saved workspace layout). If deleting fails, the vault is still forgotten and the failure is reported. On start, the app also deletes any index folder whose vault ID is not in the registry, which covers a crash between the two steps.
- The index is derived data. Deleting it never loses content; the app rebuilds it from the notes.

### Contents

- `notes`: path (the note's identity, ADR-011, stored exactly as on disk), title, title key, size, modification time, SHA-256 of the bytes.
- `headings`: note, position in document order, level, text, and the matching key of ADR-011.
- `links`: source note, position in source order, target, heading, label (all as written), the target's kind (title, path, same note, invalid) and normalized key (as built in slice 4: the title key, or the path's segment keys without `.md`), the source range when known, and the link's context: the plain text of its paragraph, heading, or table cell, shortened around it. `notes` keeps the path's keys without `.md` (`stem_key`), so backlinks are found by key and then classified with the full lookup rules. Resolution happens at query time against `notes`, so creating, renaming, or deleting one note never requires reprocessing the notes that link to it.
- `notes_fts`: an FTS5 table over title and body, `tokenize = 'unicode61 remove_diacritics 2'`, whose row ID is the note's row.
- **Keys:** every key column (title key, target key, path-segment keys, heading keys) is computed by ADR-011's one comparison function, `nameKey` (NFC and lower case), and by nothing else, so the index resolves exactly as the pure resolver does. A test resolves the `links_vault` fixture and the Unicode-equivalence cases through the index and through `NoteLinkResolver` and requires equal answers. Keys are derived data; the stored path and text are never normalized. A change to `nameKey` bumps the derivation version.
- **Versions:** `PRAGMA user_version` holds the schema version. A `meta` row holds the **derivation version**, which is bumped whenever the parser, the link locator, or the heading rules change what the index would contain. Any mismatch in either deletes the index and rebuilds it.

### Ownership and threading

- One long-lived background isolate per open vault owns the only database connection. The UI isolate sends it change events and questions as messages and never calls SQLite.
- Inside it, everything that writes the index (opening, applying an event, reconciling, rebuilding, checking integrity) runs in one serial queue. Questions do not wait in that queue: a long rebuild never holds up quick open.
- Writes are grouped into transactions: one per event, and batches of notes during a rebuild or reconciliation.
- **Answers are given only when they can be trusted** (as built in slice 3): once the index was brought up to date after opening, and while it is not being rebuilt and not dirty. Otherwise the index gives no answer and the app lists notes by walking the folders, so a partial index never makes existing notes look missing. A vault whose index cannot start at all opens the same way.

### Keeping the index current

- `SerializedVaultStorage` emits change events **after** an operation has succeeded, also for operations inside its `barrier` (the note service's create, rename, move, and delete):
  - written: the path (as built: no bytes; the indexer reads the file as it is when the event is applied, which makes applying an event idempotent);
  - moved: from and to, for a note or a folder;
  - deleted: a note or a folder;
  - created: a folder.
  The index subscribes to them; widgets do not. Later link rewrites (ADR-011) and sync go through the same storage and are therefore indexed the same way.
- **An index failure never blocks or fails a note write.**
  - The storage call completes and returns its own result before indexing starts.
  - Indexing errors are caught, and the index is marked **dirty**: in memory, and by a marker file beside the database when one can be written.
  - A dirty index is reconciled soon after (with a short backoff), and in any case on the next vault open or app resume.
  - The user sees a non-modal status such as "Search index is being updated" and is never shown a save failure for an index problem.
- **Reconciliation** compares the visible notes on disk with `notes`:
  - new files are indexed and missing ones removed;
  - a file whose size or modification time differs is read and hashed; an equal hash only refreshes the stored time, a different one re-indexes the note. A note is parsed only when its hash changed.
- **Timestamps are hints, not proof.**
  - On every vault open, after the quick pass, a background pass reads and hashes every note. That took 1.5–2.2 s for 5,000 notes in the spike.
  - App resume uses the quick pass only.
  - "Rebuild search index" in the command palette (Windows) always starts from an empty index.
  - A rebuild records itself in the database; a crash during one is seen on the next open, which rebuilds again.

### Changes during a full rebuild

A rebuild or a full reconciliation reads every note, which takes seconds. Notes saved, created, renamed, moved, or deleted in that time must not be lost or overwritten by the older state the rebuild read (owner, 2026-11-19).
- Change events are never dropped while a rebuild runs. As built, they wait in the index's serial queue behind the rebuild.
- After the rebuild's pass, each waiting event is applied by reading the affected files as they are now. A path the rebuild read before the change is therefore corrected, one read after it is simply indexed twice, and a path that is gone is removed. Until they are applied, an answer may lack those last changes for a moment; it never comes from a half-built index (see "Ownership and threading").
- Saves never wait for the rebuild: storage completes the write first, and events only queue work for the index isolate.
- Tests drive saves, creations, renames, moves, and deletions at controlled points during a rebuild (before, during, and after the pass reaches the affected note), then compare the index with a fresh rebuild.

### Timings reported separately

Opening an index and checking it are different costs and are measured and reported apart, in diagnostics and in milestone validation:
- **reopen:** opening the database and loading the notes' file states;
- **quick reconciliation:** listing and stat-ing every note and indexing what differs;
- **full reconciliation:** reading and hashing every note;
- **integrity check:** `quick_check` plus the FTS5 check;
- **full rebuild.**

### Recovery

- Any `SqliteException` reporting corruption (`SQLITE_CORRUPT`, `SQLITE_NOTADB`), an unknown schema or derivation version, or a failed integrity check means the index is discarded. The app closes it, deletes the database and its `-wal` and `-shm` files, and rebuilds.
- `PRAGMA quick_check` and the FTS5 `integrity-check` run in the background after a vault opens, at most once per vault per app session. They cost under a second for 5,000 notes in the spike, and they are the only way to catch damage that does not cause errors on its own.
- During a rebuild, backlinks and search say that they may be incomplete. Note editing is unaffected.

### Search semantics (deliberately basic in M4)

As built in slice 5:

- The input goes through `nameKey` (Unicode NFC and lower case), then is split into words of letters, marks, and digits. Each word becomes a quoted prefix term (`"word"*`) and all must match, in the title or the text, so typed FTS syntax (quotes, `*`, `-`, `:`, `NOT`, `OR`) is never interpreted.
- The full-text table holds titles and text in NFC (derived data; notes are never changed). SQLite's tokenizer splits words at combining marks, so without this a decomposed `é` would not match a composed one, and `й` written as `и` plus a breve would read as `и`. Composed and decomposed forms now match either way, as names do.
- Matching ignores case and, as decided for search in the spike, folds Latin accents (`cafe` finds `café`), which names do not; the owner confirmed this difference on 2026-11-20 (search is forgiving, names are exact). ё and е, й and и remain distinct, and compatibility characters (`ﬁ`) are not folded. There is no stemming. Text without spaces (CJK) matches only by prefix of a whole run.
- Order: notes whose title alone contains every word come first; then the rest. Within each group, `bm25` with title hits weighted ten times text hits, then the path, so equal indexes give equal results in equal order.
- A snippet of the text around the first match comes from FTS5 `snippet()`, on one line with the matched words marked. Jumping to the match is not part of M4.
- While the index cannot answer, search gives no results and says so; it never scans the files.

### Tests required by this decision

- An incremental index equals a full rebuild after a scripted sequence of create, edit, rename, move, folder move, and delete, comparing rows and ordered query results.
- Every corruption case of the spike leads to a rebuild with no lost or duplicated notes: garbage header, truncation, scrambled pages, newer version, and derivation-version change.
- Injected index failures (a fake store that throws, a locked database) never fail a note save; they mark the index dirty, and reconciliation repairs it.
- Unicode and Cyrillic search, as in the spike.
- Removing a vault deletes its index folder and layout file; orphaned index folders are deleted on start.
- An integration test opens and queries the index in the app on Windows and Android, so that release builds keep proving SQLite and FTS5 load.

## Reasons

- SQLite gives persistence, transactions, crash safety, integrity checks, and full-text ranking in one proven component. An in-memory index would need all of these built and tested by hand.
- Reopening in milliseconds makes "derived data" cheap to keep, while rebuilding stays simple: delete the files.
- Plain `sqlite3` keeps the schema and queries visible in a few hundred lines, with no code generation, which suits a handful of tables.

## Consequences

- A native library ships with the app: about 1.7 MB per Android ABI and on Windows. The first build of a fresh checkout downloads it from the package's GitHub releases, verified against hashes in the pub package.
- The index takes about twice the size of the notes, because FTS5 stores the body for snippets.
- Russian search has no stemming; CJK search is prefix-only. Both are documented limits, and the `trigram` tokenizer is available if substring search is ever needed.
- A physical arm64 device and very large vaults are not yet validated. That is the same open item as M1–M3.5, to be closed before release.
