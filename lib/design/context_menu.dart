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
  final PlumoDensity density = PlumoDensity.of(context);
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
            child: ContextMenuRow(action: entry),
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

/// The inside of one menu row: icon, label, and the shortcut hint at the
/// end. Shared by the popup menu and [AnchoredContextMenu], so every
/// desktop menu looks the same.
class ContextMenuRow extends StatelessWidget {
  const ContextMenuRow({super.key, required this.action});

  final ContextMenuAction action;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    final TextStyle text = PlumoTypography.of(context).body
        .copyWith(color: action.destructive ? colors.danger : colors.text);
    return Row(
      children: <Widget>[
        Icon(
          action.icon,
          size: density.iconSize,
          color: action.destructive ? colors.danger : colors.textMuted,
        ),
        const SizedBox(width: Space.s),
        Text(action.label, style: text),
        if (action.shortcut case final String keys) ...<Widget>[
          const Spacer(),
          const SizedBox(width: Space.l),
          Text(keys, style: text.copyWith(color: colors.textMuted)),
        ],
      ],
    );
  }
}

/// A context menu drawn in place at [anchor] (global coordinates), for
/// widgets that build their menu themselves, such as a text field's
/// `contextMenuBuilder`. Same card and rows as [showContextMenu]; it
/// stays on screen, flipping or shifting like the platform menu does.
/// Choosing an entry runs it; the owner removes the menu.
class AnchoredContextMenu extends StatelessWidget {
  const AnchoredContextMenu({
    super.key,
    required this.anchor,
    required this.entries,
  });

  final Offset anchor;
  final List<ContextMenuEntry> entries;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    final PopupMenuThemeData menu = PopupMenuTheme.of(context);
    final Offset screenPadding = Offset(
      Space.s,
      MediaQuery.paddingOf(context).top + Space.s,
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        screenPadding.dx,
        screenPadding.dy,
        screenPadding.dx,
        Space.s,
      ),
      child: CustomSingleChildLayout(
        delegate: DesktopTextSelectionToolbarLayoutDelegate(
          anchor: anchor - screenPadding,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: _menuMinWidth),
          child: IntrinsicWidth(
            child: Material(
              color: menu.color,
              elevation: menu.elevation ?? 0,
              shadowColor: menu.shadowColor,
              shape: menu.shape,
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding:
                    menu.menuPadding ??
                    const EdgeInsets.symmetric(vertical: Space.xs),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    for (final ContextMenuEntry entry in entries)
                      switch (entry) {
                        ContextMenuDivider() => Divider(
                          height: Space.s,
                          color: colors.border,
                        ),
                        ContextMenuAction() => InkWell(
                          onTap: entry.onSelected,
                          child: Container(
                            height: density.rowHeight,
                            padding: const EdgeInsets.symmetric(
                              horizontal: Space.m,
                            ),
                            alignment: Alignment.centerLeft,
                            child: ContextMenuRow(action: entry),
                          ),
                        ),
                      },
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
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
