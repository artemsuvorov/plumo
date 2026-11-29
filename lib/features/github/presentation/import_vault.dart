/// "Get a vault from GitHub" (F4, owner, 2026-11-29): on an empty
/// installation, or beside the vaults already here. Connect if needed,
/// choose one of the vaults Plumo's repositories hold, name it (a name
/// already used here is never reused), and it is created and downloaded.
/// No repository, branch, or binding is shown.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../sync/application/vault_import.dart';
import '../../sync/domain/remote_directory.dart';
import '../../sync/presentation/sync_panel.dart';
import '../../vaults/domain/vault.dart';
import '../application/github_accounts.dart';
import 'connect_github.dart';
import 'github_access.dart';
import 'github_scope.dart';

/// The whole flow; the imported vault, or null when nothing was imported.
/// A vault that was created but not filled is returned too, with a message
/// saying what to do.
Future<Vault?> importVaultFromGitHub(
  BuildContext context,
  VaultImport importer,
) async {
  final GitHubScope? scope = GitHubScope.maybeOf(context);
  if (scope == null) {
    return null;
  }
  if (await scope.accounts.state() is! GitHubConnected) {
    if (!context.mounted || !await connectGitHub(context)) {
      return null;
    }
  }
  if (!context.mounted) {
    return null;
  }
  // Nothing can be found before Plumo has access (F9).
  if (await ensureGitHubAccess(context) == null || !context.mounted) {
    return null;
  }
  final FoundVault? chosen = await showDialog<FoundVault>(
    context: context,
    builder: (BuildContext context) =>
        _FindDialog(importer: importer, scope: scope),
  );
  if (chosen == null || !context.mounted) {
    return null;
  }
  // Already synced here: that vault is opened, never a second copy made.
  if (chosen.localVault case final VaultId here) {
    SyncScope.scopeOf(context)?.openVault?.call(here);
    return null;
  }
  final ImportResult? result = await showDialog<ImportResult>(
    context: context,
    barrierDismissible: false,
    builder: (BuildContext context) =>
        _NameDialog(importer: importer, found: chosen),
  );
  if (!context.mounted) {
    return null;
  }
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  void say(String text) =>
      messenger.showSnackBar(SnackBar(content: Text(text)));
  switch (result) {
    case ImportDone(:final Vault vault, :final int? files):
      say(
        files == null
            ? 'Vault "${vault.name}" is on this device and syncs.'
            : 'Vault "${vault.name}" is on this device and syncs: $files '
                  'files.',
      );
      return vault;
    case ImportIncomplete(:final Vault vault, :final String message):
      say(message);
      return vault;
    case ImportRefused(:final String message):
      say(message);
      return null;
    case ImportAlreadyHere(vault: final VaultId here):
      say('That vault is already on this device. It is opened instead.');
      SyncScope.scopeOf(context)?.openVault?.call(here);
      return null;
    case ImportNameTaken() || null:
      return null;
  }
}

class _FindDialog extends StatefulWidget {
  const _FindDialog({required this.importer, required this.scope});

  final VaultImport importer;

  /// Passed in: a dialog's route need not be below the scope.
  final GitHubScope scope;

  @override
  State<_FindDialog> createState() => _FindDialogState();
}

class _FindDialogState extends State<_FindDialog> {
  FoundVaults? _found;
  String? _problem;

  @override
  void initState() {
    super.initState();
    unawaited(_find());
  }

