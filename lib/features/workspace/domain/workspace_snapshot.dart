import '../../notes/domain/editor_mode.dart';
import '../../vaults/domain/vault_path.dart';

/// How a split arranges its two sides.
enum SplitAxis {
  /// Side by side, divided by a vertical line.
  horizontal,

  /// One above the other.
  vertical,
}

/// A description of a workspace layout that can be saved and restored:
/// what tabs are open where, and how the space is divided. Only vault
/// paths; never a filesystem path.
sealed class LayoutSpec {
  const LayoutSpec();
}

/// A group of tabs.
final class GroupSpec extends LayoutSpec {
  const GroupSpec(this.tabs, {this.active = 0});

  final List<TabSpec> tabs;

  /// Index of the active tab in [tabs].
  final int active;
}

/// One open note.
final class TabSpec {
  const TabSpec(this.path, {this.mode});

  final VaultPath path;

  /// The mode it was shown in, if known.
  final EditorMode? mode;
}

/// Two parts of the space and how it is shared between them.
final class SplitSpec extends LayoutSpec {
  const SplitSpec(this.axis, this.ratio, this.first, this.second);

  final SplitAxis axis;

  /// The first part's share, between 0 and 1.
  final double ratio;
  final LayoutSpec first;
  final LayoutSpec second;
}

/// Everything the workspace restores for a vault.
final class WorkspaceSnapshot {
  const WorkspaceSnapshot({
    required this.root,
    this.activeGroup = 0,
    this.sidebarWidth,
    this.sidebarVisible = true,
    this.panelWidth,
    this.panelVisible = false,
  });

  static const WorkspaceSnapshot empty = WorkspaceSnapshot(
    root: GroupSpec(<TabSpec>[]),
  );

  final LayoutSpec root;

  /// Index of the active group, counting groups depth-first.
  final int activeGroup;

  /// Null for the default width.
  final double? sidebarWidth;
  final bool sidebarVisible;

  /// The right-hand panel (backlinks). Null for the default width.
  final double? panelWidth;
  final bool panelVisible;

  /// Every note the snapshot opens, for checking that they still exist.
  Iterable<VaultPath> get paths sync* {
    Iterable<VaultPath> walk(LayoutSpec spec) sync* {
      switch (spec) {
        case GroupSpec(:final List<TabSpec> tabs):
          for (final TabSpec tab in tabs) {
            yield tab.path;
          }
        case SplitSpec(:final LayoutSpec first, :final LayoutSpec second):
          yield* walk(first);
          yield* walk(second);
      }
    }

    yield* walk(root);
  }

  /// This snapshot without the tabs of notes that are gone. Groups left
  /// empty are dropped, and their split gives the space to the other side.
  WorkspaceSnapshot keeping(bool Function(VaultPath path) exists) {
    LayoutSpec? prune(LayoutSpec spec) {
      switch (spec) {
        case GroupSpec(:final List<TabSpec> tabs, :final int active):
          final VaultPath? activePath = active >= 0 && active < tabs.length
              ? tabs[active].path
              : null;
          final List<TabSpec> kept = <TabSpec>[
            for (final TabSpec tab in tabs)
              if (exists(tab.path)) tab,
          ];
          if (kept.isEmpty) {
            return null;
          }
          final int index = kept.indexWhere(
            (TabSpec t) => t.path == activePath,
          );
          return GroupSpec(kept, active: index < 0 ? 0 : index);
        case SplitSpec(
          :final SplitAxis axis,
          :final double ratio,
          :final LayoutSpec first,
          :final LayoutSpec second,
        ):
          final LayoutSpec? a = prune(first);
          final LayoutSpec? b = prune(second);
          if (a == null || b == null) {
            return a ?? b;
          }
          return SplitSpec(axis, ratio, a, b);
      }
    }

    return WorkspaceSnapshot(
      root: prune(root) ?? const GroupSpec(<TabSpec>[]),
      activeGroup: activeGroup,
      sidebarWidth: sidebarWidth,
      sidebarVisible: sidebarVisible,
      panelWidth: panelWidth,
      panelVisible: panelVisible,
    );
  }
}
