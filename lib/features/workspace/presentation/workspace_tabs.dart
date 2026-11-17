import 'package:flutter/foundation.dart';

import '../../vaults/domain/vault_path.dart';

/// One open note in the workspace.
@immutable
final class NoteTab {
  const NoteTab(this.id, this.path);

  /// Stable while the tab is open, also across renames.
  final int id;
  final VaultPath path;

  NoteTab at(VaultPath path) => NoteTab(id, path);

  @override
  String toString() => 'NoteTab($id, $path)';
}

/// The open notes of the workspace, their order, and the active one.
///
/// A note is open in at most one tab: opening it again activates its tab.
/// Closed notes are remembered so they can be reopened. Paths follow
/// renames and moves; deleted notes lose their tabs.
class WorkspaceTabs extends ChangeNotifier {
  /// [nextId] hands out tab ids; groups of one workspace share it, so ids
  /// are unique across groups.
  WorkspaceTabs({int Function()? nextId}) : _nextIdOf = nextId;

  final int Function()? _nextIdOf;
  final List<NoteTab> _tabs = <NoteTab>[];
  final List<VaultPath> _closed = <VaultPath>[];
  int? _activeId;
  int _nextId = 0;

  /// How many closed notes are remembered for reopening.
  static const int closedMemory = 20;

  List<NoteTab> get tabs => List<NoteTab>.unmodifiable(_tabs);
  bool get isEmpty => _tabs.isEmpty;

  NoteTab? get active {
    for (final NoteTab tab in _tabs) {
      if (tab.id == _activeId) {
        return tab;
      }
    }
    return null;
  }

  /// Whether a closed note can be reopened.
  bool get canReopen => _closed.isNotEmpty;

  NoteTab? tabFor(VaultPath path) {
    for (final NoteTab tab in _tabs) {
      if (tab.path == path) {
        return tab;
      }
    }
    return null;
  }

  int _indexOf(int id) => _tabs.indexWhere((NoteTab t) => t.id == id);

  /// Shows [path]: activates its tab, or opens a new one right after the
  /// active tab.
  NoteTab open(VaultPath path) {
    final NoteTab? existing = tabFor(path);
    if (existing != null) {
      activate(existing.id);
      return existing;
    }
    final NoteTab tab = NoteTab(_nextIdOf?.call() ?? _nextId++, path);
    final int activeIndex = _activeId == null ? -1 : _indexOf(_activeId!);
    _tabs.insert(activeIndex < 0 ? _tabs.length : activeIndex + 1, tab);
    _closed.remove(path);
    _activeId = tab.id;
    notifyListeners();
    return tab;
  }

  void activate(int id) {
    if (_activeId != id && _indexOf(id) >= 0) {
      _activeId = id;
      notifyListeners();
    }
  }

  /// Closes the tab [id] and remembers its note for [reopenClosed]. The
  /// tab to the right becomes active, or the one to the left.
  void close(int id) {
    final int index = _indexOf(id);
    if (index < 0) {
      return;
    }
    final NoteTab removed = _tabs.removeAt(index);
    _closed
      ..remove(removed.path)
      ..add(removed.path);
    if (_closed.length > closedMemory) {
      _closed.removeAt(0);
    }
    if (_activeId == id) {
      _activeId = _tabs.isEmpty
          ? null
          : _tabs[index < _tabs.length ? index : _tabs.length - 1].id;
    }
    notifyListeners();
  }

  /// Opens the note closed most recently, if any.
  NoteTab? reopenClosed() {
    while (_closed.isNotEmpty) {
      final VaultPath path = _closed.removeLast();
      if (tabFor(path) == null) {
        return open(path);
      }
    }
    return null;
  }

  /// Activates the next tab, wrapping around; [step] -1 goes back.
  void cycle([int step = 1]) {
    if (_tabs.length < 2 || _activeId == null) {
      return;
    }
    final int index = _indexOf(_activeId!);
    activate(_tabs[(index + step) % _tabs.length].id);
  }

  /// Moves the tab [id] to position [index] among the tabs.
  void move(int id, int index) {
    final int from = _indexOf(id);
    if (from < 0) {
      return;
    }
    final NoteTab tab = _tabs.removeAt(from);
    _tabs.insert(index.clamp(0, _tabs.length), tab);
    notifyListeners();
  }

  /// Follows a rename or move of [from] (a note, or a folder with notes in
  /// it) to [to], for open tabs and remembered closed notes.
  void retarget(VaultPath from, VaultPath to) {
    VaultPath rebased(VaultPath path) {
      VaultPath result = to;
      for (final String segment in path.segments.skip(from.segments.length)) {
        result = result.child(segment);
      }
      return result;
    }

    bool changed = false;
    for (int i = 0; i < _tabs.length; i++) {
      if (_tabs[i].path.isWithin(from)) {
        _tabs[i] = _tabs[i].at(rebased(_tabs[i].path));
        changed = true;
      }
    }
    for (int i = 0; i < _closed.length; i++) {
      if (_closed[i].isWithin(from)) {
        _closed[i] = rebased(_closed[i]);
      }
    }
    if (changed) {
      notifyListeners();
    }
  }

  /// Closes the tabs of [path] and everything below it, which no longer
  /// exist. They are not remembered for reopening.
  void removeWithin(VaultPath path) {
    final int? activeIndex = _activeId == null ? null : _indexOf(_activeId!);
    final bool activeGone = active?.path.isWithin(path) ?? false;
    _tabs.removeWhere((NoteTab t) => t.path.isWithin(path));
    _closed.removeWhere((VaultPath p) => p.isWithin(path));
    if (activeGone) {
      _activeId = _tabs.isEmpty
          ? null
          : _tabs[(activeIndex ?? 0).clamp(0, _tabs.length - 1)].id;
    }
    notifyListeners();
  }

  /// Forgets every tab, for switching vaults.
  void clear() {
    _tabs.clear();
    _closed.clear();
    _activeId = null;
    notifyListeners();
  }
}
