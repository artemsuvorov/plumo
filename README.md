# Plumo

A local-first Markdown knowledge base for Windows and Android, built with Flutter from one codebase. Your notes stay ordinary `.md` files you own.

## What sets it apart

- **Plain files, untouched.** Notes are `.md` files in folders you can open with any editor. Plumo adds nothing to them: encoding, line endings, and byte-order marks are kept byte for byte, and viewing a note never rewrites it.
- **Offline, no account.** Everything works without a network or a sign-in.
- **Three views of one file.** Source, Live Preview (styled while you type), and Reading. Switch with Ctrl+E.
- **Wiki links that tell the truth.** `[[links]]` show whether they lead to one note, several, or none. Plumo never guesses between duplicates; it asks. Links can point to headings, and a missing note is created only when you choose.
- **`[[` suggestions.** Type `[[` for matching notes. The link written is checked against the files first, so it always leads to the note you picked.
- **Backlinks.** See every note that links to the current one, with the surrounding text.
- **Safe link updates.** Renaming or moving a note offers to fix the links it broke. You get a preview first, an undo afterwards, and recovery if the app is interrupted midway; edited notes are never overwritten.
- **Fast search.** Full-text search over titles and text from a local SQLite index, and find-in-note with Ctrl+F. Case and Unicode forms are handled properly, Cyrillic included.
- **Never loses your edits.** Autosave with a visible state; if a file changes on disk while you have unsaved edits, you choose which version to keep.
- **A real workspace on Windows.** Tabs, split views, a backlinks panel, a command palette, and keyboard shortcuts throughout.

## Not yet

Synchronization, tags and front matter, images and attachments, a trash (deleting is permanent, after a confirmation), and export or backup on Android, where vaults live in app-private storage. Progress by milestone is in [`docs/09-milestones.md`](docs/09-milestones.md).

## Getting started

Requires Flutter 3.50.0 (Dart 3.14), Visual Studio with "Desktop development with C++" for Windows, the Android SDK with JDK 17 for Android, and Python 3 with [`pre-commit`](https://pre-commit.com/).

```
git config core.autocrlf false
pip install pre-commit
pre-commit install
flutter pub get

flutter run -d windows
flutter run -d <android-device-id>
```

Checks (as in CI):

```
dart format --output=none --set-exit-if-changed lib test integration_test
flutter analyze
flutter test
flutter test integration_test -d windows
pre-commit run --all-files
```

If an Android build fails on Windows with "Could not close incremental caches", the project and the pub cache are on different drives: add `kotlin.incremental=false` to `%USERPROFILE%\.gradle\gradle.properties`.

Architecture, decisions, and contribution guidance are in [`CLAUDE.md`](CLAUDE.md) and [`docs/`](docs/).

## License

MIT. See [`LICENSE`](LICENSE).
