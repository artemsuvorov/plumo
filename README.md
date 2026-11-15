# Plumo

A local-first, cross-platform Markdown note-taking application. The initial targets are Windows and Android, with a shared Flutter/Dart codebase and built-in synchronization.

## Status

Early development. Features, platform support, and setup instructions will be updated as implementation progresses.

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

Setup instructions and development commands will be added when the application scaffold and required tooling are in place.

## Development

Contributions and implementation should follow the project's architecture, testing, and milestone guidance in `CLAUDE.md` and `docs/`.

## License

This project is licensed under the MIT License. See [`LICENSE`](LICENSE) for details.
