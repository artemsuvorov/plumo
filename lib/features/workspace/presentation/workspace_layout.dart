import 'package:flutter/foundation.dart';

import '../../notes/domain/editor_mode.dart';
import '../../vaults/domain/vault_path.dart';
import '../domain/workspace_snapshot.dart';
import 'workspace_tabs.dart';

/// A part of the workspace: a group of tabs, or a split of two parts.
sealed class LayoutNode {
  LayoutNode(this.id);

  /// Stable while the node exists.
  final int id;
}

/// A group of tabs, shown with its own tab strip.
final class GroupNode extends LayoutNode {
  GroupNode(super.id, this.tabs);

  final WorkspaceTabs tabs;
}

/// Two parts of the space, side by side or one above the other.
final class SplitNode extends LayoutNode {
  SplitNode(super.id, this.axis, this.first, this.second, this.ratio);

  final SplitAxis axis;
  LayoutNode first;
  LayoutNode second;

  /// The first part's share, between 0 and 1.
  double ratio;
}

/// The arrangement of the workspace's main area: a tree of splits whose
/// leaves are groups of tabs, and which group is active.
///
/// New notes open in the active group. A note is open at most once per
/// group, but may be open in two groups (source beside reading). A group
/// whose last tab closes is removed, and the other side of its split
/// takes its place; the last group stays, empty.
class WorkspaceLayout extends ChangeNotifier {
  WorkspaceLayout() {
    _root = _newGroup();
    _activeGroupId = _root.id;
  }

  int _nextTabId = 0;
  int _nextNodeId = 0;
  late LayoutNode _root;
  late int _activeGroupId;

  /// How far a ratio may go towards either side.
  static const double minRatio = 0.1;

  LayoutNode get root => _root;

  /// The groups, depth-first: left before right, top before bottom.
  List<GroupNode> get groups {
    final List<GroupNode> found = <GroupNode>[];
    void walk(LayoutNode node) {
      switch (node) {
        case GroupNode():
          found.add(node);
        case SplitNode(:final LayoutNode first, :final LayoutNode second):
          walk(first);
          walk(second);
      }
    }

    walk(_root);
    return found;
  }

  GroupNode get activeGroup =>
      groups.firstWhere((GroupNode g) => g.id == _activeGroupId);

  /// The active tab of the active group.
  NoteTab? get activeTab => activeGroup.tabs.active;

  bool get isEmpty => groups.every((GroupNode g) => g.tabs.isEmpty);

  /// The group a tab belongs to.
  GroupNode? groupOf(int tabId) {
    for (final GroupNode group in groups) {
      if (group.tabs.tabs.any((NoteTab t) => t.id == tabId)) {
        return group;
      }
    }
    return null;
  }

  GroupNode _newGroup() {
    final WorkspaceTabs tabs = WorkspaceTabs(nextId: () => _nextTabId++)
      ..addListener(notifyListeners);
    return GroupNode(_nextNodeId++, tabs);
  }

  void activateGroup(int groupId) {
    if (_activeGroupId != groupId && groups.any((g) => g.id == groupId)) {
      _activeGroupId = groupId;
      notifyListeners();
    }
  }

  /// Opens [path] in the active group.
  NoteTab open(VaultPath path) => activeGroup.tabs.open(path);

  /// Activates tab [tabId] and its group.
  void activateTab(int tabId) {
    final GroupNode? group = groupOf(tabId);
    if (group != null) {
      _activeGroupId = group.id;
      group.tabs.activate(tabId);
      notifyListeners();
    }
  }

  /// Splits the active group: a new group with [path] (by default the
  /// active note) goes to the right ([SplitAxis.horizontal]) or below,
  /// and becomes active. Returns the new tab, or null with nothing to show.
  NoteTab? split(SplitAxis axis, {VaultPath? path}) {
    final GroupNode group = activeGroup;
    final VaultPath? shown = path ?? group.tabs.active?.path;
    if (shown == null) {
      return null;
    }
    final GroupNode added = _newGroup();
    final NoteTab tab = added.tabs.open(shown);
    _replace(group, SplitNode(_nextNodeId++, axis, group, added, 0.5));
    _activeGroupId = added.id;
    notifyListeners();
    return tab;
  }

  /// Puts [replacement] where [node] is in the tree.
  void _replace(LayoutNode node, LayoutNode replacement) {
    if (identical(_root, node)) {
      _root = replacement;
      return;
    }
    final SplitNode? parent = _parentOf(node);
    if (parent == null) {
      return;
    }
    if (identical(parent.first, node)) {
      parent.first = replacement;
    } else {
      parent.second = replacement;
    }
  }

  SplitNode? _parentOf(LayoutNode node) {
    SplitNode? found;
    void walk(LayoutNode current) {
      if (current case SplitNode(
        :final LayoutNode first,
        :final LayoutNode second,
      )) {
        if (identical(first, node) || identical(second, node)) {
          found = current;
          return;
        }
        walk(first);
        walk(second);
      }
    }

    walk(_root);
    return found;
  }

  /// Closes tab [tabId]. A group left empty is removed unless it is the
  /// last one.
  void closeTab(int tabId) {
    final GroupNode? group = groupOf(tabId);
    if (group == null) {
      return;
    }
    group.tabs.close(tabId);
    _removeIfEmpty(group);
  }

