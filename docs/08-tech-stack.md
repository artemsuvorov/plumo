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

Separate parsing from rendering and editing.

Candidates to evaluate:
- `markdown` (Dart parser) for parsing into a traversable representation.
- `flutter_markdown_plus` or another maintained Flutter renderer for preview.
- A source editor can initially be a carefully implemented text editor widget with a controller, find support, and syntax highlighting; do not assume a renderer package also provides a production-quality editor.
- `flutter_md` and `flutter_smooth_markdown` are newer packages advertising richer rendering/editor features; evaluate quality, API stability, accessibility, selection, and licensing before adopting.

Key requirement: the app must preserve raw Markdown source. Wiki-link parsing and link resolution may be implemented as a small extension or preprocessing/AST layer. Do not convert note contents into a proprietary block format.

## File access

- Windows: `dart:io` and `path` are natural candidates, with a native directory picker package as needed.
- Android: Storage Access Framework support is required for user-selected directories. Candidate package `saf` advertises persisted directory permissions, recursive listing, and file read/write operations. Evaluate it with real-device tests and verify whether the selected Git implementation can operate on its storage model.
- `path_provider` is useful for app-owned directories, caches, and local metadata, but its Android “documents” location is app-private; it does not automatically provide access to arbitrary user folders.

Do not design around raw `File(path)` as the only storage contract.

## Git implementation candidates

- `git2dart`: current package documentation describes Dart bindings over libgit2 via FFI and advertises Windows and Android support. Candidate for a native app. Validate platform initialization, supported CPU architectures, TLS/runtime dependencies, repository operations, release packaging, and real-world merge behavior.
- `git_dart`: pure-Dart Git implementation advertising clone/fetch/push and browser support. Candidate for cross-platform simplicity, but evaluate maturity, protocol coverage, performance, interoperability, and merge/conflict behavior carefully.
- Native `git` executable: possible Windows adapter, but do not assume Git exists on Android; bundling native Git adds maintenance and packaging work.

**Required spike before choosing:** clone a private test repository, commit, fetch, push, handle divergent histories, and verify a conflict on Windows and Android release builds.

## Local index/database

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
