# 08 — Technology Stack and Library Candidates

This is a starting recommendation, not a permanent bill of materials. Verify current versions, maintenance, licenses, platform support, and release-build behavior before adding packages. Prefer fewer dependencies.

## Core stack

| Concern | Direction | Confidence |
|---|---|---|
| Language | Dart | Settled |
| UI/framework | Flutter | Settled |
| Desktop target | Windows | Settled |
| Mobile target | Android | Settled |
| Note format | UTF-8 Markdown files | Settled |
| Local content storage | Platform-aware filesystem/document storage adapter | Settled concept; implementation open |
| Search/index metadata | SQLite-backed local index may be appropriate | Provisional |
| Sync protocol | Git first | Strong preference; validate implementation |
| First hosting provider | GitHub | Strong preference |
| Web build | Not in initial scope | Settled for MVP |

## Flutter architecture approach

Follow the practical parts of the official Flutter architecture guidance:
- separate UI and data layers
- views and view models/controllers
- repositories as application-facing data sources
- services for external/platform operations
- dependency injection
- unidirectional data flow

Do not create a deep Clean Architecture stack with dozens of use-case classes unless complexity justifies it. A feature-oriented structure is likely a good fit.

## State management and navigation

Candidates:
- Flutter SDK `ChangeNotifier`/`Listenable` for a simple baseline.
- `provider` for dependency injection/state exposure, aligned with Flutter guidance.
- `riverpod` as an alternative if the owner prefers its explicit dependency/state model; choose one deliberately rather than mixing state systems.
- `go_router` for navigation if routing complexity warrants it.

Keep state management replaceable at the feature layer. Do not let state-management package types leak into domain models.

## Markdown

Separate parsing from rendering and editing. M3 needs three things that no single package provides well: a parsed model the app can reuse (links, headings, tags), a read-only renderer, and an editor that renders formatting while the user types.

Key requirement: the app must preserve raw Markdown source. Wiki-link parsing and link resolution may be implemented as a small extension or preprocessing/AST layer. Do not convert note contents into a proprietary block format.

**Decided (ADR-008, 2026-11-16):** option B for Reading and option 1 for editing, after the M3.0 spike (`docs/spikes/M3-markdown-rendering-and-editing.md`). `markdown` and `url_launcher` are dependencies. The comparison below is kept as the record of why. Package facts were read from pub.dev on 2026-11-15; re-check before adding anything.

### Reading mode: renderer package or parser plus own widgets

| | A. Renderer package (`flutter_markdown_plus` 1.0.12) | B. `markdown` 7.3.1 parser + own Flutter widgets |
|---|---|---|
| What it is | Continuation of Google's discontinued `flutter_markdown`, maintained by Foresight Mobile. Built on `markdown`. BSD-3-Clause. | The Dart team's parser (CommonMark and GFM: tables, strikethrough, task lists, autolinks; footnotes and alerts as opt-in syntaxes). Pure Dart, BSD-3-Clause. The widgets are ours. |
| Time to a first preview | Days. | One to two weeks for the block and inline set in M3. |
| Maintenance | Theirs, plus our adaptation to their releases. | Ours; about fifteen node types, changed only when we want to. |
| Styling control | `MarkdownStyleSheet` plus per-tag builders. Good for colors and text styles; layout of lists, tables, and block spacing is partly fixed. | Complete. Every block is a widget we wrote against the M3.5 tokens. |
| Custom syntax (wiki links, tags, callouts) | Possible through `markdown` syntaxes and builders; inline builders have had bugs with nested spans. | Same parser extensions, rendered by our own code. |
| Reusable model for M4 (links, headings, backlinks, outline) | The package parses internally and does not hand the tree to the app; indexing would parse a second time through a separate path. | One parse result serves rendering and indexing. |
| `material_ui` fit on Flutter 3.50 | Does not depend on `material_ui`; its default styles come from the Material theme, so it is tied to the `package:flutter/material.dart` library that 3.50 deprecates. Verified in the spike: inside a dark `material_ui` app its theme lookup returns the fallback light theme, so every style must be passed explicitly. | No Material coupling beyond our own widgets. |
| Large notes | Lazy building and cross-block selection are not documented. | We build blocks lazily in a list; selection through `SelectionArea`. |
| Windows and Android | Supported. | Pure Dart parser; our widgets are ordinary Flutter. |
| Risk | Customization ceiling reached in M3.5 or M4, then a rewrite. | More code and tests up front. |

