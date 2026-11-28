import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../vaults/domain/vault_path.dart';
import '../application/conflict_state.dart';
import '../application/vault_sync.dart';
import '../domain/conflict_data.dart';
import 'conflict_views.dart';
import 'sync_panel.dart';

/// The marks of one open vault's files: "in conflict" and "other version"
/// (M6; ADR-018, section 6). Files sync leaves on this device are not
/// listed in the app (only notes are, and every note name the app can hold
/// is portable), so they are counted in the sync panel instead. Conflict marks come from the
/// vault's own conflict data, so they show on every device, bound or not.
class VaultMarksController extends ChangeNotifier {
  /// The vault's conflict data now; null while no vault is shown.
  Future<ConflictState> Function()? _load;

  /// The shown vault's sync, when it is bound on this device; Resolve
  /// needs it.
  VaultSync? _sync;
  VaultSync? get sync => _sync;

  StreamSubscription<SyncActivity>? _changes;
  ConflictState _state = ConflictState.none;
  bool _disposed = false;
  int _generation = 0;

  ConflictState get state => _state;

  /// Shows the marks of the vault that just opened: its conflict data from
  /// [load], read again after each step of [sync].
  void show({required Future<ConflictState> Function() load, VaultSync? sync}) {
    unawaited(_changes?.cancel());
    _load = load;
    _sync = sync;
    _state = ConflictState.none;
    _changes = sync?.changes.listen((SyncActivity a) {
      if (a is SyncIdle) {
        unawaited(refresh());
      }
    });
    notifyListeners();
    unawaited(refresh());
  }

  /// No vault is shown.
  void clear() {
    unawaited(_changes?.cancel());
    _changes = null;
    _load = null;
    _sync = null;
    _state = ConflictState.none;
    _generation++;
    notifyListeners();
  }

  Future<void> refresh() async {
    final Future<ConflictState> Function()? load = _load;
    if (load == null) {
      return;
    }
    final int generation = ++_generation;
    final ConflictState next = await load();
    if (!_disposed && generation == _generation) {
      _state = next;
      notifyListeners();
    }
  }

  ConflictMark? conflictOf(VaultPath path) =>
      conflictMarkOf(_state, path.toString());

  /// The unresolved conflict [path] belongs to, as its note or its copy.
  ConflictRecord? recordOf(VaultPath path) {
    final String p = path.toString();
    for (final ConflictRecord r in _state.unresolved) {
      if (r.placed.path == p || r.copy?.path == p) {
        return r;
      }
    }
    return null;
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_changes?.cancel());
    super.dispose();
  }
}

/// Gives the views below it the marks of the open vault.
class VaultMarks extends InheritedNotifier<VaultMarksController> {
  const VaultMarks({
    super.key,
    required VaultMarksController marks,
    required super.child,
  }) : super(notifier: marks);

  static VaultMarksController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<VaultMarks>()?.notifier;
}

/// The marks of the file at [path], beside its name: in the tree, on
/// tabs, and in search results. Nothing for a folder or an ordinary note.
class PathMarks extends StatelessWidget {
  const PathMarks({super.key, required this.path, this.compact = false});

  final VaultPath path;

  /// An icon with a tooltip instead of the labelled badge, for narrow rows
  /// such as the tree and the tabs.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final VaultMarksController? marks = VaultMarks.maybeOf(context);
    if (marks == null) {
      return const SizedBox.shrink();
    }
    final ConflictMark? conflict = marks.conflictOf(path);
    if (conflict == null) {
      return const SizedBox.shrink();
    }
    final String label = conflict == ConflictMark.copy
        ? 'Another version of a note in conflict'
        : 'In conflict: another device changed it too';
    return Padding(
      padding: const EdgeInsets.only(left: Space.xs),
      child: compact
          ? Tooltip(
              message: label,
              child: Icon(
                PlumoIcons.warning,
                semanticLabel: conflict == ConflictMark.copy
                    ? 'conflict copy'
                    : 'in conflict',
                size: PlumoDensity.of(context).iconSize,
                color: PlumoColors.of(context).warning,
              ),
            )
          : ConflictBadge(mark: conflict),
    );
  }
}

/// The banner above a note that is in conflict or is a conflict's copy:
/// the note stays editable, and Resolve opens the conflicts.
class NoteConflictBanner extends StatelessWidget {
  const NoteConflictBanner({super.key, required this.path});

  final VaultPath path;

  @override
  Widget build(BuildContext context) {
    final VaultMarksController? marks = VaultMarks.maybeOf(context);
    final ConflictRecord? record = marks?.recordOf(path);
    final ConflictMark? mark = marks?.conflictOf(path);
    if (marks == null || record == null || mark == null) {
      return const SizedBox.shrink();
    }
    final VaultSync? sync = marks.sync;
    return ConflictBanner(
      record: record,
      mark: mark,
      onResolve: sync == null
          ? () => ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              const SnackBar(
                content: Text(
                  'This vault is not synced on this device, so the conflict '
                  'is resolved on a device that syncs it.',
                ),
              ),
            )
          : () async {
              await openConflicts(context, sync);
              await marks.refresh();
            },
    );
  }
}
