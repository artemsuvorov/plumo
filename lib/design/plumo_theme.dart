import 'package:material_ui/material_ui.dart';

import 'plumo_colors.dart';
import 'plumo_metrics.dart';
import 'plumo_typography.dart';

/// The narrowest a menu is, so short labels still make a target.
const double _menuMinWidth = 180;

/// Width of a floating message on desktop.
const double _snackBarWidth = 480;

/// Builds the app theme from the tokens.
///
/// The tokens are attached as theme extensions for our own widgets, and the
/// `material_ui` component themes are configured from them so that stock
/// widgets (dialogs, menus, fields, buttons, list rows) take the same look:
/// flat, hairline-separated, small radii, one accent, no ripples.
ThemeData buildPlumoTheme(PlumoColors c, {required PlumoDensity density}) {
  final PlumoTypography type = PlumoTypography.forDensity(density);
  final TextStyle body = type.body.copyWith(color: c.text);
  final TextStyle muted = type.small.copyWith(color: c.textMuted);
  final TextStyle button = type.body.copyWith(fontWeight: FontWeight.w500);
  final TextStyle title = type.title.copyWith(color: c.text);
  final BorderSide hairline = BorderSide(color: c.border);
  final BorderSide controlOutline = BorderSide(color: c.controlBorder);
  final BorderSide focusRing = BorderSide(
    color: c.accent,
    width: Strokes.focus,
  );
  final bool touch = density.isTouch;

  final ColorScheme scheme = ColorScheme(
    brightness: c.brightness,
    primary: c.accent,
    onPrimary: c.onAccent,
    primaryContainer: c.selected,
    onPrimaryContainer: c.text,
    secondary: c.textMuted,
    onSecondary: c.canvas,
    secondaryContainer: c.selected,
    onSecondaryContainer: c.text,
    tertiary: c.accent,
    onTertiary: c.onAccent,
    error: c.danger,
    onError: c.canvas,
    errorContainer: c.chrome,
    onErrorContainer: c.text,
    surface: c.canvas,
    onSurface: c.text,
    onSurfaceVariant: c.textMuted,
    surfaceDim: c.chrome,
    surfaceBright: c.raised,
    surfaceContainerLowest: c.raised,
    surfaceContainerLow: c.chrome,
    surfaceContainer: c.chrome,
    surfaceContainerHigh: c.raised,
    surfaceContainerHighest: c.hover,
    surfaceTint: Colors.transparent,
    outline: c.controlBorder,
    outlineVariant: c.border,
    shadow: c.shadow,
    scrim: c.shadow,
    inverseSurface: c.text,
    onInverseSurface: c.canvas,
    inversePrimary: c.accent,
  );

  // Hover and press tints instead of ripples; keyboard focus gets a ring.
  WidgetStateProperty<Color?> overlay() =>
      WidgetStateProperty.resolveWith((Set<WidgetState> states) {
        if (states.contains(WidgetState.pressed)) {
          return c.selected;
        }
        if (states.contains(WidgetState.hovered)) {
          return c.hover;
        }
        return null;
      });
  WidgetStateProperty<BorderSide?> side(BorderSide? normal) =>
      WidgetStateProperty.resolveWith(
        (Set<WidgetState> states) =>
            states.contains(WidgetState.focused) ? focusRing : normal,
      );
  final Size minimumButton = Size(density.controlHeight, density.controlHeight);
  const RoundedRectangleBorder controlShape = RoundedRectangleBorder(
    borderRadius: Radii.controlRadius,
  );
  const EdgeInsets buttonPadding = EdgeInsets.symmetric(horizontal: Space.m);

  ButtonStyle buttonStyle({
    Color? foreground,
    Color? background,
    BorderSide? outline,
  }) => ButtonStyle(
    textStyle: WidgetStatePropertyAll<TextStyle>(button),
    foregroundColor: foreground == null
        ? null
        : WidgetStatePropertyAll<Color>(foreground),
    backgroundColor: background == null
        ? null
        : WidgetStatePropertyAll<Color>(background),
    overlayColor: overlay(),
    side: side(outline),
    shape: const WidgetStatePropertyAll<OutlinedBorder>(controlShape),
    minimumSize: WidgetStatePropertyAll<Size>(minimumButton),
    padding: const WidgetStatePropertyAll<EdgeInsets>(buttonPadding),
    elevation: const WidgetStatePropertyAll<double>(0),
    splashFactory: NoSplash.splashFactory,
    visualDensity: touch ? VisualDensity.standard : VisualDensity.compact,
    tapTargetSize: touch
        ? MaterialTapTargetSize.padded
        : MaterialTapTargetSize.shrinkWrap,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: c.brightness,
    colorScheme: scheme,
    fontFamily: PlumoFonts.interface,
    visualDensity: touch ? VisualDensity.standard : VisualDensity.compact,
    materialTapTargetSize: touch
        ? MaterialTapTargetSize.padded
        : MaterialTapTargetSize.shrinkWrap,
    splashFactory: NoSplash.splashFactory,
    scaffoldBackgroundColor: c.canvas,
    canvasColor: c.canvas,
    dividerColor: c.border,
    hoverColor: c.hover,
    highlightColor: c.selected,
    focusColor: c.selected,
    splashColor: Colors.transparent,
    extensions: <ThemeExtension<dynamic>>[c, type, density],
    textTheme: TextTheme(
      displayLarge: title,
      displayMedium: title,
      displaySmall: title,
      headlineLarge: title,
      headlineMedium: title,
      headlineSmall: title,
      titleLarge: title,
      titleMedium: body.copyWith(fontWeight: FontWeight.w500),
      titleSmall: body.copyWith(fontWeight: FontWeight.w500),
      bodyLarge: body,
      bodyMedium: body,
      bodySmall: muted,
      labelLarge: button.copyWith(color: c.text),
      labelMedium: type.small.copyWith(color: c.text),
      labelSmall: type.small.copyWith(color: c.textMuted),
    ),
    iconTheme: IconThemeData(color: c.textMuted, size: density.iconSize),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: c.accent,
      selectionColor: c.accent.withValues(alpha: 0.28),
      selectionHandleColor: c.accent,
    ),
    appBarTheme: AppBarThemeData(
      backgroundColor: c.canvas,
      foregroundColor: c.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      toolbarHeight: density.barHeight,
      titleSpacing: touch ? Space.l : Space.m,
      titleTextStyle: title,
      // Icons at the end of a bar keep a margin from the edge.
      actionsPadding: const EdgeInsets.only(right: Space.xs),
      iconTheme: IconThemeData(color: c.text, size: density.iconSize + 4),
      actionsIconTheme: IconThemeData(
        color: c.textMuted,
        size: density.iconSize + 2,
      ),
      shape: Border(bottom: hairline),
    ),
    listTileTheme: ListTileThemeData(
      dense: !touch,
      minTileHeight: density.rowHeight,
      contentPadding: EdgeInsets.symmetric(horizontal: density.rowPadding),
      horizontalTitleGap: touch ? Space.l : Space.s,
      minLeadingWidth: density.iconSize,
      iconColor: c.textMuted,
      textColor: c.text,
      titleTextStyle: body,
      subtitleTextStyle: muted,
      selectedColor: c.text,
      selectedTileColor: c.selected,
      shape: const RoundedRectangleBorder(borderRadius: Radii.rowRadius),
      visualDensity: touch ? VisualDensity.standard : VisualDensity.compact,
    ),
    dividerTheme: DividerThemeData(
      color: c.border,
      thickness: Strokes.hairline,
      space: Strokes.hairline,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.raised,
      surfaceTintColor: Colors.transparent,
      elevation: Space.s,
      shadowColor: c.shadow,
      shape: RoundedRectangleBorder(
        borderRadius: Radii.dialogRadius,
        side: hairline,
      ),
      titleTextStyle: title,
      contentTextStyle: body,
      actionsPadding: const EdgeInsets.fromLTRB(Space.xl, 0, Space.l, Space.l),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.raised,
      surfaceTintColor: Colors.transparent,
      elevation: Space.xs,
      shadowColor: c.shadow,
      menuPadding: const EdgeInsets.symmetric(vertical: Space.xs),
      shape: RoundedRectangleBorder(
        borderRadius: Radii.menuRadius,
        side: hairline,
      ),
      textStyle: body,
      labelTextStyle: WidgetStatePropertyAll<TextStyle>(body),
      iconColor: c.textMuted,
      iconSize: density.iconSize,
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll<Color>(c.raised),
        surfaceTintColor: const WidgetStatePropertyAll<Color>(
          Colors.transparent,
        ),
        elevation: const WidgetStatePropertyAll<double>(Space.xs),
        shadowColor: WidgetStatePropertyAll<Color>(c.shadow),
        padding: const WidgetStatePropertyAll<EdgeInsets>(
          EdgeInsets.symmetric(vertical: Space.xs),
        ),
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(
            borderRadius: Radii.menuRadius,
            side: hairline,
          ),
        ),
      ),
    ),
    menuButtonTheme: MenuButtonThemeData(
      style: ButtonStyle(
        textStyle: WidgetStatePropertyAll<TextStyle>(body),
        foregroundColor: WidgetStatePropertyAll<Color>(c.text),
        iconColor: WidgetStatePropertyAll<Color>(c.textMuted),
        iconSize: WidgetStatePropertyAll<double>(density.iconSize),
        overlayColor: overlay(),
        minimumSize: WidgetStatePropertyAll<Size>(
          Size(_menuMinWidth, density.rowHeight),
        ),
        padding: const WidgetStatePropertyAll<EdgeInsets>(
          EdgeInsets.symmetric(horizontal: Space.m),
        ),
        splashFactory: NoSplash.splashFactory,
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: c.text, borderRadius: Radii.rowRadius),
      textStyle: type.small.copyWith(color: c.canvas),
      padding: const EdgeInsets.symmetric(
        horizontal: Space.s,
        vertical: Space.xs,
      ),
      waitDuration: const Duration(milliseconds: 500),
    ),
    // Floating, so a message never covers controls along the bottom edge
    // such as the sidebar's Settings; narrow on desktop.
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      width: touch ? null : _snackBarWidth,
      shape: const RoundedRectangleBorder(borderRadius: Radii.controlRadius),
      backgroundColor: c.text,
      contentTextStyle: body.copyWith(color: c.canvas),
      actionTextColor: c.canvas,
      elevation: Space.xs,
    ),
    inputDecorationTheme: InputDecorationThemeData(
      isDense: !touch,
      filled: false,
      hintStyle: body.copyWith(color: c.textMuted),
      labelStyle: body.copyWith(color: c.textMuted),
      floatingLabelStyle: body.copyWith(color: c.accent),
      contentPadding: const EdgeInsets.symmetric(
        horizontal: Space.m,
        vertical: Space.s,
      ),
      border: OutlineInputBorder(
        borderRadius: Radii.controlRadius,
        borderSide: controlOutline,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: Radii.controlRadius,
        borderSide: controlOutline,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: Radii.controlRadius,
        borderSide: focusRing,
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: Radii.controlRadius,
        borderSide: BorderSide(color: c.danger),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: Radii.controlRadius,
        borderSide: BorderSide(color: c.danger, width: Strokes.focus),
      ),
      errorStyle: type.small.copyWith(color: c.danger),
    ),
    textButtonTheme: TextButtonThemeData(
      style: buttonStyle(foreground: c.accent),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: buttonStyle(foreground: c.onAccent, background: c.accent),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: buttonStyle(foreground: c.text, outline: controlOutline),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStatePropertyAll<Color>(c.textMuted),
        overlayColor: overlay(),
        side: side(null),
        iconSize: WidgetStatePropertyAll<double>(density.iconSize + 2),
        shape: const WidgetStatePropertyAll<OutlinedBorder>(controlShape),
        minimumSize: WidgetStatePropertyAll<Size>(minimumButton),
        splashFactory: NoSplash.splashFactory,
        visualDensity: touch ? VisualDensity.standard : VisualDensity.compact,
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: c.accent,
      foregroundColor: c.onAccent,
      elevation: Strokes.hairline,
      focusElevation: Strokes.hairline,
      hoverElevation: Strokes.focus,
      highlightElevation: Strokes.focus,
      splashColor: Colors.transparent,
      hoverColor: c.accent,
      shape: const RoundedRectangleBorder(borderRadius: Radii.menuRadius),
      extendedTextStyle: button,
      extendedSizeConstraints: BoxConstraints.tightFor(
        height: density.controlHeight + Space.s,
      ),
      extendedPadding: const EdgeInsets.symmetric(horizontal: Space.l),
      iconSize: density.iconSize + 2,
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: buttonStyle(foreground: c.text, outline: controlOutline).copyWith(
        backgroundColor: WidgetStateProperty.resolveWith(
          (Set<WidgetState> states) =>
              states.contains(WidgetState.selected) ? c.selected : null,
        ),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: c.chrome,
      elevation: 0,
      indicatorColor: c.selected,
      indicatorShape: const RoundedRectangleBorder(
        borderRadius: Radii.controlRadius,
      ),
      selectedIconTheme: IconThemeData(color: c.text, size: density.iconSize),
      unselectedIconTheme: IconThemeData(
        color: c.textMuted,
        size: density.iconSize,
      ),
      selectedLabelTextStyle: type.small.copyWith(
        color: c.text,
        fontWeight: FontWeight.w600,
      ),
      unselectedLabelTextStyle: type.small.copyWith(color: c.textMuted),
      minWidth: Space.xxxl + Space.l,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.chrome,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: Space.xxxl + Space.l,
      indicatorColor: c.selected,
      indicatorShape: const RoundedRectangleBorder(
        borderRadius: Radii.controlRadius,
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (Set<WidgetState> states) => IconThemeData(
          color: states.contains(WidgetState.selected) ? c.text : c.textMuted,
          size: density.iconSize + 2,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (Set<WidgetState> states) => type.small.copyWith(
          color: states.contains(WidgetState.selected) ? c.text : c.textMuted,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w600
              : FontWeight.w400,
        ),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.accent,
      linearTrackColor: c.border,
      circularTrackColor: Colors.transparent,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll<Color>(
        c.textFaint.withValues(alpha: 0.5),
      ),
      thickness: const WidgetStatePropertyAll<double>(Space.s - Space.xxs),
      radius: const Radius.circular(Radii.row),
    ),
    cardTheme: CardThemeData(
      color: c.chrome,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: Radii.menuRadius,
        side: hairline,
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.raised,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.dialog)),
      ),
    ),
  );
}
