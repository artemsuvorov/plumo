import 'package:material_ui/material_ui.dart';

import 'plumo_colors.dart';
import 'plumo_metrics.dart';
import 'plumo_typography.dart';

/// The strip along the bottom of a column: the sidebar's footer and the
/// note's status bar. Both use this, so they share height, tone, the
/// hairline above, text style, and icon size, and line up side by side.
class BarStrip extends StatelessWidget {
  const BarStrip({super.key, required this.child, this.padded = true});

  final Widget child;

  /// False when [child] fills the strip itself, such as a full-width
  /// button whose ink should reach the edges.
  final bool padded;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.chrome,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: density.statusBarHeight),
        child: IconTheme.merge(
          data: IconThemeData(color: colors.textMuted, size: density.iconSize),
          child: DefaultTextStyle.merge(
            style: PlumoTypography.of(context).small
                .copyWith(color: colors.textMuted),
            child: padded
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Space.m),
                    child: child,
                  )
                : child,
          ),
        ),
      ),
    );
  }
}
