# M4 spike: index and search engine (D-09)

A separate Flutter project. None of its dependencies are Plumo dependencies.
Results and the recommendation are in `docs/spikes/M4-index-and-search.md`;
the decision is ADR-012.

## What is here

- `lib/corpus.dart`: a deterministic synthetic vault (English, Russian,
  a long tail of rare words, duplicate titles, wiki links).
- `lib/sqlite_index.dart`: candidate A, SQLite with an FTS5 table through
  `package:sqlite3` 3.9.1 (no Drift).
- `lib/memory_index.dart`: candidate B, an in-memory inverted index with
  a JSON snapshot of the notes' text.
- `lib/checks.dart`: the checks (availability, Unicode and Cyrillic,
  query escaping, incremental-versus-rebuild consistency, corruption
  recovery, catchable write failures) and the benchmark. Everything runs
  in a background isolate.
- `lib/main.dart`: runs everything once at start-up, shows the report,
  writes `index_spike_report.json` to the app support directory, and
  prints it with a `SPIKE` prefix (visible in logcat in release builds).
- `results/`: the reports of the release runs.

## Running

```
flutter test
flutter build windows --release
build\windows\x64\runner\Release\index_spike.exe
flutter build apk --release
adb install -r build\app\outputs\flutter-apk\app-release.apk
adb logcat -s flutter:I
```

`--dart-define=NOTES=<n>` changes the benchmark size (default 5000).
