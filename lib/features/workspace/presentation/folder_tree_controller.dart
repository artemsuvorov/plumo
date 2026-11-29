import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../notes/application/note_service.dart';
import '../../vaults/application/listing_refresh.dart';
import '../../vaults/domain/vault_change.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../../vaults/presentation/vault_browser_view_model.dart';
import '../../vaults/presentation/vault_list_view_model.dart';

/// One visible row of the folder tree.
@immutable
final class TreeRow {
  const TreeRow(this.entry, this.depth, {this.expanded = false});

  final VaultEntry entry;

  /// 0 for entries at the vault root.
  final int depth;

  /// For a folder: whether its contents are shown below it.
  final bool expanded;

  VaultPath get path => entry.path;
  bool get isFolder => entry.isDirectory;
}

/// The folder tree of one vault in the workspace sidebar: which folders
/// are expanded, their listings, the selected row, and the actions on
/// entries.
///
/// Listings are read lazily when a folder is expanded and read again after
/// every action, so the tree shows what is on disk. Paths in the tree are
/// vault paths; the controller never sees a filesystem path.
class FolderTreeController extends ChangeNotifier {
  FolderTreeController(this.notes) {
    // Whatever changes the vault, the tree follows (F7): a note created
    // from a wiki link, files sync wrote, moved, or deleted.
    _follow = ListingRefresh(
      notes.changes,
      affects: _affects,
      refresh: () async {
        if (!_disposed && _loaded) {
          await refresh();
        }
      },
    );
  }

  final NoteService notes;
  late final ListingRefresh _follow;

  final Set<VaultPath> _expanded = <VaultPath>{};
  final Map<VaultPath, List<VaultEntry>> _listings =
      <VaultPath, List<VaultEntry>>{};
  String? _failure;
  VaultPath? _selected;
  bool _loaded = false;
  bool _disposed = false;

  /// Whether the vault root has been listed once.
  bool get loaded => _loaded;

  /// Why the vault root could not be listed, if it could not.
  String? get failure => _failure;

  /// The selected row: the note shown, or a folder chosen in the tree.
  VaultPath? get selected => _selected;

  bool isExpanded(VaultPath folder) => _expanded.contains(folder);

  /// The rows to show, depth-first, folders before notes.
  List<TreeRow> get rows {
    final List<TreeRow> rows = <TreeRow>[];
    void addChildren(VaultPath folder, int depth) {
      for (final VaultEntry entry
          in _listings[folder] ?? const <VaultEntry>[]) {
        final bool expanded = entry.isDirectory && isExpanded(entry.path);
        rows.add(TreeRow(entry, depth, expanded: expanded));
        if (expanded) {
          addChildren(entry.path, depth + 1);
        }
      }
    }

    addChildren(VaultPath.root, 0);
    return rows;
  }

  /// The folder new notes and folders go into. The rule is explicit and
  /// the selection is always highlighted, so the destination is visible:
  /// a selected folder takes them inside, a selected note puts them
  /// beside it, and with nothing selected they go to the vault root.
  VaultPath get targetFolder {
    final VaultPath? selected = _selected;
    if (selected == null) {
      return VaultPath.root;
    }
    final bool isFolder =
        _listings[selected.parent]?.any(
          (VaultEntry e) => e.path == selected && e.isDirectory,
        ) ??
        false;
    return isFolder ? selected : selected.parent;
  }

  /// Lists the vault root and every expanded folder again.
  Future<void> refresh() async {
    try {
      _listings[VaultPath.root] = await _list(VaultPath.root);
      _failure = null;
    } on StorageFailure catch (failure) {
      _failure = failure.message;
    }
    _loaded = true;
    for (final VaultPath folder in _expanded.toList()) {
      try {
        _listings[folder] = await _list(folder);
      } on StorageFailure {
        // A folder that went away is collapsed rather than shown broken.
        _expanded.remove(folder);
        _listings.remove(folder);
      }
    }
    _expanded.removeWhere((VaultPath f) => !_listings.containsKey(f));
    _notify();
  }

  Future<List<VaultEntry>> _list(VaultPath folder) async =>
      VaultBrowserViewModel.visibleEntries(await notes.storage.list(folder));

  /// Shows or hides the contents of [folder].
  Future<void> toggle(VaultPath folder) async {
    if (_expanded.remove(folder)) {
      _notify();
      return;
    }
    await expand(folder);
  }

  /// Shows the contents of [folder] and of every folder above it.
  Future<void> expand(VaultPath folder) async {
    final List<VaultPath> chain = <VaultPath>[];
    for (VaultPath f = folder; !f.isRoot; f = f.parent) {
      chain.insert(0, f);
    }
    for (final VaultPath f in chain) {
      if (!_listings.containsKey(f)) {
        try {
          _listings[f] = await _list(f);
        } on StorageFailure {
          break;
        }
      }
      _expanded.add(f);
    }
    _notify();
  }