Other renderers looked at and not recommended: `gpt_markdown` (built for streaming AI output; brings LaTeX, SVG, and HTTP dependencies; it is the only one that already depends on `material_ui`), `markdown_widget` (last release about 18 months ago; pulls in `url_launcher`, highlighting, and scroll packages), `flutter_md` (own parser and custom render objects, pre-1.0 with breaking migrations).

**Recommendation: B.** Plumo is a knowledge base, not a document viewer: M4 needs the parsed tree for wiki links, backlinks, and headings, and M3.5 needs full control over document typography. A is faster for the first week and slower for every milestone after it. The cost of B is bounded because raw HTML, LaTeX, diagrams, and images are out of scope for M3.

The parser sits behind an adapter that produces an app-owned document model, so `markdown` types do not reach widgets, view models, or the index. That keeps the parser replaceable.

Known limitation to plan around: `markdown` produces an HTML-oriented tree and its nodes are not documented to carry source offsets. Reading mode does not need them. Live Preview and "jump from preview to source" do, which is one reason Live Preview is a separate decision.

### Live Preview: a separate problem

Neither option above gives inline rendering while editing. Flutter's `EditableText` draws one span tree for the text it edits; a controller can style ranges but cannot remove characters or insert widgets without breaking the mapping between what is drawn and what is stored. The candidates (D-14):

| | 1. Styled source in the standard text field | 2. `live_markdown_editor` 0.11.0 | 3. Own editor widget |
|---|---|---|---|
| What it is | A `TextEditingController` that styles Markdown ranges; markers are dimmed, and collapsed away from the caret where that proves reliable. | A source-preserving editor with Raw, Live, and Read modes and its own CommonMark parser. MIT. | A custom editable render object with offset mapping. |
| New dependency | None. | Yes, plus its `native_adaptive_toolbox` dependency. | None. |
| Text input, IME, undo, selection | The framework's own, already validated in M2. | Its own; the author lists Android selection as manually tested and Windows as not yet tested. | All ours to build and test. |
| Tables, checkboxes, images inline | No; text styling only. | Yes, per its documentation. | Whatever we build. |
| Maturity | Standard Flutter API. | First changelog entry is from August 2026; unverified publisher; 3 likes; one visible maintainer. | Months of work. |
| Second parser | No, if the styling tokenizer stays small. | Yes: its parser beside `markdown`, with possible disagreements between Live and Reading. | No. |

**Recommendation after the spike:** option 1, styling only a window of lines around the caret (styling a whole large note is too slow). Option 2 is rejected for M3: it does not build for Windows as published, ignores Home and End on both platforms, and is slow on large notes. Do not start option 3 in M3.

What option 1 cannot do: hide markers or render tables, checkboxes, and images while editing. M3's Live Preview is therefore inline styling with dimmed markers. Anything closer to Obsidian needs option 3.

### Dependencies added in M3

| Package | Version seen | Use | Notes |
|---|---|---|---|
| `markdown` | 7.3.1 | Parser behind the Markdown adapter | Pure Dart; needs Dart 3.9 or later, the project is on 3.14. |
| `url_launcher` | 6.3.3 | Opening external links | Flutter team plugin; Android needs `<queries>` manifest entries for the schemes it checks. |

Not proposed for M3: a code-highlighting package (code blocks are monospace only), a LaTeX package, an image-caching package.

### Dependencies added in M4

| Package | Version seen | Use | Notes |
|---|---|---|---|
| `unorm_dart` | 0.3.3 | Unicode NFC in the name match key (ADR-011, section 1a) | Pure Dart, MIT, Unicode 18.0; approved by the owner 2026-11-19. Used only for comparisons, never to rewrite names or text. |

### Dependencies added in the metadata milestone

| Package | Version seen | Use | Notes |
|---|---|---|---|
| `yaml` | 3.1.4 | Reading front matter (ADR-019, section 3) | dart-lang, MIT, pure Dart; approved by the owner 2026-11-22 for read-only parsing. Was already a transitive dependency. Never used to serialize YAML or rewrite a note. Rejects duplicate mapping keys itself. |

### Dependencies added in the data-root milestone

