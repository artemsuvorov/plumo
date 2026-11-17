import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'plumo_colors.dart';
import 'plumo_icons.dart';
import 'plumo_metrics.dart';
import 'plumo_typography.dart';

/// One line of a context menu: an action, or a divider between groups.
sealed class ContextMenuEntry {
  const ContextMenuEntry();
}

/// An action in a context menu: an icon, a label, and what it does.
final class ContextMenuAction extends ContextMenuEntry {
  const ContextMenuAction({
    required this.label,
    required this.icon,
    required this.onSelected,
    this.destructive = false,
    this.shortcut,
  });

  final String label;
  final IconData icon;
  final VoidCallback onSelected;

  /// The keys that do the same, shown at the end of the row, such as
  /// `Ctrl+W`.
  final String? shortcut;

  /// Shown in the danger color. The label still says what it does, so the
  /// color is never the only signal.
  final bool destructive;
}

/// A hairline between groups of actions.
final class ContextMenuDivider extends ContextMenuEntry {
  const ContextMenuDivider();
}

/// Shows a context menu: the one look for every menu of entries in the
/// app, with interface-size text and icons.
///
/// With a mouse it is a compact menu at [position] (global coordinates).
/// On touch it is a bottom sheet with touch-size rows, headed by [title]
/// (what the actions act on), as a long press or the "more" button on a
/// phone expects; shortcut hints are left out there.
Future<void> showContextMenu(
  BuildContext context, {
  required Offset position,
  required List<ContextMenuEntry> entries,
  String? title,
}) async {
  if (PlumoDensity.of(context).isTouch) {
    return _showSheet(context, entries: entries, title: title);
  }
  final PlumoColors colors = PlumoColors.of(context);
  final PlumoDensity density = PlumoDensity.of(context);
  final TextStyle text = PlumoTypography.of(context).body
      .copyWith(color: colors.text);
  final RenderBox overlay =
      Overlay.of(context).context.findRenderObject()! as RenderBox;
  final int? chosen = await showMenu<int>(
    context: context,
    position: RelativeRect.fromRect(
      position & Size.zero,
      Offset.zero & overlay.size,
    ),
    constraints: const BoxConstraints(minWidth: _menuMinWidth),
    items: <PopupMenuEntry<int>>[
      for (final (int index, ContextMenuEntry entry) in entries.indexed)
        switch (entry) {
          ContextMenuDivider() => const PopupMenuDivider(height: Space.s),
          ContextMenuAction() => PopupMenuItem<int>(
            value: index,
            height: density.rowHeight,
            padding: const EdgeInsets.symmetric(horizontal: Space.m),
            child: Row(
              children: <Widget>[
                Icon(
                  entry.icon,
                  size: density.iconSize,
                  color: entry.destructive ? colors.danger : colors.textMuted,
                ),
                const SizedBox(width: Space.s),
                Text(
                  entry.label,
                  style: entry.destructive
                      ? text.copyWith(color: colors.danger)
                      : text,
                ),
                if (entry.shortcut case final String keys) ...<Widget>[
                  const Spacer(),
                  const SizedBox(width: Space.l),
                  Text(keys, style: text.copyWith(color: colors.textMuted)),
                ],
              ],
            ),
          ),
        },
    ],
  );
  if (chosen != null) {
    (entries[chosen] as ContextMenuAction).onSelected();
  }
}

Future<void> _showSheet(
  BuildContext context, {
  required List<ContextMenuEntry> entries,
  String? title,
}) async {
  final PlumoColors colors = PlumoColors.of(context);
  final PlumoDensity density = PlumoDensity.of(context);
  final PlumoTypography type = PlumoTypography.of(context);
  final int? chosen = await showModalBottomSheet<int>(
    context: context,
    backgroundColor: colors.raised,
    showDragHandle: true,
    builder: (BuildContext context) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (title != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  Space.l,
                  0,
                  Space.l,
                  Space.s,
                ),
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.label.copyWith(color: colors.textMuted),
                ),
              ),
            for (final (int index, ContextMenuEntry entry) in entries.indexed)
              switch (entry) {
                ContextMenuDivider() => Divider(
                  height: Space.s,
                  color: colors.border,
                ),
                ContextMenuAction() => ListTile(
                  minTileHeight: density.rowHeight,
                  leading: Icon(
                    entry.icon,
                    size: density.iconSize,
                    color: entry.destructive ? colors.danger : colors.textMuted,
                  ),
                  title: Text(
                    entry.label,
                    style: type.body.copyWith(
                      color: entry.destructive ? colors.danger : colors.text,
                    ),
                  ),
                  onTap: () => Navigator.of(context).pop(index),
                ),
              },
            const SizedBox(height: Space.s),
          ],
        ),
      ),
    ),
  );
  if (chosen != null) {
    (entries[chosen] as ContextMenuAction).onSelected();
  }
}

/// The narrowest a context menu is, so short labels still make a target.
const double _menuMinWidth = 180;

/// The "more" button that opens a context menu below itself. Reports when
/// its menu opens and closes, so a row can keep the button visible.
class ContextMenuButton extends StatelessWidget {
  const ContextMenuButton({
    super.key,
    required this.tooltip,
    required this.entries,
    this.onOpenChanged,
    this.title,
  });

  final String tooltip;

  /// What the actions act on; heads the menu on touch.
  final String? title;
  final List<ContextMenuEntry> Function() entries;
  final ValueChanged<bool>? onOpenChanged;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      icon: const Icon(PlumoIcons.more),
      onPressed: () async {
        final RenderBox box = context.findRenderObject()! as RenderBox;
        onOpenChanged?.call(true);
        await showContextMenu(
          context,
          position: box.localToGlobal(box.size.bottomLeft(Offset.zero)),
          entries: entries(),
          title: title,
        );
        onOpenChanged?.call(false);
      },
    );
  }
}

/// Opens a context menu without waiting for the choice.
void openContextMenu(
  BuildContext context, {
  required Offset position,
  required List<ContextMenuEntry> entries,
  String? title,
}) => unawaited(
  showContextMenu(context, position: position, entries: entries, title: title),
);
