import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../vaults/domain/vault.dart';
import '../../../design/design.dart';
import '../application/conflict_state.dart';
import '../application/sync_safety.dart';
import '../application/sync_step.dart';
import '../application/sync_services.dart';
import '../application/vault_sync.dart';
import '../domain/remote_access.dart';
import 'conflict_views.dart';
import 'sync_bar.dart';
import 'sync_status.dart';

/// The app's sync for the views below it; absent where sync is not set up,
/// as in most widget tests.
class SyncScope extends InheritedWidget {
  const SyncScope({
    super.key,
    required this.services,
    this.setUp,
    this.offerSetUp,
    this.providerName,
    this.importVault,
    this.openVault,
    required super.child,
  });

  final SyncServices services;

  /// What a vault without a binding offers to set sync up, such as
  /// "Sync with GitHub" (M7); [onDone] attaches the new binding's sync.
  final Widget Function(VaultId vault, VoidCallback onDone)? setUp;

  /// Starts setting sync up on [vault] from anywhere, such as right after
  /// it was created; null when no provider is configured.
  final Future<void> Function(BuildContext context, VaultId vault)? offerSetUp;

  /// The configured provider's name for the user, such as "GitHub" (F5);
  /// sync itself names none.
  final String? providerName;

  /// Gets a vault that exists remotely as a new vault here (F4): the
  /// vault, created and downloaded, or null. Null when no provider is
  /// configured.
  final Future<Vault?> Function(BuildContext context)? importVault;

  /// Shows another vault, as if the user had chosen it: for "Open the
  /// vault that already syncs with this" (owner, 2026-11-29).
  final void Function(VaultId vault)? openVault;

  /// What the import action says, such as "Get a vault from GitHub".
  String get importLabel => switch (providerName) {
    final String name => 'Get a vault from $name',
    null => 'Get a synced vault',
  };

  static SyncServices? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SyncScope>()?.services;

  static SyncScope? scopeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SyncScope>();

  @override
  bool updateShouldNotify(SyncScope oldWidget) =>
      services != oldWidget.services ||
      setUp != oldWidget.setUp ||
      offerSetUp != oldWidget.offerSetUp ||
      providerName != oldWidget.providerName ||
      importVault != oldWidget.importVault ||
      openVault != oldWidget.openVault;
}

/// After [vault] was created: offers to set sync up on it, when a provider
/// is configured (M7); nothing otherwise.
void offerSyncForNewVault(BuildContext context, Vault vault) {
  final SyncScope? scope = SyncScope.scopeOf(context);
  final Future<void> Function(BuildContext, VaultId)? offer = scope?.offerSetUp;
  if (offer == null) {
    return;
  }
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        'Vault "${vault.name}" created. Sync it to use it on your other '
        'devices.',
      ),
      duration: const Duration(seconds: 8),
      action: SnackBarAction(
        label: switch (scope?.providerName) {
          final String name => 'Sync with $name',
          null => 'Set up sync',
        },
        onPressed: () => unawaited(offer(context, vault.id)),
      ),
    ),
  );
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

/// Offered on a vault without a binding whose folder holds a synced vault
/// that lost its own folder (ADR-015, section 3).
class RelinkOffer extends StatelessWidget {
  const RelinkOffer({super.key, required this.onRelink});

  final VoidCallback onRelink;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.s,
        vertical: Space.xs,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            'This folder holds a synced vault whose folder was moved or is '
            'missing.',
            style: PlumoTypography.of(context).small,
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: onRelink,
              child: const Text('Relink sync to this folder'),
            ),
          ),
        ],
      ),
    );
  }
}

/// What Relink would change, before anything does (ADR-015, section 3,
/// step 4). More than half of the notes missing is said plainly.
class RelinkDialog extends StatelessWidget {
  const RelinkDialog({super.key, required this.preview});

  final RelinkPreview preview;

