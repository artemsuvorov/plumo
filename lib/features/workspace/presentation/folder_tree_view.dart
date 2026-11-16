import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../notes/domain/entry_name.dart';
import '../../vaults/domain/vault_path.dart';
import 'folder_tree_controller.dart';

/// An action offered on an entry of the tree.
enum TreeAction {
  newNote('New note here'),
  newFolder('New folder here'),
  rename('Rename'),
  move('Move'),
  delete('Delete');

  const TreeAction(this.label);

  final String label;
}

/// The folder tree of the sidebar. Notes are listed by title; folders
/// expand in place. Every row has the same actions in its "more" button
/// and its right-click menu.
class FolderTreeView extends StatelessWidget {
  const FolderTreeView({
    super.key,
    required this.tree,
    required this.openNote,
    required this.renaming,
    required this.onOpenNote,
    required this.onAction,
    required this.onRename,
    required this.onRenameDone,
  });

  final FolderTreeController tree;

  /// The note shown in the main area, highlighted in the tree.
  final VaultPath? openNote;

  /// The entry whose name is being edited in place.
  final VaultPath? renaming;
  final ValueChanged<VaultPath> onOpenNote;
  final void Function(TreeRow row, TreeAction action) onAction;
  final Future<String?> Function(VaultPath path, String name) onRename;
  final VoidCallback onRenameDone;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: tree,
      builder: (BuildContext context, Widget? _) {
        final String? failure = tree.failure;
        if (failure != null) {
          return NoticeBar(tone: NoticeTone.danger, message: failure);
        }
        final List<TreeRow> rows = tree.rows;
        if (tree.loaded && rows.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(Space.l),
            child: Text(
              'This vault is empty.',
              style: TextStyle(color: PlumoColors.of(context).textMuted),
            ),
          );
        }
        // A click on the empty space below the rows deselects, so the
        // next new note goes to the vault root.
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: tree.clearSelection,
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(
              horizontal: Space.s,
              vertical: Space.xs,
            ),
            itemCount: rows.length,
            itemBuilder: (BuildContext context, int index) {
              final TreeRow row = rows[index];
              return _TreeRowView(
                key: ValueKey<VaultPath>(row.path),
                row: row,
                // The highlight is the selection, which is also where new
                // notes and folders go; the open note is marked by weight.
                selected: row.path == tree.selected,
                open: row.path == openNote,
                renaming: row.path == renaming,
                onTap: () =>
                    row.isFolder ? _tapFolder(row.path) : onOpenNote(row.path),
                onAction: (TreeAction action) => onAction(row, action),
                onRename: (String name) => onRename(row.path, name),
                onRenameDone: onRenameDone,
              );
            },
          ),
        );
      },
    );
  }

  Future<void> _tapFolder(VaultPath folder) async {
    await tree.select(folder);
    await tree.toggle(folder);
  }
}

class _TreeRowView extends StatefulWidget {
  const _TreeRowView({
    super.key,
    required this.row,
    required this.selected,
    required this.open,
    required this.renaming,
    required this.onTap,
    required this.onAction,
    required this.onRename,
    required this.onRenameDone,
  });

  final TreeRow row;
  final bool selected;

  /// Whether this note is the one shown in the main area.
  final bool open;
  final bool renaming;
  final VoidCallback onTap;
  final ValueChanged<TreeAction> onAction;
  final NameSubmitter onRename;
  final VoidCallback onRenameDone;

  @override
  State<_TreeRowView> createState() => _TreeRowViewState();
}

class _TreeRowViewState extends State<_TreeRowView> {
  bool _hovered = false;
  bool _focused = false;

  TreeRow get _row => widget.row;

  String get _label => _row.isFolder ? _row.path.name : noteTitleOf(_row.path);

  List<TreeAction> get _actions => <TreeAction>[
    if (_row.isFolder) ...<TreeAction>[
      TreeAction.newNote,
      TreeAction.newFolder,
    ],
    TreeAction.rename,
    TreeAction.move,
    TreeAction.delete,
  ];

  Future<void> _showMenu(Offset position) async {
    final RenderBox overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final TreeAction? chosen = await showMenu<TreeAction>(
      context: context,
      position: RelativeRect.fromRect(
        position & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: <PopupMenuEntry<TreeAction>>[
        for (final TreeAction action in _actions)
          PopupMenuItem<TreeAction>(value: action, child: Text(action.label)),
      ],
    );
    if (chosen != null) {
      widget.onAction(chosen);
    }
  }

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoDensity density = PlumoDensity.of(context);
    final double indent = _row.depth * Space.l;
    final Widget label = widget.renaming
        ? InlineNameField(
            initialValue: _label,
            semanticLabel: 'New name for $_label',
            onSubmit: widget.onRename,
            onDone: widget.onRenameDone,
          )
        : Text(
            _label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.text,
              fontWeight: widget.open ? FontWeight.w600 : null,
            ),
          );
    final bool showMore = _hovered || _focused || widget.selected;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onSecondaryTapUp: (TapUpDetails details) =>
            _showMenu(details.globalPosition),
        child: Material(
          color: widget.selected ? colors.selected : Colors.transparent,
          borderRadius: Radii.rowRadius,
          child: InkWell(
            borderRadius: Radii.rowRadius,
            onTap: widget.renaming ? null : widget.onTap,
            onFocusChange: (bool focused) => setState(() => _focused = focused),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: density.rowHeight),
              child: Padding(
                padding: EdgeInsets.only(left: indent + Space.xs),
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: density.iconSize + Space.xs,
                      child: _row.isFolder
                          ? Icon(
                              _row.expanded
                                  ? PlumoIcons.expand
                                  : PlumoIcons.chevronRight,
                              size: density.iconSize,
                            )
                          : null,
                    ),
                    Icon(
                      _row.isFolder ? PlumoIcons.folder : PlumoIcons.note,
                      size: density.iconSize,
                    ),
                    const SizedBox(width: Space.s),
                    Expanded(child: label),
                    Opacity(
                      opacity: showMore ? 1 : 0,
                      child: Builder(
                        builder: (BuildContext context) => IconButton(
                          tooltip: 'Actions for ${_row.path.name}',
                          icon: const Icon(PlumoIcons.more),
                          onPressed: () {
                            final RenderBox box =
                                context.findRenderObject()! as RenderBox;
                            _showMenu(
                              box.localToGlobal(
                                box.size.bottomLeft(Offset.zero),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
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
