import 'package:material_ui/material_ui.dart';

import 'plumo_metrics.dart';

/// Bundled font families (D-15). Both are under the SIL Open Font License;
/// the license texts are in `assets/fonts/` and on the licenses page.
abstract final class PlumoFonts {
  static const String interface = 'Inter';
  static const String code = 'JetBrains Mono';
}

TextStyle _style(
  String family,
  double size,
  double lineHeight,
  FontWeight weight, {
  double? letterSpacing,
}) => TextStyle(
  fontFamily: family,
  fontSize: size,
  height: lineHeight / size,
  fontWeight: weight,
  letterSpacing: letterSpacing,
  leadingDistribution: TextLeadingDistribution.even,
);

/// The two type scales: a small, dense one for the interface and a large,
/// airy one for documents. Styles carry no color; widgets add a color role.
///
/// Sizes are at text scale 1.0. Text widgets apply the system text scale.
@immutable
final class PlumoTypography extends ThemeExtension<PlumoTypography> {
  const PlumoTypography._({
    required this.small,
    required this.body,
    required this.label,
    required this.title,
    required this.docBody,
    required this.docHeadings,
    required this.code,
  });

  factory PlumoTypography.forDensity(PlumoDensity density) {
    const String ui = PlumoFonts.interface;
    return PlumoTypography._(
      small: _style(ui, 12, 16, FontWeight.w400),
      body: density.isTouch
          ? _style(ui, 15, 22, FontWeight.w400)
          : _style(ui, 13, 20, FontWeight.w400),
      label: _style(ui, 11, 16, FontWeight.w600, letterSpacing: 0.6),
      title: density.isTouch
          ? _style(ui, 17, 24, FontWeight.w600)
          : _style(ui, 14, 20, FontWeight.w600),
      docBody: _style(ui, 16, 26, FontWeight.w400),
      docHeadings: <TextStyle>[
        _style(ui, 28, 36, FontWeight.w700, letterSpacing: -0.4),
        // The concept asks for 650; the bundled static fonts step by 100.
        _style(ui, 22, 30, FontWeight.w600, letterSpacing: -0.2),
        _style(ui, 18, 26, FontWeight.w600),
        _style(ui, 16, 26, FontWeight.w600),
        _style(ui, 16, 26, FontWeight.w600),
        _style(ui, 16, 26, FontWeight.w600),
      ],
      code: _style(PlumoFonts.code, 14, 22, FontWeight.w400),
    );
  }

  /// `ui.small`: status bar, metadata.
  final TextStyle small;

  /// `ui.body` on desktop, `ui.bodyTouch` on touch: rows, tabs, menus.
  final TextStyle body;

  /// `ui.label`: section labels, shown in capitals.
  final TextStyle label;

  /// `ui.title`: dialog, panel, and bar titles.
  final TextStyle title;

  /// `doc.body`: document text.
  final TextStyle docBody;

  /// `doc.h1` to `doc.h6`.
  final List<TextStyle> docHeadings;

  /// `doc.code`: code blocks, inline code, Source mode.
  final TextStyle code;

  static PlumoTypography of(BuildContext context) =>
      Theme.of(context).extension<PlumoTypography>()!;

  @override
  PlumoTypography copyWith() => this;

  @override
  PlumoTypography lerp(PlumoTypography? other, double t) =>
      t < 0.5 || other == null ? this : other;
}