  @override
  Widget build(BuildContext context) {
    String n(int count, String what) =>
        '$count ${count == 1 ? 'note' : 'notes'} $what';
    return AlertDialog(
      // Scrolls on a small screen with the keyboard open (CI, 2026-11-30).
      scrollable: true,
      title: const Text('Relink sync to this folder?'),
      content: Text(
        <String>[
          'Compared with what was last synced:',
          n(preview.added.length, 'added'),
          n(preview.changed.length, 'changed'),
          n(preview.missing.length, 'missing'),
          if (preview.massDeletion != null)
            '\nMost of the notes are missing here. If you relink, the next '
                'sync deletes them on every device.',
        ].join('\n'),
      ),
      actions: <Widget>[
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(
            preview.massDeletion == null ? 'Relink' : 'Relink and delete them',
          ),
        ),
      ],
    );
  }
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

  /// Relink offered for this vault, which has no binding of its own.
  RelinkPreview? _relink;

  /// Whether sync can be set up on this vault, which has no binding.
  bool _canSetUp = false;

  StreamSubscription<VaultId>? _attachedSub;
  SyncServices? _services;

  /// The vault the panel last bound to. A vault without sync has no
  /// [VaultSync] before or after, so the sync alone cannot tell a new
  /// vault, or the first build, from an unchanged one.
  VaultId? _boundTo;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final SyncServices? services = SyncScope.maybeOf(context);
    if (!identical(services, _services)) {
      unawaited(_attachedSub?.cancel());
      _services = services;
      // Sync set up from elsewhere (after a vault was created) shows here.
      _attachedSub = services?.attachedVaults.listen((VaultId v) {
        if (mounted && v == widget.vault) {
          setState(_bind);
        }
      });
    }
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
    if (identical(sync, _sync) && _boundTo == widget.vault) {
      return;
    }
    _unbind();
    _sync = sync;
    _boundTo = widget.vault;
    // Offers belong to the vault they were found for.
    _relink = null;
    _canSetUp = false;
    if (sync == null) {
      unawaited(_offerRelink());
    } else {
      _status = SyncStatusController(sync);
      _changes = sync.changes.listen((SyncActivity a) {
        if (a is SyncIdle) {
          unawaited(_countConflicts());
        }
      });
      unawaited(_countConflicts());
    }
  }

  Future<void> _offerRelink() async {
    final SyncServices? services = SyncScope.maybeOf(context);
    final VaultId vault = widget.vault;
    final RelinkPreview? offer = await services?.relinkOffer(vault);
    final bool canSetUp =
        offer == null && (await services?.canSetUp(vault) ?? false);
    if (mounted && widget.vault == vault && _sync == null) {
      setState(() {
        _relink = offer;
        _canSetUp = canSetUp;
      });
    }
  }

  Future<void> _doRelink(RelinkPreview preview) async {
    final SyncServices? services = SyncScope.maybeOf(context);
    final bool? yes = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => RelinkDialog(preview: preview),
    );
    if (!(yes ?? false) || services == null) {
      return;
    }
    await services.relink(
      preview,
      confirmedDeletion: preview.massDeletion != null,
    );
    if (mounted) {
      setState(() => _relink = null);
      _bind();
    }
  }

  Future<void> _makeIndependent(VaultId other) async {
    final SyncServices? services = SyncScope.maybeOf(context);
    final bool? yes = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        // Scrolls on a small screen with the keyboard open (CI, 2026-11-30).
        scrollable: true,
        title: const Text('Make the other folder an independent copy?'),
        content: const Text(
          'The other folder gets a sync identity of its own: it is no '
          'longer this vault, and it is not synced until you set that up. '
          'Its notes are not changed. This folder keeps syncing.',
        ),
        actions: <Widget>[
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Make independent'),
          ),
        ],
      ),
    );
    if ((yes ?? false) && services != null) {
      await services.makeIndependent(other);
      await _status?.syncNow();
    }
  }

  Future<void> _useMoved(
    RemoteDiagnosis diagnosis,
    SyncStatusController status,
  ) async {
    final SyncServices? services = SyncScope.maybeOf(context);
    final bool? yes = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        // Scrolls on a small screen with the keyboard open (CI, 2026-11-30).
        scrollable: true,
        title: const Text("Use the repository's new address?"),
        content: Text(
          '${diagnosis.message}\n\nThis vault then syncs with '
          '${diagnosis.movedName ?? diagnosis.movedTo}.',
        ),
        actions: <Widget>[
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Use the new address'),
          ),
        ],
      ),
    );
    if ((yes ?? false) &&
        services != null &&
        await services.useMovedRemote(widget.vault, diagnosis)) {
      await status.syncNow();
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
    unawaited(_attachedSub?.cancel());
    _unbind();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final SyncStatusController? status = _status;
    final VaultSync? sync = _sync;
    if (status == null || sync == null) {
      final Widget Function(VaultId, VoidCallback)? setUp = SyncScope.scopeOf(
        context,
      )?.setUp;
      return switch (_relink) {
        final RelinkPreview p => RelinkOffer(onRelink: () => _doRelink(p)),
        null when _canSetUp && setUp != null => setUp(widget.vault, () {
          if (mounted) {
            setState(() => _canSetUp = false);
            _bind();
          }
        }),
        null => const SizedBox.shrink(),
      };
    }
    return ListenableBuilder(
      listenable: status,
      builder: (BuildContext context, Widget? _) => SyncBar(
        status: status,
        conflicts: _conflicts,
        localOnly: _localOnly,
        onOpenConflicts: () async {
          await openConflicts(context, sync);
          await _countConflicts();
        },
        // Two folders carry this vault's identity: one of them (the
        // other) can become an independent copy (ADR-015, section 3a).
        extraActions: <({String label, VoidCallback run})>[
          // The repository was renamed or transferred: followed only after
          // the user agreed (ADR-017, section 3).
          if (status.activity case SyncIdle(
            last: SyncTransportFailed(
              diagnosis: final RemoteDiagnosis diagnosis,
            ),
          ))
            if (diagnosis.movedTo != null)
              (
                label: 'Use the new address',
                run: () => unawaited(_useMoved(diagnosis, status)),
              ),
          if (status.activity case SyncIdle(
            last: SyncNotStarted(
              detail: BindingDuplicated(:final List<VaultId> vaults),
            ),
          ))
            for (final VaultId other in vaults)
              if (other != widget.vault)
                (
                  label: 'Make the other folder independent',
                  run: () => unawaited(_makeIndependent(other)),
                ),
          // Another vault here syncs with the same remote (owner,
          // 2026-11-29): offered to open, never replaced.
          if (status.activity case SyncIdle(
            last: SyncNotStarted(
              detail: BindingSharesRemote(:final List<VaultId> vaults),
            ),
          ))
            if (SyncScope.scopeOf(context)?.openVault
                case final void Function(VaultId) open)
              for (final VaultId other in vaults)
                (label: 'Open the other vault', run: () => open(other)),
        ],
      ),
    );
  }
}