| Package | Version seen | Use | Notes |
|---|---|---|---|
| `ffi` | 2.2.0 | Native memory and UTF-16 strings for `SHGetKnownFolderPath` and `CoTaskMemFree` (ADR-016; data-root decisions in `docs/09-milestones.md`) | dart-lang, BSD-3-Clause, pure Dart; approved by the owner 2026-11-28. Was already a transitive dependency. Used only in `win32_known_folders.dart`. |

A source editor can remain the standard text field with a controller; do not assume a renderer package also provides a production-quality editor.

## File access

- Windows: `dart:io` and `path` are natural candidates, with a native directory picker package as needed.
- Android: vaults live in app-private storage (ADR-007), so `dart:io` works there too. No SAF package is needed for the MVP.
- `path_provider`: `getApplicationDocumentsDirectory()` is the root for vaults and Markdown files; `getApplicationSupportDirectory()` is the root for app-managed metadata, indexes, and caches.
- Windows directory picker: `file_selector` (Flutter team package) for registering an existing folder.

Do not design around raw `File(path)` as the only storage contract.

## Git implementation candidates

- **Decided (ADR-014, 2026-11-22):** git2dart with git2dart_binaries, pinned. The notes below are from before M5.
- `git2dart`: current package documentation describes Dart bindings over libgit2 via FFI and advertises Windows and Android support. Candidate for a native app. Validate platform initialization, supported CPU architectures, TLS/runtime dependencies, repository operations, release packaging, and real-world merge behavior.
- `git_dart`: pure-Dart Git implementation advertising clone/fetch/push and browser support. Candidate for cross-platform simplicity, but evaluate maturity, protocol coverage, performance, interoperability, and merge/conflict behavior carefully.
- Native `git` executable: possible Windows adapter, but do not assume Git exists on Android; bundling native Git adds maintenance and packaging work.

**Required spike before choosing:** clone a private test repository, commit, fetch, push, handle divergent histories, and verify a conflict on Windows and Android release builds.

## Local index/database

**Decided in ADR-012 after the M4 spike:** `package:sqlite3` (bundled SQLite with FTS5) without Drift, one index per vault in app support storage, owned by a background isolate. The original notes are kept below for context.

Candidate: `drift` over SQLite. It provides typed queries, migrations, and an FTS5 extension for full-text search. Use it only for derived data and application metadata. Keep Markdown files as canonical.

A simpler direct SQLite layer may be adequate if the project needs only a few tables. Do not add Drift just because it is popular; compare complexity against the expected index schema.

## Authentication and secure storage

- Use external-browser OAuth authorization, not a password form or embedded credential capture.
- Native public clients must not contain a client secret.
- Use PKCE if supported by the provider/app registration flow.
- Evaluate a Flutter OAuth package only after confirming callback support on Windows and Android, support for secure system-browser flows, PKCE, and token refresh.
- Use platform-secure credential storage (Windows credential protection / Android Keystore-backed plugin). Store tokens separately from vaults and Git working trees.

The Git credential callback should request a token from the account service without exposing it to UI or logs.

## Other likely utilities

Potential small dependencies (verify current fit before adding):
- `path` for normalized relative path operations.
- `uuid` for stable app-generated IDs if needed.
- `collection` for common collection helpers.
- `intl` for locale-aware dates and formatting.
- `flutter_lints` for static analysis baseline.
- A secure-storage plugin for token persistence.
- A URL launcher package or platform API wrapper for external links and browser auth.

Do not add everything at project initialization. Add a package when a concrete feature needs it.

## Web considerations

Flutter has a web target, and a pure-Dart Git package may advertise browser support. That does not remove browser filesystem restrictions or make a browser behave like a native local-file application. Web delivery would require a separate decision about browser-managed storage, server-backed sync, or a constrained File System Access API model. Keep web out of the MVP and avoid baking browser assumptions into the native architecture.

## Dependency acceptance checklist

Before adopting a package, verify:
1. Active maintenance and issue/PR health.
2. License compatible with intended distribution.
3. Windows and Android support for the exact feature needed.
4. Release builds, not only debug/example builds.
5. Android minimum SDK / ABI coverage.
6. Error handling and cancellation APIs.
7. Data ownership/security implications.
8. Escape hatch if the dependency is abandoned or insufficient.
