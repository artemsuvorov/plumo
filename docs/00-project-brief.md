# 00 — Project Brief

## One-sentence description

A local-first, cross-platform Markdown knowledge base for Windows and Android, with plain-file notes, Obsidian-like linking and search, and synchronization built into the application.

## Why this project exists

The owner likes the core ideas of Obsidian and Notion but wants a workflow that is straightforward across a Windows PC and an Android phone. The essential frustration is synchronization: a user should not need to install and configure a separate synchronization utility on every device, manually create infrastructure for each new device, or depend on a paid proprietary note-hosting service.

The project should provide the useful subset of a mature personal knowledge-management app without attempting to reproduce its full feature ecosystem.

## Product promise

- Install the application on a supported device.
- Create a vault or open an existing one.
- Write and organize ordinary Markdown files.
- Link notes together and navigate backlinks.
- Search notes.
- Enable built-in synchronization with a short, understandable setup flow.
- Continue reading and editing offline; synchronize when connected.

## Target users

Initial target: the project owner, a technically experienced developer who wants a reliable personal tool. Do not optimize the first version for teams, enterprise administration, public sharing, or a large plugin marketplace.

The application should nevertheless be understandable to a technically literate non-Git user. Git is an implementation detail and should not dominate the UI.

## Target platforms

**Initial release:**
- Windows desktop.
- Android mobile.

**Potential later targets:** macOS and Linux, subject to build/test effort and package support.

**Web:** not part of the initial release. Flutter can target web, but this product's requirement to work with user-owned local directories and embedded Git creates browser-specific storage and permission constraints. A web target may require a separate storage/sync deployment model; do not compromise the native local-first design to chase web support prematurely.

## Technology direction

- Flutter for UI and cross-platform application delivery.
- Dart for application and domain code.
- Markdown files as canonical note content.
- Local filesystem/document-provider storage behind a platform-aware adapter.
- A small local database may hold rebuildable indexes and app metadata, not canonical note content.
- Git is the preferred first synchronization backend, subject to an early cross-platform technical spike.
- GitHub is the preferred first hosting/provider integration; GitLab or self-hosted providers may follow.

## Core product boundaries

The product is a note editor and personal knowledge base, not:
- A clone of all Obsidian features.
- A Notion-style server-first workspace.
- A collaborative word processor.
- A plugin platform.
- A general-purpose file manager.
- A cloud storage company.

## Success criteria

The project is successful when the owner can use it daily on Windows and Android to manage the same collection of notes with minimal friction, trust the synchronization behavior, and retain direct ownership of the underlying files.

The quality bar is not “as many features as Obsidian.” It is “the essential workflow is reliable enough that the owner stops needing another note app.”

## Scope and schedule assumptions

This is a solo side project. The owner is an experienced professional C++ programmer but is new to Flutter/Dart. Estimates should be expressed in ranges and revised after vertical-slice prototypes. The riskiest areas are likely Android folder access, native Git integration, OAuth callback handling, and conflict UX—not basic CRUD screens.
