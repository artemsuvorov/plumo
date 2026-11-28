import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../notes/application/note_document.dart';
import '../../notes/domain/entry_name.dart';
import '../../notes/presentation/note_pane.dart';
import 'workspace_tabs.dart';
import '../../sync/presentation/vault_marks.dart';

/// The header of the main area: the open notes as tabs, and the controls
/// of the active note at the end. There is no separate title row; the
/// active tab is the title.
///
/// Tabs are not boxed. The active tab has the editor's tone and full text
/// color; the others are muted and get a hover tone. One hairline runs
/// under the whole strip. Owner direction, `docs/refs/obsidian2.jpg`.
class NoteTabStrip extends StatelessWidget {
  const NoteTabStrip({
    super.key,
    required this.tabs,
    required this.statusOf,
    required this.renamingTab,
    required this.onActivate,
    required this.onClose,
    required this.onStartRename,
    required this.onRename,
    required this.onRenameDone,
    required this.menuOf,
    required this.onSetMode,
    this.leading,
    this.trailing,
    this.groupActive = true,
  });

  final WorkspaceTabs tabs;

  /// The status a tab's pane publishes: save state and mode.
  final ValueListenable<PaneStatus> Function(int tabId) statusOf;

  /// The tab whose title is being edited in place, if any.
  final int? renamingTab;
  final ValueChanged<NoteTab> onActivate;
  final ValueChanged<NoteTab> onClose;
  final ValueChanged<NoteTab> onStartRename;
  final Future<String?> Function(NoteTab tab, String title) onRename;
  final VoidCallback onRenameDone;
  final List<ContextMenuEntry> Function(NoteTab tab) menuOf;

  /// Changes the mode of the active note.
  final ValueChanged<EditorMode> onSetMode;

  /// Shown before the tabs, such as Show sidebar.
  final Widget? leading;

  /// Shown after the mode controls, such as Show backlinks.
  final Widget? trailing;

  /// Whether this strip's group is the active one. With splits, only the
  /// active group's tab shows full text color; the others stay muted.
  final bool groupActive;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    final NoteTab? active = tabs.active;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.chrome,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: SizedBox(
        height: density.tabHeight + Space.xs,
        child: Row(
          children: <Widget>[
            if (leading case final Widget leading) leading,
            Expanded(
              // Tabs that do not fit scroll; the trailing edge fades so a
              // cut-off tab does not run straight into the mode controls.
              // While the tabs fit, nothing reaches the faded edge.
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (Rect bounds) => LinearGradient(
                  // Only alpha matters with dstIn; chrome is opaque.
                  colors: <Color>[colors.chrome, Colors.transparent],
                  stops: <double>[
                    bounds.width <= 0
                        ? 0
                        : (1 - Space.l / bounds.width).clamp(0.0, 1.0),
                    1,
                  ],
                ).createShader(bounds),
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.only(left: Space.xs, top: Space.xs),
                  children: <Widget>[
                    for (final (int index, NoteTab tab) in tabs.tabs.indexed)
                      _DraggableTab(
                        key: ValueKey<int>(tab.id),
                        tab: tab,
                        index: index,
                        tabs: tabs,
                        child: _TabView(
                          tab: tab,
                          active: tab.id == active?.id,
                          emphasized: tab.id == active?.id && groupActive,
                          status: statusOf(tab.id),
                          renaming: tab.id == renamingTab,
                          onActivate: () => onActivate(tab),
                          onClose: () => onClose(tab),
                          onStartRename: () => onStartRename(tab),
                          onRename: (String title) => onRename(tab, title),
                          onRenameDone: onRenameDone,
                          menu: () => menuOf(tab),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (active != null)
              ValueListenableBuilder<PaneStatus>(
                valueListenable: statusOf(active.id),
                builder: (BuildContext context, PaneStatus status, _) =>
                    _ModeControls(mode: status.mode, onSetMode: onSetMode),
              ),
            if (trailing case final Widget trailing) trailing,
          ],
        ),
      ),
    );
  }
}

/// Read or Edit and the view menu, for the active note.
class _ModeControls extends StatelessWidget {
  const _ModeControls({required this.mode, required this.onSetMode});

  final EditorMode mode;
  final ValueChanged<EditorMode> onSetMode;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: Space.xs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          IconButton(
            tooltip: mode.isEditing ? 'Read' : 'Edit',
            icon: Icon(mode.isEditing ? PlumoIcons.read : PlumoIcons.edit),
            onPressed: () => onSetMode(
              mode.isEditing ? EditorMode.reading : EditorMode.livePreview,
            ),
          ),
          PopupMenuButton<EditorMode>(
            tooltip: 'View mode',
            icon: const Icon(PlumoIcons.viewMode),
            onSelected: onSetMode,
            itemBuilder: (BuildContext context) => <PopupMenuEntry<EditorMode>>[
              for (final EditorMode m in EditorMode.values)
                CheckedPopupMenuItem<EditorMode>(
                  value: m,
                  checked: m == mode,
                  child: Text(m.label),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Lets a tab be dragged along the strip and dropped on another tab.
class _DraggableTab extends StatelessWidget {
  const _DraggableTab({
    super.key,
    required this.tab,
    required this.index,
    required this.tabs,
    required this.child,
  });

  final NoteTab tab;
  final int index;
  final WorkspaceTabs tabs;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DragTarget<int>(
      onWillAcceptWithDetails: (DragTargetDetails<int> d) => d.data != tab.id,
      onAcceptWithDetails: (DragTargetDetails<int> d) =>
          tabs.move(d.data, index),
      builder: (BuildContext context, List<int?> incoming, _) {
        final Widget tabWidget = Draggable<int>(
          data: tab.id,
          axis: Axis.horizontal,
          feedback: Material(
            color: PlumoColors.of(context).canvas,
            elevation: Space.xs,
            borderRadius: Radii.controlRadius,
            child: SizedBox(
              height: PlumoDensity.of(context).tabHeight,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.m),
                  child: Text(noteTitleOf(tab.path)),
                ),
              ),
            ),
          ),
          childWhenDragging: Opacity(opacity: 0.4, child: child),
          child: child,
        );
        if (incoming.isEmpty) {
          return tabWidget;
        }
        // Where the dragged tab will land.
        return DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: PlumoColors.of(context).accent,
                width: Strokes.focus,
              ),
            ),
          ),
          child: tabWidget,
        );
      },
    );
  }
}