  void _removeIfEmpty(GroupNode group) {
    if (!group.tabs.isEmpty || identical(_root, group)) {
      return;
    }
    final SplitNode? parent = _parentOf(group);
    if (parent == null) {
      return;
    }
    final LayoutNode sibling = identical(parent.first, group)
        ? parent.second
        : parent.first;
    _replace(parent, sibling);
    group.tabs.removeListener(notifyListeners);
    group.tabs.dispose();
    if (_activeGroupId == group.id) {
      _activeGroupId = _firstGroup(sibling).id;
    }
    notifyListeners();
  }

  static GroupNode _firstGroup(LayoutNode node) => switch (node) {
    GroupNode() => node,
    SplitNode(:final LayoutNode first) => _firstGroup(first),
  };

  /// Opens the note closed most recently in the active group.
  NoteTab? reopenClosed() => activeGroup.tabs.reopenClosed();

  /// Moves through the tabs of the active group.
  void cycle([int step = 1]) => activeGroup.tabs.cycle(step);

  /// Sets the share of the first side of split [splitId].
  void setRatio(int splitId, double ratio) {
    void walk(LayoutNode node) {
      if (node is SplitNode) {
        if (node.id == splitId) {
          node.ratio = ratio.clamp(minRatio, 1 - minRatio);
          return;
        }
        walk(node.first);
        walk(node.second);
      }
    }

    walk(_root);
    notifyListeners();
  }

  /// Follows a rename or move, in every group.
  void retarget(VaultPath from, VaultPath to) {
    for (final GroupNode group in groups) {
      group.tabs.retarget(from, to);
    }
  }

  /// Drops the tabs of notes that are gone, in every group, and the
  /// groups they leave empty.
  void removeWithin(VaultPath path) {
    for (final GroupNode group in groups) {
      group.tabs.removeWithin(path);
    }
    for (final GroupNode group in groups) {
      _removeIfEmpty(group);
    }
  }

  /// Back to one empty group, for switching vaults.
  void clear() {
    for (final GroupNode group in groups) {
      group.tabs
        ..removeListener(notifyListeners)
        ..dispose();
    }
    _root = _newGroup();
    _activeGroupId = _root.id;
    notifyListeners();
  }

  /// Describes the layout for saving. [modeOf] gives each tab's mode.
  WorkspaceSnapshot snapshot({
    EditorMode? Function(int tabId)? modeOf,
    double? sidebarWidth,
    bool sidebarVisible = true,
    double? panelWidth,
    bool panelVisible = false,
  }) {
    LayoutSpec describe(LayoutNode node) => switch (node) {
      GroupNode(:final WorkspaceTabs tabs) => GroupSpec(
        <TabSpec>[
          for (final NoteTab tab in tabs.tabs)
            TabSpec(tab.path, mode: modeOf?.call(tab.id)),
        ],
        active: tabs.active == null
            ? 0
            : tabs.tabs.indexWhere((NoteTab t) => t.id == tabs.active!.id),
      ),
      SplitNode(
        :final SplitAxis axis,
        :final double ratio,
        :final LayoutNode first,
        :final LayoutNode second,
      ) =>
        SplitSpec(axis, ratio, describe(first), describe(second)),
    };

    final List<GroupNode> all = groups;
    return WorkspaceSnapshot(
      root: describe(_root),
      activeGroup: all.indexWhere((GroupNode g) => g.id == _activeGroupId),
      sidebarWidth: sidebarWidth,
      sidebarVisible: sidebarVisible,
      panelWidth: panelWidth,
      panelVisible: panelVisible,
    );
  }

  /// Replaces the layout with [snapshot]. Returns the mode each new tab
  /// was saved in, by tab id, for the panes to open in.
  Map<int, EditorMode> restore(WorkspaceSnapshot snapshot) {
    final Map<int, EditorMode> modes = <int, EditorMode>{};
    for (final GroupNode group in groups) {
      group.tabs
        ..removeListener(notifyListeners)
        ..dispose();
    }
    LayoutNode build(LayoutSpec spec) {
      switch (spec) {
        case GroupSpec(:final List<TabSpec> tabs, :final int active):
          final GroupNode group = _newGroup();
          final List<NoteTab> opened = <NoteTab>[];
          for (final TabSpec tab in tabs) {
            final NoteTab t = group.tabs.open(tab.path);
            opened.add(t);
            if (tab.mode case final EditorMode mode) {
              modes[t.id] = mode;
            }
          }
          if (opened.isNotEmpty) {
            group.tabs.activate(opened[active.clamp(0, opened.length - 1)].id);
          }
          return group;
        case SplitSpec(
          :final SplitAxis axis,
          :final double ratio,
          :final LayoutSpec first,
          :final LayoutSpec second,
        ):
          return SplitNode(
            _nextNodeId++,
            axis,
            build(first),
            build(second),
            ratio.clamp(minRatio, 1 - minRatio),
          );
      }
    }

    _root = build(snapshot.root);
    final List<GroupNode> all = groups;
    _activeGroupId = all[snapshot.activeGroup.clamp(0, all.length - 1)].id;
    notifyListeners();
    return modes;
  }

  @override
  void dispose() {
    for (final GroupNode group in groups) {
      group.tabs
        ..removeListener(notifyListeners)
        ..dispose();
    }
    super.dispose();
  }
}
