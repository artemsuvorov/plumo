# 14 — References Checked During Documentation Preparation

These links were checked while preparing the documentation pack (15 November 2026). Package pages and platform guidance evolve; re-check current docs before implementation. The presence of a package here is a candidate, not an endorsement or final dependency decision.

## Flutter and Dart

- Flutter supported deployment platforms: https://docs.flutter.dev/reference/supported-platforms
- Flutter architectural overview: https://docs.flutter.dev/resources/architectural-overview
- Flutter architecture guide: https://docs.flutter.dev/app-architecture/guide
- Flutter architecture recommendations: https://docs.flutter.dev/app-architecture/recommendations
- Flutter file persistence cookbook: https://docs.flutter.dev/cookbook/persistence/reading-writing-files

## Android storage

- Android shared documents and directory access / `ACTION_OPEN_DOCUMENT_TREE`: https://developer.android.com/training/data-storage/shared/documents-files
- Android Storage Access Framework provider guide: https://developer.android.com/guide/topics/providers/document-provider
- Dart/Flutter `saf` package: https://pub.dev/packages/saf

Important: Android SAF gives document-provider/URI-based access and persisted permissions; it is not used for vaults in the MVP (ADR-007).

- Android Auto Backup and data extraction rules: https://developer.android.com/identity/data/autobackup
- `path_provider` package: https://pub.dev/packages/path_provider

## Git merge and conflict semantics

- Git merge behavior and conflict stages: https://git-scm.com/docs/git-merge
- Three-way file merge: https://git-scm.com/docs/git-merge-file
- Git attributes and built-in/custom merge drivers (including the `union` driver's ordering caveat): https://git-scm.com/docs/gitattributes

Important: the built-in `union` driver is not a safe product-level ordering policy. See `docs/16-conflict-resolution.md`.

## Git candidates

- `git2dart`: https://pub.dev/packages/git2dart
- `git2dart` API documentation: https://pub.dev/documentation/git2dart/latest/index.html
- `git2dart_binaries`: https://pub.dev/packages/git2dart_binaries
- `git_dart`: https://pub.dev/packages/git_dart

These packages are evolving. Verify exact releases, license, supported ABIs, release packaging, merge semantics, and maintenance before choosing.

## GitHub authentication and repository APIs

- GitHub OAuth App best practices: https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/best-practices-for-creating-an-oauth-app
- Authorizing OAuth Apps: https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps
- GitHub App user authorization callback URLs: https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/about-the-user-authorization-callback-url
- Repository REST API (create repository for authenticated user): https://docs.github.com/en/rest/repos/repos#create-a-repository-for-the-authenticated-user

Important: native apps are public clients; do not embed a client secret. GitHub's current guidance recommends PKCE for public clients. Repository-creation permissions/scopes must be reviewed before implementing onboarding.

## Testing and development methodology

- Flutter testing overview: https://docs.flutter.dev/testing/overview
- Flutter unit testing: https://docs.flutter.dev/cookbook/testing/unit/introduction
- Flutter integration testing: https://docs.flutter.dev/testing/integration-tests
- Flutter integration testing concepts / native UI automation note: https://docs.flutter.dev/cookbook/testing/integration/introduction
- `mocktail`: https://pub.dev/packages/mocktail
- Patrol: https://pub.dev/packages/patrol

Start with Flutter's built-in testing tools. Treat `mocktail` and Patrol as optional candidates, not mandatory dependencies. Confirm current supported platforms and package maintenance before adopting them.

## Markdown and local index candidates

- Dart `markdown` package: https://pub.dev/packages/markdown
- Flutter Markdown Plus: https://pub.dev/packages/flutter_markdown_plus
- `flutter_md`: https://pub.dev/packages/flutter_md
- Flutter Smooth Markdown: https://pub.dev/packages/flutter_smooth_markdown
- Drift (SQLite): https://pub.dev/packages/drift

Checked on 2026-11-15 for the M3 comparison in `docs/08-tech-stack.md`:

- `markdown` changelog: https://pub.dev/packages/markdown/changelog
- `flutter_markdown_plus` changelog: https://pub.dev/packages/flutter_markdown_plus/changelog
- Foresight Mobile on taking over `flutter_markdown`: https://foresightmobile.com/blog/flutter-markdown-plus-google-handover
- `gpt_markdown`: https://pub.dev/packages/gpt_markdown
- `markdown_widget`: https://pub.dev/packages/markdown_widget
- `live_markdown_editor`: https://pub.dev/packages/live_markdown_editor
- `native_adaptive_toolbox` (dependency of `live_markdown_editor`): https://pub.dev/packages/native_adaptive_toolbox
- `url_launcher`: https://pub.dev/packages/url_launcher
- `material_ui`: https://pub.dev/packages/material_ui
- What's new in Flutter 3.50 (deprecation of `package:flutter/material.dart`): https://flutter.dev/blog/whats-new-in-flutter-3-50

## Visual references

- `docs/refs/obsidian.jpg`: workspace architecture (tabs, tab groups, splits).
- `docs/refs/linear.jpg`: visual polish and compact controls.
- `docs/refs/setapp.jpg`: Craft, document presentation and typography.

Inspect actual editor capabilities independently from renderer capabilities. Rendering Markdown does not automatically provide a good source editor.
