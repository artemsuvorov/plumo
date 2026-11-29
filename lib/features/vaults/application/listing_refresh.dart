import 'dart:async';

import '../domain/vault_change.dart';
import '../domain/vault_path.dart';

/// Whether [change] alters what is listed in [folder], whose entries are
/// [listed]: an entry appears (a file or folder written or created in it,
/// directly or deeper inside an entry it does not list yet), or a listed
/// entry is deleted or moved away.
bool changesListing(
  VaultChange change,
  VaultPath folder,
  bool Function(VaultPath entry) listed,
) {
  bool appears(VaultPath path) {
    final VaultPath? entry = entryIn(folder, path);
    return entry != null && !listed(entry);
  }

  bool goes(VaultPath path) => path.parent == folder && listed(path);

  return switch (change) {
    FileWritten(:final VaultPath path) => appears(path),
    FolderCreated(:final VaultPath path) => appears(path),
    EntryDeleted(:final VaultPath path) => goes(path),
    EntryMoved(:final VaultPath from, :final VaultPath to) =>
      goes(from) || appears(to),
  };
}

/// The entry directly in [folder] that [path] is, or lies under; null when
/// [path] is outside [folder] or is [folder] itself.
VaultPath? entryIn(VaultPath folder, VaultPath path) {
  final List<String> f = folder.segments;
  final List<String> p = path.segments;
  if (p.length <= f.length) {
    return null;
  }
  for (int i = 0; i < f.length; i++) {
    if (f[i] != p[i]) {
      return null;
    }
  }
  return folder.child(p[f.length]);
}

/// Keeps a listing in step with its vault's storage (F7, owner,
/// 2026-11-29): every change the storage makes, from any part of the app
/// (a note created from a wiki link, a file sync wrote or deleted), that
/// [affects] the listing runs [refresh]. Refreshes never overlap: changes
/// during one lead to exactly one more afterwards, so a burst of writes,
/// such as a download, costs at most two.
final class ListingRefresh {
  ListingRefresh(
    Stream<VaultChange> changes, {
    required this.affects,
    required this.refresh,
  }) {
    _subscription = changes.listen(_changed);
  }

  final bool Function(VaultChange change) affects;
  final Future<void> Function() refresh;

  late final StreamSubscription<VaultChange> _subscription;
  bool _running = false;
  bool _again = false;
  bool _closed = false;

  void _changed(VaultChange change) {
    if (_closed || !affects(change)) {
      return;
    }
    if (_running) {
      _again = true;
      return;
    }
    unawaited(_run());
  }

  Future<void> _run() async {
    _running = true;
    try {
      do {
        _again = false;
        await refresh();
      } while (_again && !_closed);
    } finally {
      _running = false;
    }
  }

  Future<void> close() {
    _closed = true;
    return _subscription.cancel();
  }
}
