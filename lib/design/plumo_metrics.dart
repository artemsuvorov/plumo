import 'package:material_ui/material_ui.dart';

/// The spacing scale. Nothing in between these steps.
abstract final class Space {
  static const double xxs = 2;
  static const double xs = 4;
  static const double s = 8;
  static const double m = 12;
  static const double l = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double xxxl = 48;
}

/// The widest a line of document text may be, for readability.
const double documentMeasure = 720;

/// Corner radii: slightly rounded, nothing is a pill except toggles.
abstract final class Radii {
  /// Rows, chips, inline code.
  static const double row = 4;

  /// Buttons, inputs, tabs.
  static const double control = 6;

  /// Menus and code blocks.
  static const double menu = 8;

  /// Dialogs, the palette, sheets.
  static const double dialog = 12;

  static const BorderRadius rowRadius = BorderRadius.all(Radius.circular(row));
  static const BorderRadius controlRadius = BorderRadius.all(
    Radius.circular(control),
  );
  static const BorderRadius menuRadius = BorderRadius.all(
    Radius.circular(menu),
  );
  static const BorderRadius dialogRadius = BorderRadius.all(
    Radius.circular(dialog),
  );
}

/// Line widths.
abstract final class Strokes {
  /// Hairlines and control outlines.
  static const double hairline = 1;

  /// The keyboard focus ring.
  static const double focus = 2;

  /// The bar beside a block quote.
  static const double quote = 3;
}

/// Durations. Callers go through [of] so that reduced motion is respected.
@immutable
final class PlumoMotion {
  const PlumoMotion._(this.quick, this.panel);

  static const PlumoMotion standard = PlumoMotion._(
    Duration(milliseconds: 120),
    Duration(milliseconds: 180),
  );
  static const PlumoMotion none = PlumoMotion._(Duration.zero, Duration.zero);

  static const Curve curve = Curves.easeInOutCubic;

  /// Hover and selection.
  final Duration quick;

  /// Panels and sheets.
  final Duration panel;

  static PlumoMotion of(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context) ? none : standard;
}

/// Room to leave under scrolling content so that [buttons] floating
/// action buttons, stacked at the bottom, never cover the last row. Grows
/// with the text scale, like the buttons do.
double floatingActionsClearance(BuildContext context, {int buttons = 1}) {
  final PlumoDensity density = PlumoDensity.of(context);
  final double button = MediaQuery.textScalerOf(context)
      .scale(density.controlHeight + Space.s);
  return buttons * button + (buttons - 1) * Space.m + Space.xxl;
}

/// The two densities of the same components: compact for a mouse and a
/// keyboard, comfortable for touch. They are not two designs.
@immutable
final class PlumoDensity extends ThemeExtension<PlumoDensity> {
  const PlumoDensity._({
    required this.isTouch,
    required this.rowHeight,
    required this.controlHeight,
    required this.barHeight,
    required this.tabHeight,
    required this.statusBarHeight,
    required this.iconSize,
    required this.rowPadding,
  });

  /// Windows: rows and buttons 28, tabs 32, icons 16.
  static const PlumoDensity compact = PlumoDensity._(
    isTouch: false,
    rowHeight: 28,
    controlHeight: 28,
    barHeight: 44,
    tabHeight: 32,
    statusBarHeight: 24,
    iconSize: 16,
    rowPadding: Space.m,
  );

  /// Android: rows 48, every target at least 44, icons 20.
  static const PlumoDensity touch = PlumoDensity._(
    isTouch: true,
    rowHeight: 48,
    controlHeight: 44,
    barHeight: 56,
    tabHeight: 44,
    statusBarHeight: 28,
    iconSize: 20,
    rowPadding: Space.l,
  );

  /// The density that suits [platform].
  static PlumoDensity forPlatform(TargetPlatform platform) =>
      switch (platform) {
        TargetPlatform.android || TargetPlatform.iOS => touch,
        _ => compact,
      };

  final bool isTouch;
  final double rowHeight;
  final double controlHeight;

  /// Top bars.
  final double barHeight;
  final double tabHeight;
  final double statusBarHeight;
  final double iconSize;

  /// Horizontal padding inside list rows.
  final double rowPadding;

  static PlumoDensity of(BuildContext context) =>
      Theme.of(context).extension<PlumoDensity>()!;

  @override
  PlumoDensity copyWith() => this;

  @override
  PlumoDensity lerp(PlumoDensity? other, double t) =>
      t < 0.5 || other == null ? this : other;
}