  Future<void> _find() async {
    setState(() {
      _found = null;
      _problem = null;
    });
    try {
      final FoundVaults found = await widget.importer.find();
      if (mounted) {
        setState(() => _found = found);
      }
    } on RemoteDirectoryFailure catch (e) {
      if (mounted) {
        setState(() => _problem = e.message);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final GitHubScope scope = widget.scope;
    final PlumoTypography type = PlumoTypography.of(context);
    final PlumoColors colors = PlumoColors.of(context);
    final FoundVaults? found = _found;
    final List<Widget> children = <Widget>[];
    if (_problem case final String problem) {
      children.add(Text(problem));
    } else if (found == null) {
      children.addAll(const <Widget>[
        Text('Looking for your vaults on GitHub…'),
        SizedBox(height: Space.s),
        LinearProgressIndicator(),
      ]);
    } else {
      if (found.vaults.isEmpty) {
        children.add(
          const Text(
            'No vault was found. Plumo looks only in the repositories you '
            'let it use on GitHub. If your vault is in another one, give '
            'Plumo access to it, then look again.',
          ),
        );
      }
      for (final FoundVault v in found.vaults) {
        children.add(
          ListTile(
            leading: const Icon(PlumoIcons.vault),
            title: Text(v.suggestedName),
            subtitle: Text(
              v.syncedHere
                  ? 'Already on this device: open it'
                  : v.location.displayName,
            ),
            onTap: () => Navigator.of(context).pop(v),
          ),
        );
      }
      for (final MapEntry<RemoteLocation, String> e
          in found.unreadable.entries) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: Space.xs),
            child: Text(
              '${e.key.displayName} could not be read: ${e.value}',
              style: type.small.copyWith(color: colors.textMuted),
            ),
          ),
        );
      }
    }
    final bool settled = found != null || _problem != null;
    return AlertDialog(
      title: const Text('Get a vault from GitHub'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460, maxHeight: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        if (settled && found != null && found.vaults.isEmpty)
          TextButton(
            onPressed: () =>
                unawaited(scope.openUrl(scope.accounts.installUrl)),
            child: const Text('Give Plumo access'),
          ),
        if (settled)
          TextButton(
            onPressed: () => unawaited(_find()),
            child: const Text('Look again'),
          ),
      ],
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.importer, required this.found});

  final VaultImport importer;
  final FoundVault found;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.found.suggestedName,
  );
  String? _error;
  String? _suggestion;
  bool _busy = false;
  int _done = 0;
  int _total = 0;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _import() async {
    setState(() {
      _busy = true;
      _error = null;
      _suggestion = null;
    });
    final ImportResult r = await widget.importer.run(
      widget.found,
      _name.text,
      onProgress: (int done, int total) {
        if (mounted) {
          setState(() {
            _done = done;
            _total = total;
          });
        }
      },
    );
    if (!mounted) {
      return;
    }
    switch (r) {
      case ImportNameTaken(:final String name, :final String suggestion):
        // Explicit: the user's name stays; another is offered, not taken.
        setState(() {
          _busy = false;
          _error = 'A vault called "$name" is already on this device.';
          _suggestion = suggestion;
        });
      case ImportRefused(:final String message):
        setState(() {
          _busy = false;
          _error = message;
        });
      case ImportDone() || ImportIncomplete() || ImportAlreadyHere():
        Navigator.of(context).pop(r);
    }
  }

  @override
  Widget build(BuildContext context) {
    final String? suggestion = _suggestion;
    return AlertDialog(
      title: Text('Get "${widget.found.suggestedName}"'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              controller: _name,
              enabled: !_busy,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Name on this device',
                errorText: _error,
                errorMaxLines: 3,
              ),
              onSubmitted: _busy ? null : (_) => unawaited(_import()),
            ),
            if (suggestion != null && !_busy)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() {
                    _name.text = suggestion;
                    _error = null;
                    _suggestion = null;
                  }),
                  child: Text('Use "$suggestion"'),
                ),
              ),
            const SizedBox(height: Space.s),
            if (_busy) ...<Widget>[
              LinearProgressIndicator(
                value: _total == 0 ? null : _done / _total,
              ),
              const SizedBox(height: Space.xs),
              Text(
                _total == 0 ? 'Talking to GitHub…' : '$_done of $_total files',
              ),
            ] else
              const Text(
                'Plumo makes a new vault with this name and downloads the '
                'notes into it. Your other vaults are not changed.',
              ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : () => unawaited(_import()),
          child: const Text('Get vault'),
        ),
      ],
    );
  }
}