  /// Deselects, so new notes and folders go to the vault root.
  void clearSelection() {
    if (_selected != null) {
      _selected = null;
      _notify();
    }
  }

  /// Closes every folder.
  void collapseAll() {
    if (_expanded.isNotEmpty) {
      _expanded.clear();
      _notify();
    }
  }

  /// Selects [path] and reveals it by expanding the folders above it.
  Future<void> select(VaultPath? path) async {
    _selected = path;
    if (path != null && !path.parent.isRoot) {
      await expand(path.parent);
    } else {
      _notify();
    }
  }

  Future<VaultActionResult<VaultPath>> createNote() async {
    final VaultPath folder = targetFolder;
    final VaultActionResult<VaultPath> result = await _act(
      () => notes.createUntitledNote(folder),
    );
    if (result is VaultActionDone<VaultPath>) {
      await select(result.value);
    }
    return result;
  }

  Future<VaultActionResult<VaultPath>> createFolder() async {
    final VaultPath folder = targetFolder;
    final VaultActionResult<VaultPath> result = await _act(
      () => notes.createUntitledFolder(folder),
    );
    if (result is VaultActionDone<VaultPath>) {
      await select(result.value);
    }
    return result;
  }

  Future<VaultActionResult<VaultPath>> rename(VaultPath path, String name) =>
      _relocated(path, () => notes.rename(path, name));

  Future<VaultActionResult<VaultPath>> move(
    VaultPath path,
    VaultPath destination,
  ) => _relocated(path, () => notes.move(path, destination));

  Future<VaultActionResult<DeletionImpact>> deletionImpact(
    VaultPath path,
  ) async {
    try {
      return VaultActionDone<DeletionImpact>(await notes.deletionImpact(path));
    } on StorageFailure catch (failure) {
      return VaultActionFailed<DeletionImpact>(failure.message);
    }
  }

  Future<VaultActionResult<void>> delete(VaultPath path) async {
    final VaultActionResult<void> result = await _act(() => notes.delete(path));
    final VaultPath? selected = _selected;
    if (result is VaultActionDone<void> &&
        selected != null &&
        selected.isWithin(path)) {
      _selected = null;
      _notify();
    }
    return result;
  }

  /// The visible folders directly inside [folder], for choosing where to
  /// move something.
  Future<VaultActionResult<List<VaultPath>>> subfolders(
    VaultPath folder,
  ) async {
    try {
      return VaultActionDone<List<VaultPath>>(<VaultPath>[
        for (final VaultEntry entry in await _list(folder))
          if (entry.isDirectory) entry.path,
      ]);
    } on StorageFailure catch (failure) {
      return VaultActionFailed<List<VaultPath>>(failure.message);
    }
  }

  /// Runs a rename or move and keeps the selection and the expanded
  /// folders on the entry at its new place.
  Future<VaultActionResult<VaultPath>> _relocated(
    VaultPath from,
    Future<VaultPath> Function() action,
  ) async {
    // Taken before the action: the refresh after it forgets folders that
    // are no longer at their old place.
    final Set<VaultPath> moved = <VaultPath>{
      for (final VaultPath f in _expanded)
        if (f.isWithin(from)) f,
    };
    final VaultPath? selected = _selected;
    final VaultActionResult<VaultPath> result = await _act(action);
    if (result case VaultActionDone<VaultPath>(:final VaultPath value)) {
      _expanded
        ..removeAll(moved)
        ..addAll(<VaultPath>[
          for (final VaultPath f in moved) _rebase(f, from, value),
        ]);
      if (selected != null && selected.isWithin(from)) {
        _selected = _rebase(selected, from, value);
      }
      await refresh();
      if (!value.parent.isRoot) {
        await expand(value.parent);
      }
    }
    return result;
  }

  static VaultPath _rebase(VaultPath path, VaultPath from, VaultPath to) {
    VaultPath result = to;
    for (final String segment in path.segments.skip(from.segments.length)) {
      result = result.child(segment);
    }
    return result;
  }

  Future<VaultActionResult<T>> _act<T>(Future<T> Function() action) async {
    VaultActionResult<T> result;
    try {
      result = VaultActionDone<T>(await action());
    } on NoteActionRejected catch (error) {
      result = VaultActionFailed<T>(error.message);
    } on StorageFailure catch (error) {
      result = VaultActionFailed<T>(error.message);
    }
    await refresh();
    return result;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Whether [change] alters a listing the tree holds.
  bool _affects(VaultChange change) {
    for (final MapEntry<VaultPath, List<VaultEntry>> l in _listings.entries) {
      if (changesListing(
        change,
        l.key,
        (VaultPath entry) => l.value.any((VaultEntry e) => e.path == entry),
      )) {
        return true;
      }
    }
    return false;
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_follow.close());
    super.dispose();
  }
}
