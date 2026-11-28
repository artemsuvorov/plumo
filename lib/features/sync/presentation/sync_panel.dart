import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../vaults/domain/vault.dart';
import '../application/conflict_state.dart';
import '../application/sync_services.dart';
import '../application/vault_sync.dart';
import 'conflict_views.dart';
import 'sync_bar.dart';
import 'sync_status.dart';

/// The app's sync for the views below it; absent where sync is not set up,
/// as in most widget tests.
class SyncScope extends InheritedWidget {
  const SyncScope({super.key, required this.services, required super.child});

  final SyncServices services;

  static SyncServices? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SyncScope>()?.services;

  @override
  bool updateShouldNotify(SyncScope oldWidget) =>
      services != oldWidget.services;
}

/// The conflict views' controller over a vault's sync.
ConflictsController conflictsControllerOf(VaultSync sync) =>
    ConflictsController(
      load: sync.conflicts,
      localVersions: sync.localVersions,
      readObject: sync.conflictObject,
      readFile: sync.fileBytes,
      resolve: (String id, plan) => sync.resolve(id, plan.choice, plan.outcome),
      restore: sync.restore,
    );

/// Opens the conflicts list of [sync]'s vault.
Future<void> openConflicts(BuildContext context, VaultSync sync) async {
  final ConflictsController controller = conflictsControllerOf(sync);
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Conflicts')),
        body: ConflictsPage(controller: controller),
      ),
    ),
  );
  controller.dispose();
}

/// The sync status of [vault] with its actions, or nothing when the vault
/// is not bound on this device. Keeps the number of unresolved conflicts
/// current after each step.
class SyncPanel extends StatefulWidget {
  const SyncPanel({super.key, required this.vault});

  final VaultId vault;

  @override
  State<SyncPanel> createState() => _SyncPanelState();
}

class _SyncPanelState extends State<SyncPanel> {
  VaultSync? _sync;
  SyncStatusController? _status;
  StreamSubscription<SyncActivity>? _changes;
  int _conflicts = 0;
  int _localOnly = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind();
  }

  @override
  void didUpdateWidget(SyncPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.vault != widget.vault) {
      _bind();
    }
  }

  void _bind() {
    final VaultSync? sync = SyncScope.maybeOf(context)?.of(widget.vault);
    if (identical(sync, _sync)) {
      return;
    }
    _unbind();
    _sync = sync;
    if (sync != null) {
      _status = SyncStatusController(sync);
      _changes = sync.changes.listen((SyncActivity a) {
        if (a is SyncIdle) {
          unawaited(_countConflicts());
        }
      });
      unawaited(_countConflicts());
    }
  }

  Future<void> _countConflicts() async {
    final VaultSync? sync = _sync;
    if (sync == null) {
      return;
    }
    final ConflictState state = await sync.conflicts();
    int localOnly = _localOnly;
    try {
      localOnly = await sync.localOnlyFiles();
    } on Object {
      // Shown as before; the count is a hint.
    }
    if (mounted && identical(sync, _sync)) {
      setState(() {
        _conflicts = state.unresolved.length;
        _localOnly = localOnly;
      });
    }
  }

  void _unbind() {
    unawaited(_changes?.cancel());
    _changes = null;
    _status?.dispose();
    _status = null;
  }

  @override
  void dispose() {
    _unbind();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final SyncStatusController? status = _status;
    final VaultSync? sync = _sync;
    if (status == null || sync == null) {
      return const SizedBox.shrink();
    }
    return SyncBar(
      status: status,
      conflicts: _conflicts,
      localOnly: _localOnly,
      onOpenConflicts: () async {
        await openConflicts(context, sync);
        await _countConflicts();
      },
    );
  }
}
