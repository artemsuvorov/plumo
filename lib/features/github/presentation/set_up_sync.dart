/// "Sync with GitHub" on a vault that has no binding (M7, slice 8): the
/// first user entry point. Connect if needed, choose or create a
/// repository, see what will happen, then upload, download, or reconnect.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../sync/application/sync_setup.dart';
import '../../sync/domain/remote_directory.dart';
import '../../sync/presentation/sync_panel.dart';
import '../../vaults/domain/vault.dart';
import '../application/github_accounts.dart';
import '../domain/github_models.dart';
import 'connect_github.dart';
import 'github_scope.dart';
import 'repository_picker.dart';

/// Offered under a vault without a binding, where GitHub is configured.
class SetUpSyncOffer extends StatelessWidget {
  const SetUpSyncOffer({super.key, required this.vault, required this.onDone});

  final VaultId vault;

  /// Called after sync was set up, so the panel attaches it.
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final GitHubScope? scope = GitHubScope.maybeOf(context);
    if (scope == null || !scope.accounts.configured) {
      return const SizedBox.shrink();
    }
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoTypography type = PlumoTypography.of(context);
    return Padding(
      padding: const EdgeInsets.all(Space.s),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.raised,
          border: Border.all(color: colors.border),
          borderRadius: BorderRadius.circular(Radii.control),
        ),
        child: Padding(
          padding: const EdgeInsets.all(Space.m),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(PlumoIcons.notSynced, color: colors.textMuted),
                  const SizedBox(width: Space.s),
                  Expanded(child: Text('Not synced', style: type.label)),
                ],
              ),
              const SizedBox(height: Space.xs),
              Text(
                'This vault is only on this device. Sync it with a private '
                'GitHub repository to use it on your other devices.',
                style: type.small.copyWith(color: colors.textMuted),
              ),
              const SizedBox(height: Space.s),
              FilledButton.tonalIcon(
                icon: const Icon(PlumoIcons.sync),
                label: const Text('Sync with GitHub'),
                onPressed: () async {
                  final Vault? v = await scope.vaultOf(vault);
                  if (v != null &&
                      context.mounted &&
                      await setUpSync(context, v)) {
                    onDone();
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The whole flow; true when sync is now set up on [vault].
Future<bool> setUpSync(BuildContext context, Vault vault) async {
  final GitHubScope scope = GitHubScope.maybeOf(context)!;
  final GitHubAccounts accounts = scope.accounts;
  if (await accounts.state() is! GitHubConnected) {
    if (!context.mounted || !await connectGitHub(context)) {
      return false;
    }
  }
  if (!context.mounted) {
    return false;
  }
  final GitHubRepository? repo = await chooseRepository(
    context,
    vaultName: vault.name,
  );
  if (repo == null || !context.mounted) {
    return false;
  }
  final SetupPlan plan;
  try {
    plan = await scope.setup.plan(
      vault.id,
      await scope.directory.locationOf(repo),
    );
  } on RemoteDirectoryFailure catch (e) {
    if (context.mounted) {
      _say(context, e.message);
    }
    return false;
  }
  if (!context.mounted) {
    return false;
  }
  final bool? go = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) => _PlanDialog(vault: vault, plan: plan),
  );
  if (!(go ?? false) || !context.mounted) {
    return false;
  }
  if (plan case SetupAlreadyHere(vault: final VaultId other)) {
    // Never a second vault on one remote: the one that syncs is opened.
    SyncScope.scopeOf(context)?.openVault?.call(other);
    return false;
  }
  final SetupResult result =
      await showDialog<SetupResult>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext context) => _RunDialog(
          run: (void Function(int, int) progress) =>
              scope.setup.run(vault, plan, onProgress: progress),
        ),
      ) ??
      const SetupFailed('Stopped.');
  if (!context.mounted) {
    return false;
  }
  switch (result) {
    case SetupDone(:final int? files):
      _say(
        context,
        files == null
            ? 'Sync is set up with ${repo.fullName}.'
            : 'Sync is set up with ${repo.fullName}: $files files.',
      );
      return true;
    case SetupNotPublished(:final String message):
      // Set up on this device: the panel attaches it, and its status
      // says the notes are not on GitHub yet.
      _say(context, message);
      return true;
    case SetupFailed(:final String message):
      _say(context, message);
      return false;
  }
}

void _say(BuildContext context, String message) {
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }
}

class _PlanDialog extends StatelessWidget {
  const _PlanDialog({required this.vault, required this.plan});

  final Vault vault;
  final SetupPlan plan;

  @override
  Widget build(BuildContext context) {
    final String name = plan.location.displayName;
    final (String title, String text, String? action) = switch (plan) {
      SetupUpload() => (
        'Sync "${vault.name}" with $name?',
        'Plumo uploads this vault\'s notes to $name and keeps them in sync. '
            'Only Markdown notes and Plumo\'s .plumo folder are synced; other '
            'files stay on this device.',
        'Upload and sync',
      ),
      SetupDownload() => (
        'Download the vault in $name here?',
        'Plumo downloads the vault in $name into "${vault.name}", which is '
            'empty, and keeps them in sync.',
        'Download and sync',
      ),
      SetupReconnect() => (
        'Reconnect "${vault.name}" with $name?',
        '$name holds this vault, but this device no longer has its sync '
            'history. Plumo compares the two without deleting or '
            'overwriting anything: files that differ are kept as conflicts, '
            'and files on one side only are listed for you to keep or remove '
            'before anything is sent.',
        'Reconnect',
      ),
      SetupAlreadyHere() => (
        'Already synced on this device',
        'Another vault on this device already syncs with $name. Two vaults '
            'here never sync with the same place, so nothing was changed. '
            'Open that vault to work with its notes.',
        'Open that vault',
      ),
      SetupRefused(:final String reason) => (
        'This repository cannot be used',
        reason,
        null,
      ),
    };
    return AlertDialog(
      title: Text(title),
      content: Text(text),
      actions: <Widget>[
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(action == null ? 'Close' : 'Cancel'),
        ),
        if (action != null)
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
      ],
    );
  }
}

class _RunDialog extends StatefulWidget {
  const _RunDialog({required this.run});

  final Future<SetupResult> Function(void Function(int, int) progress) run;

  @override
  State<_RunDialog> createState() => _RunDialogState();
}

class _RunDialogState extends State<_RunDialog> {
  int _done = 0;
  int _total = 0;

  @override
  void initState() {
    super.initState();
    unawaited(() async {
      final SetupResult r = await widget.run((int done, int total) {
        if (mounted) {
          setState(() {
            _done = done;
            _total = total;
          });
        }
      });
      if (mounted) {
        Navigator.of(context).pop(r);
      }
    }());
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Setting up sync'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        LinearProgressIndicator(value: _total == 0 ? null : _done / _total),
        const SizedBox(height: Space.xs),
        Text(_total == 0 ? 'Talking to GitHub…' : '$_done of $_total files'),
      ],
    ),
  );
}
