# ADR-001: Use Flutter and Dart for the initial cross-platform application

- Status: Accepted as initial direction
- Date: 2026-11-15

## Context

The initial platforms are Windows and Android. Maintaining two native UIs would duplicate editor, navigation, search, and settings work. The owner is primarily a C++ developer but is comfortable learning another language and has prior experience with JavaScript/React and C#.

## Decision

Use Flutter for the UI and Dart for shared application/domain logic. Target Windows and Android first. Keep platform-specific filesystem, authentication callbacks, secure storage, and native integration behind adapters/plugins.

## Consequences

- Most UI and application logic can be shared.
- Native platform behavior still differs; shared code does not eliminate platform testing.
- Flutter/Dart learning cost is accepted.
- Web is not an initial target; browser storage constraints are not allowed to compromise native behavior.
- Additional platforms can be considered after the core two are stable.

## Revisit when

A critical dependency fails to support both targets, or the UI requires extensive platform-specific code that defeats the shared-code advantage.
