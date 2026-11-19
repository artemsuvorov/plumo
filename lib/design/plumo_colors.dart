import 'package:material_ui/material_ui.dart';

/// The color roles of the app (`docs/17-visual-design-and-workspace.md`).
///
/// Widgets name a role, never a color. One accent, three status colors that
/// always come with an icon or a word, and neutrals for everything else.
@immutable
final class PlumoColors extends ThemeExtension<PlumoColors> {
  const PlumoColors({
    required this.brightness,
    required this.canvas,
    required this.chrome,
    required this.raised,
    required this.hover,
    required this.selected,
    required this.border,
    required this.controlBorder,
    required this.text,
    required this.textMuted,
    required this.textFaint,
    required this.accent,
    required this.onAccent,
    required this.danger,
    required this.warning,
    required this.success,
    required this.codeBackground,
    required this.findMatch,
    required this.findCurrent,
    required this.shadow,
  });

  static const PlumoColors light = PlumoColors(
    brightness: Brightness.light,
    canvas: Color(0xFFFCFCFB),
    chrome: Color(0xFFF5F5F3),
    raised: Color(0xFFFFFFFF),
    hover: Color(0xFFECECE9),
    selected: Color(0xFFE6E4F5),
    border: Color(0xFFE4E4E0),
    controlBorder: Color(0xFF85858D),
    text: Color(0xFF1E1E22),
    textMuted: Color(0xFF63636B),
    textFaint: Color(0xFF8E8E96),
    accent: Color(0xFF6A4BC4),
    onAccent: Color(0xFFFCFCFB),
    danger: Color(0xFFC0392B),
    warning: Color(0xFF8F6000),
    success: Color(0xFF2E7D4F),
    codeBackground: Color(0xFFF1F1EE),
    findMatch: Color(0xFFFFF0B3),
    findCurrent: Color(0xFFFFD157),
    shadow: Color(0x1F000000),
  );

  static const PlumoColors dark = PlumoColors(
    brightness: Brightness.dark,
    canvas: Color(0xFF17171A),
    chrome: Color(0xFF1C1C20),
    raised: Color(0xFF232328),
    hover: Color(0xFF26262C),
    selected: Color(0xFF2D2A3D),
    border: Color(0xFF2B2B31),
    controlBorder: Color(0xFF76767F),
    text: Color(0xFFE7E7EA),
    textMuted: Color(0xFFA0A0AA),
    textFaint: Color(0xFF6F6F7A),
    accent: Color(0xFFB49CF2),
    onAccent: Color(0xFF17171A),
    danger: Color(0xFFF0857A),
    warning: Color(0xFFE3B341),
    success: Color(0xFF6CC495),
    codeBackground: Color(0xFF202025),
    findMatch: Color(0xFF473C17),
    findCurrent: Color(0xFF6E5410),
    shadow: Color(0x66000000),
  );

  final Brightness brightness;

  /// Editor and document background.
  final Color canvas;

  /// Sidebar, tab bar, status bar, and top bars.
  final Color chrome;

  /// Menus, dialogs, and the palette: things that float.
  final Color raised;
  final Color hover;
  final Color selected;

  /// Hairlines between areas. Decorative, so it needs no contrast.
  final Color border;

  /// Outlines that identify a control, such as a text field; 3:1 or more.
  final Color controlBorder;
  final Color text;

  /// Secondary text; meets AA on every background role.
  final Color textMuted;

  /// Non-essential text only: markers, metadata that is said elsewhere.
  final Color textFaint;

  /// Links, focus, selection, the active marker. Never large areas.
  final Color accent;

  /// Text and icons on an [accent] fill.
  final Color onAccent;
  final Color danger;
  final Color warning;
  final Color success;
  final Color codeBackground;

  /// Behind every match of Find in note, and behind the current one (which
  /// is also underlined, so it never differs by color alone).
  final Color findMatch;
  final Color findCurrent;

  /// The one shadow of floating surfaces.
  final Color shadow;

  static PlumoColors of(BuildContext context) =>
      Theme.of(context).extension<PlumoColors>()!;

  @override
  PlumoColors copyWith({
    Color? canvas,
    Color? chrome,
    Color? raised,
    Color? hover,
    Color? selected,
    Color? border,
    Color? controlBorder,
    Color? text,
    Color? textMuted,
    Color? textFaint,
    Color? accent,
    Color? onAccent,
    Color? danger,
    Color? warning,
    Color? success,
    Color? codeBackground,
    Color? findMatch,
    Color? findCurrent,
    Color? shadow,
  }) {
    return PlumoColors(
      brightness: brightness,
      canvas: canvas ?? this.canvas,
      chrome: chrome ?? this.chrome,
      raised: raised ?? this.raised,
      hover: hover ?? this.hover,
      selected: selected ?? this.selected,
      border: border ?? this.border,
      controlBorder: controlBorder ?? this.controlBorder,
      text: text ?? this.text,
      textMuted: textMuted ?? this.textMuted,
      textFaint: textFaint ?? this.textFaint,
      accent: accent ?? this.accent,
      onAccent: onAccent ?? this.onAccent,
      danger: danger ?? this.danger,
      warning: warning ?? this.warning,
      success: success ?? this.success,
      codeBackground: codeBackground ?? this.codeBackground,
      findMatch: findMatch ?? this.findMatch,
      findCurrent: findCurrent ?? this.findCurrent,
      shadow: shadow ?? this.shadow,
    );
  }

  @override
  PlumoColors lerp(PlumoColors? other, double t) {
    if (other == null) {
      return this;
    }
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return PlumoColors(
      brightness: t < 0.5 ? brightness : other.brightness,
      canvas: mix(canvas, other.canvas),
      chrome: mix(chrome, other.chrome),
      raised: mix(raised, other.raised),
      hover: mix(hover, other.hover),
      selected: mix(selected, other.selected),
      border: mix(border, other.border),
      controlBorder: mix(controlBorder, other.controlBorder),
      text: mix(text, other.text),
      textMuted: mix(textMuted, other.textMuted),
      textFaint: mix(textFaint, other.textFaint),
      accent: mix(accent, other.accent),
      onAccent: mix(onAccent, other.onAccent),
      danger: mix(danger, other.danger),
      warning: mix(warning, other.warning),
      success: mix(success, other.success),
      codeBackground: mix(codeBackground, other.codeBackground),
      findMatch: mix(findMatch, other.findMatch),
      findCurrent: mix(findCurrent, other.findCurrent),
      shadow: mix(shadow, other.shadow),
    );
  }
}
