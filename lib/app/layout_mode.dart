/// Layout variants of the application shell.
enum LayoutMode { compact, wide }

/// Width, in logical pixels, at which the shell switches to the wide layout.
const double wideLayoutBreakpoint = 720;

/// Chooses the shell layout from the available width rather than from the
/// platform, so a narrow desktop window and a phone behave the same way.
LayoutMode layoutModeForWidth(double width) {
  return width >= wideLayoutBreakpoint ? LayoutMode.wide : LayoutMode.compact;
}
