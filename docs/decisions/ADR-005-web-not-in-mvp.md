# ADR-005: Do not target web in the initial release

- Status: Accepted for MVP
- Date: 2026-11-15

## Context

The application is designed around user-owned local note files and built-in Git synchronization. Browser filesystem access and background execution differ from desktop/mobile native environments, and a web client may need browser-managed storage or a server-backed model.

## Decision

Target Windows and Android first. Do not include web in the MVP acceptance criteria.

## Consequences

- Architecture should not depend on browser-only APIs.
- Some pure-Dart packages may support web, but this is not a reason to promise a web product.
- A later web version may require a distinct storage adapter and explicit decisions about browser persistence, remote storage, and Git support.
