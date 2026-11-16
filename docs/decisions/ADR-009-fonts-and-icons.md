# ADR-009: Bundled fonts and one outline icon set

- Status: Accepted
- Date: 2026-11-16
- Resolves: D-15 in `docs/12-open-decisions.md`

## Context

M3.5 gives the app its own look (`docs/17-visual-design-and-workspace.md`). Platform default fonts differ between Windows (Segoe UI) and Android (Roboto), so the same token sizes would look different on each, and the document type scale was designed around one family. The concept also asks for one consistent outline icon family.

The owner approved the M3.5 plan on 2026-11-16 with two conditions for this decision: verify whether `material_ui` provides Material Symbols, and include the font licenses when bundling.

## Decision

### Fonts

Bundle two families under `assets/fonts/`, declared in `pubspec.yaml`:

| Family | Version and source | Files | License |
|---|---|---|---|
| Inter | 4.1, `github.com/rsms/inter` release `Inter-4.1.zip` | Regular, Italic, Medium, SemiBold, Bold, BoldItalic (static TTF) | SIL Open Font License 1.1, `assets/fonts/inter/LICENSE.txt` |
| JetBrains Mono | 2.304, `github.com/JetBrains/JetBrainsMono` release `JetBrainsMono-2.304.zip` | Regular, Italic, Bold (static TTF) | SIL Open Font License 1.1, `assets/fonts/jetbrains_mono/OFL.txt` |

- About 3.3 MB of font files per build.
- The license texts are bundled as assets and registered with Flutter's `LicenseRegistry`, so they appear on the licenses page (Settings, About, Licenses). The OFL allows bundling with software; the fonts are not sold on their own and keep their names.
- Static weights rather than the variable fonts: weight selection by `FontWeight` is reliable across platforms with static files. The concept's 650 weight for `doc.h2` becomes 600.

### Icons

- Verified in `material_ui` 1.11.0: it ships the classic `MaterialIcons` font (with `_outlined`, `_rounded`, and `_sharp` variants), not Material Symbols.
- Use the outlined variants of that font. No icon package is added.
- Every icon is reached through `PlumoIcons` (`lib/design/plumo_icons.dart`), named by meaning. `test/design/token_usage_test.dart` fails if a feature names an `Icons.` value directly. Replacing the set later (for example with a Lucide or Phosphor package, which would need approval as a dependency) changes that one file.

## Consequences

- Windows and Android render the same type.
- Text in scripts Inter does not cover (CJK, for example) falls back to the platform fonts; Inter covers Latin, Greek, and Cyrillic.
- The outlined Material Icons have a heavier, less uniform stroke than the 1.5 px the concept asks for. Accepted for now; revisit only if it is visibly out of place.
- Widget tests do not load the bundled fonts by default and draw text with the test font; layout tests remain meaningful, but they do not measure Inter's exact widths.
