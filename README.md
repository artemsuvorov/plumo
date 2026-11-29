<div align="center">

# Plumo

**Your notes. Plain Markdown. Everywhere you are.**

A local-first knowledge base for Windows and Android.<br>
Notes stay ordinary `.md` files you own, work offline, and sync with a private GitHub repository from inside the app.

[![Flutter CI](https://github.com/artemsuvorov/plumo/actions/workflows/ci.yaml/badge.svg?branch=master)](https://github.com/artemsuvorov/plumo/actions/workflows/ci.yaml)
![Platforms](https://img.shields.io/badge/platforms-Windows%20%7C%20Android-6A4BC4)
![Built with Flutter](https://img.shields.io/badge/built%20with-Flutter-02569B?logo=flutter&logoColor=white)
[![License: MIT](https://img.shields.io/badge/license-MIT-2E7D4F)](LICENSE)

[Features](#features) · [Sync](#sync-without-the-git) · [Status](#status) · [Getting started](#getting-started) · [Docs](docs/)

</div>

---

## Why Plumo

> Your notes should outlive any app, including this one.

- 📄 **Plain files.** Every note is a `.md` file in a folder you can open with any editor.
- ✈️ **Offline first.** No account and no network needed to read or write.
- 🔒 **Yours.** Sync goes to *your* private repository. No Plumo server, no lock-in.
- 🧩 **No extras to install.** Sync is built in, with no Git client and no other sync app.

## Features

<table>
<tr>
<td valign="top" width="50%">

### ✍️ Write

- Source, Live Preview, and Reading modes
- Autosave you can see
- Never overwrites a note you're editing
- Byte-for-byte safe: encoding and line endings kept
- Front matter preserved untouched

</td>
<td valign="top" width="50%">

### 🔗 Connect

- `[[Wiki links]]`, to notes or headings
- `[[` suggestions as you type
- Backlinks with context
- Link updates on rename, with preview and undo
- `#tags` and front-matter tags

</td>
</tr>
<tr>
<td valign="top">

### 🔎 Find

- Fast full-text search
- Find notes by tag
- Find in note (Ctrl+F)
- Unicode-aware, Cyrillic included

</td>
<td valign="top">

### 🗂️ Organize

- Multiple vaults
- Folders, rename, move
- Tabs and split views on Windows
- Command palette and shortcuts
- Screen-by-screen layout on Android

</td>
</tr>
</table>

## Sync without the Git

Plumo syncs through GitHub, and keeps Git out of sight.

- 🔑 **Connect once**, through GitHub's own sign-in page. No passwords or tokens to paste.
- 📦 **One private repository per vault**, created for you in one step
- 📥 **Get a vault** onto a new device, or reopen one you removed
- 🔄 **Sync now**, **Check now**: statuses that always say *when*
- 🤝 **Conflicts keep both versions.** You choose, nothing is lost.
- 🛡️ **Safety guards**: confirmation before mass deletions; one vault per repository on a device

Sync is manual for now: you choose when to sync.

## Status

Plumo is in active development and not yet released.

| | |
|---|---|
| ✅ **Ready** | Vaults and notes · Markdown editing · links and backlinks · search · tags · GitHub sync |
| 🛠️ **Next** | Automatic sync · UI/UX redesign · a trash for deleted notes · hardening on real Android hardware |
| 🗺️ **Later** | Attachment sync · export and backup on Android · graph view |

Today, attachments stay on the device where they were added, and deleting a note is permanent after a confirmation. Progress by milestone is in [`docs/09-milestones.md`](docs/09-milestones.md).

## Getting started

<details>
<summary><b>Build from source</b></summary>

<br>

Requires Flutter 3.50.0 (Dart 3.14), Visual Studio with "Desktop development with C++" for Windows, the Android SDK with JDK 17 for Android, and Python 3 with [`pre-commit`](https://pre-commit.com/).

```
git config core.autocrlf false
pip install pre-commit
pre-commit install
flutter pub get

flutter run -d windows
flutter run -d <android-device-id>
```

GitHub sync needs a GitHub App's public client ID and slug at build time; no secret is ever built in:

```
flutter run -d windows --dart-define=PLUMO_GITHUB_CLIENT_ID=<client id> --dart-define=PLUMO_GITHUB_APP_SLUG=<app slug>
```

If an Android build fails on Windows with "Could not close incremental caches", the project and the pub cache are on different drives: add `kotlin.incremental=false` to `%USERPROFILE%\.gradle\gradle.properties`.

</details>

<details>
<summary><b>Run the checks (as in CI)</b></summary>

<br>

```
dart format --output=none --set-exit-if-changed lib test integration_test
flutter analyze
flutter test
flutter test integration_test -d windows
pre-commit run --all-files
```

The M7 end-to-end suite runs the whole app against a fake GitHub and local Git repositories, with no network:

```
flutter test integration_test/m7_sync_e2e_test.dart -d windows
```

</details>

## Under the hood

- **Flutter**, one codebase for Windows and Android
- **libgit2** via `git2dart`, on a worker isolate
- **SQLite** for search and link indexes, always rebuildable from your files
- Platform secure storage for credentials: Windows Credential Manager, Android Keystore

Architecture and decisions: [`docs/`](docs/) and [`CLAUDE.md`](CLAUDE.md).

## License

[MIT](LICENSE)
