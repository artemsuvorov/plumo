import 'package:material_ui/material_ui.dart';

import 'plumo_colors.dart';
import 'plumo_icons.dart';
import 'plumo_metrics.dart';

/// How serious a notice is. Always shown with an icon and words, never by
/// color alone.
enum NoticeTone { info, warning, danger }

/// A full-width notice under a bar: a tinted icon, a message, and actions.
/// Separated by a hairline, not drawn as a card.
class NoticeBar extends StatelessWidget {
  const NoticeBar({
    super.key,
    required this.tone,
    required this.message,
    this.actions = const <Widget>[],
  });

  final NoticeTone tone;
  final String message;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    final (IconData icon, Color tint) = switch (tone) {
      NoticeTone.info => (PlumoIcons.info, colors.textMuted),
      NoticeTone.warning => (PlumoIcons.warning, colors.warning),
      NoticeTone.danger => (PlumoIcons.error, colors.danger),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.chrome,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          density.rowPadding,
          Space.s,
          Space.s,
          Space.s,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: Space.xxs),
                  child: Icon(icon, color: tint, size: density.iconSize),
                ),
                const SizedBox(width: Space.s),
                Expanded(child: Text(message)),
              ],
            ),
            if (actions.isNotEmpty)
              Wrap(
                alignment: WrapAlignment.end,
                spacing: Space.xs,
                children: actions,
              ),
          ],
        ),
      ),
    );
  }
}
