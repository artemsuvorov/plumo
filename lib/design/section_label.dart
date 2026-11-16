import 'package:material_ui/material_ui.dart';

import 'plumo_colors.dart';
import 'plumo_metrics.dart';
import 'plumo_typography.dart';

/// A small capitalized label that heads a group of rows.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final PlumoDensity density = PlumoDensity.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        density.rowPadding,
        Space.l,
        density.rowPadding,
        Space.xs,
      ),
      child: Semantics(
        header: true,
        child: Text(
          text.toUpperCase(),
          style: PlumoTypography.of(context).label
              .copyWith(color: PlumoColors.of(context).textMuted),
        ),
      ),
    );
  }
}