class _TabView extends StatefulWidget {
  const _TabView({
    required this.tab,
    required this.active,
    this.emphasized = true,
    required this.status,
    required this.renaming,
    required this.onActivate,
    required this.onClose,
    required this.onStartRename,
    required this.onRename,
    required this.onRenameDone,
    required this.menu,
  });

  final NoteTab tab;
  final bool active;

  /// Full text color: the active tab of the active group.
  final bool emphasized;
  final ValueListenable<PaneStatus> status;
  final bool renaming;
  final VoidCallback onActivate;
  final VoidCallback onClose;
  final VoidCallback onStartRename;
  final NameSubmitter onRename;
  final VoidCallback onRenameDone;
  final List<ContextMenuEntry> Function() menu;

  @override
  State<_TabView> createState() => _TabViewState();
}

/// Widths a tab keeps between, so short titles stay a good target and long
/// ones do not crowd the strip.
const double _minTabWidth = 96;
const double _maxTabWidth = 220;
const double _renameFieldWidth = 180;
const double _minLabelWidth = 56;

class _TabViewState extends State<_TabView> {
  bool _hovered = false;

  String get _title => noteTitleOf(widget.tab.path);

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    final TextStyle text = PlumoTypography.of(context).body.copyWith(
      color: widget.emphasized && widget.active
          ? colors.text
          : colors.textMuted,
      fontWeight: widget.active ? FontWeight.w500 : null,
    );
    final Widget label = widget.renaming
        ? SizedBox(
            width: _renameFieldWidth,
            child: InlineNameField(
              initialValue: _title,
              semanticLabel: 'Note title',
              onSubmit: widget.onRename,
              onDone: widget.onRenameDone,
            ),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Flexible(
                child: Text(
                  _title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text,
                ),
              ),
              PathMarks(path: widget.tab.path, compact: true),
            ],
          );
    return Listener(
      // A middle click closes a tab, as in browsers and editors.
      onPointerDown: (PointerDownEvent event) {
        if (event.buttons == kMiddleMouseButton) {
          widget.onClose();
        }
      },
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onSecondaryTapUp: (TapUpDetails details) => openContextMenu(
            context,
            position: details.globalPosition,
            entries: widget.menu(),
          ),
          child: Semantics(
            selected: widget.active,
            button: true,
            child: Material(
              color: widget.active ? colors.canvas : Colors.transparent,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(Radii.control),
              ),
              child: InkWell(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(Radii.control),
                ),
                // The active tab is the title: clicking it renames the note.
                onTap: widget.renaming
                    ? null
                    : widget.active
                    ? widget.onStartRename
                    : widget.onActivate,
                child: Tooltip(
                  message: widget.active ? 'Rename note' : _title,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: _minTabWidth,
                      maxWidth: widget.renaming
                          ? _renameFieldWidth + Space.xxxl
                          : _maxTabWidth,
                      minHeight: density.tabHeight,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(
                        left: Space.m,
                        right: Space.xs,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          // A minimum width keeps the close button at the
                          // tab's end, away from where a short title is
                          // clicked.
                          Flexible(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth: _minLabelWidth,
                              ),
                              child: label,
                            ),
                          ),
                          const SizedBox(width: Space.xs),
                          ValueListenableBuilder<PaneStatus>(
                            valueListenable: widget.status,
                            builder: (BuildContext context, PaneStatus s, _) =>
                                _TabEnd(
                                  title: _title,
                                  showClose: widget.active || _hovered,
                                  unsaved: s.hasUnsavedChanges,
                                  failed:
                                      s.saveState == SaveState.failed ||
                                      s.saveState == SaveState.changedOnDisk,
                                  onClose: widget.onClose,
                                ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The end of a tab: its close button, or a dot for unsaved edits.
class _TabEnd extends StatelessWidget {
  const _TabEnd({
    required this.title,
    required this.showClose,
    required this.unsaved,
    required this.failed,
    required this.onClose,
  });

  final String title;
  final bool showClose;
  final bool unsaved;
  final bool failed;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    final double size = density.iconSize + Space.s;
    if (!showClose && unsaved) {
      // Not color alone: the tooltip says what the dot means.
      return Tooltip(
        message: failed ? 'Not saved' : 'Unsaved changes',
        child: SizedBox.square(
          dimension: size,
          child: Center(
            child: Container(
              width: Space.s,
              height: Space.s,
              decoration: BoxDecoration(
                color: failed ? colors.warning : colors.textMuted,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      );
    }
    return SizedBox.square(
      dimension: size,
      child: Opacity(
        opacity: showClose ? 1 : 0,
        child: IconButton(
          tooltip: 'Close $title',
          padding: EdgeInsets.zero,
          constraints: BoxConstraints.tight(Size.square(size)),
          iconSize: density.iconSize,
          icon: const Icon(PlumoIcons.close),
          onPressed: onClose,
        ),
      ),
    );
  }
}
