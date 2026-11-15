# Plumo

A local-first, cross-platform Markdown note-taking application. The initial targets are Windows and Android, with a shared Flutter/Dart codebase and built-in synchronization.

## Status

Early development. The app is usable for local notes on Windows and Android; search, internal links, and synchronization are not built yet. Progress by milestone is in [`docs/09-milestones.md`](docs/09-milestones.md).

## Features

What works today:

- **Vaults.** Create vaults, reopen recent ones, and on Windows register an existing folder. Notes are ordinary `.md` files; the app adds nothing to a vault folder.
- **Notes and folders.** Browse, create, rename, move, and delete notes and folders. Names follow one portable rule set on both platforms.
- **Three ways to view a note**, all over the same unchanged file:
  - **Source:** the raw Markdown with light syntax coloring.
  - **Live Preview:** editable text with headings, bold, italics, code, and links styled inline. Syntax markers stay visible but faded.
  - **Reading:** the rendered note, read-only, with selectable text.

  Switch with the Read/Edit button, the view menu, or Ctrl+E.
- **Markdown.** CommonMark plus GitHub tables, strikethrough, task lists, and autolinks. Anything unsupported (raw HTML, footnotes, LaTeX) is shown as the text you wrote and is never removed from the file. The full table is under "Supported Markdown" in [`docs/05-domain-and-filesystem.md`](docs/05-domain-and-filesystem.md).
- **External links.** In Reading mode, web (`http`, `https`) and email (`mailto`) links open in the system browser or mail app. Every other kind of link is explained instead of opened.
- **Autosave.** Edits are saved automatically, with a visible save state. A file's encoding, line endings, and byte-order mark are kept; viewing a note never rewrites it.
- **External changes.** If a note changes on disk while you have unsaved edits, nothing is overwritten: you choose between your version and the one on disk.
- **Offline.** No account and no network are needed.

Not yet:

- Links between notes (`[[wiki links]]` and relative links), backlinks, tags, and search.
- Synchronization and account connection.
- Images and attachments; an image shows as its description.
- Hiding syntax markers, clickable checkboxes, and rendered tables while editing.
- Tabs, split views, themes, and the planned visual design.
- A trash: deleting a note or folder is permanent, after a confirmation.
- Export or backup on Android, where vaults live in app-private storage and are removed with the app.

## Project goals

- Store notes as ordinary Markdown files in user-controlled vaults.
- Support multiple vaults, folders, search, tags, internal links, backlinks, and external links.
- Work offline and keep local editing independent of synchronization availability.
- Provide built-in synchronization, initially targeting Git-backed remote repositories.
- Minimize user-visible merge conflicts while preserving all user data when automatic merging is unsafe.
- Keep storage, synchronization, authentication, and UI concerns decoupled.

## Platforms

- Windows
- Android

Other platforms may be considered later. A web application is not an initial target.

## Technology

- Flutter
- Dart

See [`CLAUDE.md`](CLAUDE.md) and the [`docs/`](docs/) directory for the current product direction, architecture guidance, development milestones, and recorded decisions. These documents are guidance; the implementation and tested behavior are the operational source of truth.

## Getting started

Prerequisites:

- Flutter 3.50.0 (stable) with Dart 3.14; CI pins the same version.
- Windows builds: Visual Studio with the "Desktop development with C++" workload.
- Android builds: Android SDK and JDK 17.
- Python 3 and [`pre-commit`](https://pre-commit.com/) for the repository hooks.

One-time setup after cloning:

```
git config core.autocrlf false
pip install pre-commit
pre-commit install
flutter pub get
```

Quality checks (the same commands run in CI):

```
dart format --output=none --set-exit-if-changed lib test integration_test
flutter analyze
flutter test
pre-commit run --all-files
```

Integration tests on a real target (CI runs them on Windows and on an Android emulator; run both before completing a milestone):

```
flutter test integration_test -d windows
flutter test integration_test -d <android-device-id>
```

Run and build:

```
flutter run -d windows
flutter run -d <android-device-id>

flutter build windows --debug
flutter build windows --release
flutter build apk --debug
flutter build apk --release
```

Release APKs are currently signed with the debug key; a real signing configuration will be added before distribution.

### Windows: Android build fails with "Could not close incremental caches"

This happens when the project and the pub cache (`%LOCALAPPDATA%\Pub\Cache`) are on different drives: Kotlin's incremental compilation cannot handle plugin sources and build output on different drive roots. It depends on the machine, not the project, so the fix stays local. Add this to your user-level `%USERPROFILE%\.gradle\gradle.properties`:

```
kotlin.incremental=false
```

Alternatively, move the project or the pub cache (`PUB_CACHE`) onto the same drive.

## Development

Contributions and implementation should follow the project's architecture, testing, and milestone guidance in `CLAUDE.md` and `docs/`.

## License

This project is licensed under the MIT License. See [`LICENSE`](LICENSE) for details.
