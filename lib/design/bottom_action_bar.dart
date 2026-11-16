import 'package:material_ui/material_ui.dart';

import 'plumo_colors.dart';
import 'plumo_metrics.dart';

/// A row of actions at the bottom of a screen, above the system navigation,
/// in place of floating action buttons. It never covers content: the
/// content ends above it.
class BottomActionBar extends StatelessWidget {
  const BottomActionBar({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.chrome,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Space.m,
            vertical: Space.s,
          ),
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: Space.s,
            runSpacing: Space.s,
            children: children,
          ),
        ),
      ),
    );
  }
}
