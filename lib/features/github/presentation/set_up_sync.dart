/// "Sync with GitHub" on a vault that has no binding (M7; redesigned after
/// the owner's manual testing, 2026-11-29). One guided journey, in one
/// dialog: connect if needed, give Plumo access if it has none (F9),
/// choose where (a new private repository by default, its name checked as
/// it is typed, F6), see what will happen in plain words, then watch it
/// run to a clear end. No branch, binding, or installation is named.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../../sync/application/sync_setup.dart';
import '../../sync/domain/remote_directory.dart';
import '../../sync/presentation/sync_panel.dart';
import '../../vaults/domain/vault.dart';
import '../application/github_accounts.dart';
import '../application/github_remote_directory.dart';
import '../domain/github_failure.dart';
import '../domain/github_models.dart';
import 'connect_github.dart';
import 'github_access.dart';
import 'github_scope.dart';

/// A repository name from [vaultName]: letters, digits, `.`, `-`, `_`,
/// the rest replaced by `-`, as GitHub would.
String suggestedRepositoryName(String vaultName) {
  final String cleaned = vaultName
      .trim()
      .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-')
      .replaceAll(RegExp(r'-+'), '-')
      .replaceAll(RegExp(r'^[-.]+|[-.]+$'), '');
  return cleaned.isEmpty ? 'plumo-vault' : cleaned;
}

/// A repository name from [wanted] that none of [taken] has, ignoring case
/// as GitHub does: itself, or "wanted-2", "wanted-3", and so on.
String freeRepositoryName(String wanted, Iterable<String> taken) {
  final Set<String> used = <String>{
    for (final String t in taken) t.toLowerCase(),
  };
  if (!used.contains(wanted.toLowerCase())) {
    return wanted;
  }
  for (int n = 2; ; n++) {
    final String candidate = '$wanted-$n';
    if (!used.contains(candidate.toLowerCase())) {
      return candidate;
    }
  }
}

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
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text('Only on this device', style: type.label),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: Space.xs),
              Text(
                'Sync this vault with a private GitHub repository to have '
                'it on your other devices, and a copy if this one is lost.',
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

/// The whole journey; true when sync is now set up on [vault].
Future<bool> setUpSync(BuildContext context, Vault vault) async {
  final GitHubScope? scope = GitHubScope.maybeOf(context);
  if (scope == null) {
    return false;
  }
  if (await scope.accounts.state() is! GitHubConnected) {
    if (!context.mounted || !await connectGitHub(context)) {
      return false;
    }
  }
  if (!context.mounted) {
    return false;
  }
  final List<GitHubInstallation>? installations = await ensureGitHubAccess(
    context,
  );
  if (installations == null || !context.mounted) {
    return false;
  }
  final SetUpSyncFinish? finish = await showDialog<SetUpSyncFinish>(
    context: context,
    barrierDismissible: false,
    builder: (BuildContext context) => SetUpSyncDialog(
      vault: vault,
      scope: scope,
      installations: installations,
    ),
  );
  if (!context.mounted || finish == null) {
    return false;
  }
  if (finish.open case final VaultId other) {
    SyncScope.scopeOf(context)?.openVault?.call(other);
  }
  return finish.setUp;
}

/// How the dialog ended.
final class SetUpSyncFinish {
  const SetUpSyncFinish({this.setUp = false, this.open});

  /// Sync is now set up on the vault.
  final bool setUp;

  /// Another vault to show instead: the one that already syncs there.
  final VaultId? open;
}

enum _Step { working, choose, confirm, running, done }

/// The journey's one dialog: choose, confirm, run, done.
class SetUpSyncDialog extends StatefulWidget {
  const SetUpSyncDialog({
    super.key,
    required this.vault,
    required this.scope,
    required this.installations,
  });

  final Vault vault;

  /// Passed in: a dialog's route need not be below the scope.
  final GitHubScope scope;
  final List<GitHubInstallation> installations;

  @override
  State<SetUpSyncDialog> createState() => _SetUpSyncDialogState();
}

class _SetUpSyncDialogState extends State<SetUpSyncDialog> {
  _Step _step = _Step.working;
  String _working = 'Looking at your repositories on GitHub...';
  final Map<int, List<GitHubRepository>> _repos =
      <int, List<GitHubRepository>>{};
  late GitHubInstallation _owner =
      widget.installations
          .where((GitHubInstallation i) => !i.organization)
          .firstOrNull ??
      widget.installations.first;
  late final TextEditingController _name = TextEditingController(
    text: suggestedRepositoryName(widget.vault.name),
  );
  String? _nameError;
  String? _suggestion;
  String? _problem;
  String? _problemAction;
  VoidCallback? _onProblemAction;
  SetupPlan? _plan;
  SetupResult? _result;
  int _done = 0;
  int _total = 0;

  GitHubAccounts get _accounts => widget.scope.accounts;
  GitHubRemoteDirectory get _directory => widget.scope.directory;
  SyncSetup get _setup => widget.scope.setup;

  @override
  void initState() {
    super.initState();
    unawaited(_loadRepos());
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _fail(String message, {String? action, VoidCallback? onAction}) {
    if (mounted) {
      setState(() {
        _problem = message;
        _problemAction = action;
        _onProblemAction = onAction;
        _step = _Step.choose;
      });
    }
  }

  void _work(String text) => setState(() {
    _working = text;
    _step = _Step.working;
    _problem = null;
  });

  Future<void> _loadRepos() async {
    _work('Looking at your repositories on GitHub...');
    try {
      final Map<int, List<GitHubRepository>> found =
          <int, List<GitHubRepository>>{};
      for (final GitHubInstallation i in widget.installations) {
        found[i.id] = await _accounts.repositoriesOf(i.id);
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _repos
          ..clear()
          ..addAll(found);
        _step = _Step.choose;
      });
      _checkName();
    } on GitHubAccessFailure catch (e) {
      _fail(e.message);
    } on GitHubFailure catch (e) {
      _fail(describeGitHubFailure(e));
    }
  }

  List<GitHubRepository> get _ownersRepos =>
      _repos[_owner.id] ?? const <GitHubRepository>[];

  /// F6: the name is checked as it is typed, against the repositories
  /// Plumo can reach; GitHub's own refusal still decides at Create.
  void _checkName() {
    final String name = _name.text.trim();
    String? error;
    String? suggestion;
    if (name.isEmpty) {
      error = 'Give the repository a name.';
    } else if (suggestedRepositoryName(name) != name) {
      error = 'Use only letters, digits, ".", "-", and "_".';
      suggestion = suggestedRepositoryName(name);
    } else if (_ownersRepos.any(
      (GitHubRepository r) => r.name.toLowerCase() == name.toLowerCase(),
    )) {
      error =
          '${_owner.accountLogin} already has a repository called "$name". '
          'Choose it below, or another name.';
      suggestion = freeRepositoryName(name, <String>[
        for (final GitHubRepository r in _ownersRepos) r.name,
      ]);
    }
    setState(() {
      _nameError = error;
      _suggestion = suggestion;
    });
  }

  Future<void> _create() async {
    _checkName();
    if (_nameError != null) {
      return;
    }
    final String name = _name.text.trim();
    _work('Creating the private repository $name...');
    try {
      final GitHubRepository created = await _accounts.createRepository(
        name: name,
        organization: _owner.organization ? _owner.accountLogin : null,
      );
      // A created repository joins the installation (ADR-017, section 2);
      // if it did not, the user is told how to fix it, not left stuck.
      final List<GitHubRepository> visible = await _accounts.repositoriesOf(
        _owner.id,
      );
      _repos[_owner.id] = visible;
      if (!visible.any((GitHubRepository r) => r.id == created.id)) {
        _fail(
          '${created.fullName} was created, but Plumo cannot use it yet. '
          'Allow Plumo to use it on GitHub, then choose Refresh.',
          action: 'Open GitHub',
          onAction: () => unawaited(
            widget.scope.openUrl(_accounts.installationSettingsUrl(_owner)),
          ),
        );
        return;
      }
      await _choose(created);
    } on GitHubAccessFailure catch (e) {
      _fail(e.message);
    } on GitHubFailure catch (e) {
      if (e.kind == GitHubFailureKind.validation) {
        // Said at the field it is about, never silently (F6).
        if (mounted) {
          setState(() {
            _step = _Step.choose;
            _nameError = e.message.replaceFirst(RegExp(r'^HTTP \d+: '), '');
            _suggestion = freeRepositoryName(name, <String>[
              name,
              for (final GitHubRepository r in _ownersRepos) r.name,
            ]);
          });
        }
        return;
      }
      _fail(switch (e.kind) {
        GitHubFailureKind.forbidden when _owner.organization =>
          "${_owner.accountLogin}'s settings do not let Plumo create a "
              'private repository. Choose an existing one instead.',
        GitHubFailureKind.forbidden =>
          'GitHub refused to create the repository. Plumo may need updated '
              'permissions approved on GitHub.',
        _ => describeGitHubFailure(e),
      });
    }
  }

  Future<void> _choose(GitHubRepository repo) async {
    _work('Looking at ${repo.fullName}...');
    try {
      final RemoteLocation location = await _directory.locationOf(repo);
      final SetupPlan plan = await _setup.plan(widget.vault.id, location);
      if (mounted) {
        setState(() {
          _plan = plan;
          _step = _Step.confirm;
        });
      }
    } on RemoteDirectoryFailure catch (e) {
      _fail(e.message);
    }
  }

  Future<void> _run() async {
    final SetupPlan plan = _plan!;
    if (plan case SetupAlreadyHere(vault: final VaultId other)) {
      Navigator.of(context).pop(SetUpSyncFinish(open: other));
      return;
    }
    setState(() => _step = _Step.running);
    final SetupResult result = await _setup.run(
      widget.vault,
      plan,
      onProgress: (int done, int total) {
        if (mounted) {
          setState(() {
            _done = done;
            _total = total;
          });
        }
      },
    );
    if (mounted) {
      setState(() {
        _result = result;
        _step = _Step.done;
      });
    }
  }

  void _back() => setState(() {
    _plan = null;
    _problem = null;
    _step = _Step.choose;
  });

  @override
  Widget build(BuildContext context) {
    final (String title, Widget body, List<Widget> actions) = switch (_step) {
      _Step.working => (
        'Sync "${widget.vault.name}"',
        _Working(_working),
        <Widget>[_cancel()],
      ),
      _Step.choose => _chooseView(context),
      _Step.confirm => _confirmView(),
      _Step.running => (
        'Setting up sync',
        _Working(
          _total == 0 ? 'Talking to GitHub...' : '$_done of $_total files',
          value: _total == 0 ? null : _done / _total,
        ),
        const <Widget>[],
      ),
      _Step.done => _doneView(context),
    };
    return AlertDialog(
      // The whole dialog scrolls: on a narrow phone its buttons stack and
      // the keyboard takes half the height, which left a content area too
      // small to use (CI, 2026-11-30).
      scrollable: true,
      title: Semantics(header: true, child: Text(title)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: body,
      ),
      actions: actions,
    );
  }

  static bool _touchFirst(BuildContext context) =>
      switch (Theme.of(context).platform) {
        TargetPlatform.android || TargetPlatform.iOS => true,
        _ => false,
      };

  Widget _cancel() => TextButton(
    onPressed: () => Navigator.of(context).pop(),
    child: const Text('Cancel'),
  );

  (String, Widget, List<Widget>) _chooseView(BuildContext context) {
    final PlumoTypography type = PlumoTypography.of(context);
    final PlumoColors colors = PlumoColors.of(context);
    final List<GitHubRepository> existing = <GitHubRepository>[
      for (final GitHubInstallation i in widget.installations) ...?_repos[i.id],
    ];
    final String? suggestion = _suggestion;
    final Widget body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (_problem case final String problem)
          _Problem(problem, action: _problemAction, onAction: _onProblemAction),
        Text('A new private repository', style: type.label),
        if (widget.installations.length > 1)
          DropdownButtonFormField<GitHubInstallation>(
            initialValue: _owner,
            decoration: const InputDecoration(labelText: 'Owner'),
            items: <DropdownMenuItem<GitHubInstallation>>[
              for (final GitHubInstallation i in widget.installations)
                DropdownMenuItem<GitHubInstallation>(
                  value: i,
                  child: Text(i.accountLogin),
                ),
            ],
            onChanged: (GitHubInstallation? i) {
              if (i != null) {
                setState(() => _owner = i);
                _checkName();
              }
            },
          ),
        TextField(
          controller: _name,
          // On a phone the keyboard would cover the repositories to choose
          // from before the user chose to type a name.
          autofocus: !_touchFirst(context),
          decoration: InputDecoration(
            labelText: 'Repository name',
            errorText: _nameError,
            errorMaxLines: 3,
            helperText: _nameError == null
                ? 'Created private and empty. Plumo never makes a '
                      'repository public.'
                : null,
            helperMaxLines: 2,
          ),
          onChanged: (_) => _checkName(),
          onSubmitted: (_) => unawaited(_create()),
        ),
        if (suggestion != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () {
                _name.text = suggestion;
                _checkName();
              },
              child: Text('Use "$suggestion"'),
            ),
          ),
        if (existing.isNotEmpty) ...<Widget>[
          const SizedBox(height: Space.m),
          Text('Or one you already have', style: type.label),
          for (final GitHubRepository r in existing)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(r.private ? PlumoIcons.vault : PlumoIcons.warning),
              title: Text(r.fullName),
              subtitle: r.private
                  ? null
                  : const Text('Public: Plumo syncs only private ones'),
              enabled: r.private,
              onTap: r.private ? () => unawaited(_choose(r)) : null,
            ),
        ],
        const SizedBox(height: Space.s),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => unawaited(
              widget.scope.openUrl(_accounts.installationSettingsUrl(_owner)),
            ),
            icon: const Icon(PlumoIcons.externalLink),
            label: const Text('A repository is missing? Allow it on GitHub'),
          ),
        ),
        Text(
          'Then come back and choose Refresh.',
          style: type.small.copyWith(color: colors.textMuted),
        ),
      ],
    );
    return (
      'Where should "${widget.vault.name}" sync?',
      body,
      <Widget>[
        _cancel(),
        TextButton(
          onPressed: () => unawaited(_loadRepos()),
          child: const Text('Refresh'),
        ),
        FilledButton(
          onPressed: _nameError == null ? () => unawaited(_create()) : null,
          child: const Text('Create and continue'),
        ),
      ],
    );
  }

  (String, Widget, List<Widget>) _confirmView() {
    final SetupPlan plan = _plan!;
    final String name = plan.location.displayName;
    final String vault = widget.vault.name;
    final (String title, String text, String? action) = switch (plan) {
      SetupUpload() => (
        'Upload "$vault" to $name?',
        'Plumo copies this vault\'s notes to $name and keeps both in step '
            'when you sync. Attachments and other files stay on this device '
            'for now.',
        'Upload and sync',
      ),
      SetupDownload() => (
        'Get the vault in $name?',
        'Plumo downloads the notes in $name into "$vault", which is empty, '
            'and keeps both in step when you sync.',
        'Download and sync',
      ),
      SetupReconnect() => (
        'Reconnect "$vault" with $name?',
        '$name already holds this vault, but this device lost what it knew '
            'about earlier syncs. Plumo compares the two without deleting or '
            'overwriting anything: notes that differ are kept as conflicts, '
            'and notes on one side only are listed for you to keep or '
            'remove before anything is sent.',
        'Reconnect',
      ),
      SetupAlreadyHere() => (
        'Already synced on this device',
        'Another vault on this device already syncs with $name. Two vaults '
            'here never sync with the same place, so nothing was changed.',
        'Open that vault',
      ),
      SetupRefused(:final String reason) => (
        'This repository cannot be used',
        reason,
        null,
      ),
    };
    return (
      title,
      Text(text),
      <Widget>[
        TextButton(onPressed: _back, child: const Text('Back')),
        if (action != null)
          FilledButton(
            autofocus: true,
            onPressed: () => unawaited(_run()),
            child: Text(action),
          ),
      ],
    );
  }

  (String, Widget, List<Widget>) _doneView(BuildContext context) {
    final String name = _plan!.location.displayName;
    final String vault = widget.vault.name;
    return switch (_result!) {
      SetupDone(:final int? files) => (
        'Sync is on',
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(PlumoIcons.synced, color: PlumoColors.of(context).success),
            const SizedBox(width: Space.s),
            Expanded(
              child: Text(
                '"$vault" is in $name'
                '${files == null ? '' : ' ($files files)'}. Choose Sync '
                'after you change notes here or on another device; Check '
                'now shows what is waiting without changing anything.',
              ),
            ),
          ],
        ),
        <Widget>[
          FilledButton(
            autofocus: true,
            onPressed: () =>
                Navigator.of(context).pop(const SetUpSyncFinish(setUp: true)),
            child: const Text('Done'),
          ),
        ],
      ),
      SetupNotPublished(:final String message) => (
        'Sync is set up, not finished',
        Text(message),
        <Widget>[
          FilledButton(
            autofocus: true,
            onPressed: () =>
                Navigator.of(context).pop(const SetUpSyncFinish(setUp: true)),
            child: const Text('Close'),
          ),
        ],
      ),
      SetupFailed(:final String message) => (
        'Sync was not set up',
        Text('$message\nNothing in "$vault" was changed.'),
        <Widget>[
          TextButton(onPressed: _back, child: const Text('Back')),
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    };
  }
}

class _Working extends StatelessWidget {
  const _Working(this.text, {this.value});

  final String text;
  final double? value;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        LinearProgressIndicator(value: value),
        const SizedBox(height: Space.xs),
        Text(text),
      ],
    ),
  );
}

class _Problem extends StatelessWidget {
  const _Problem(this.text, {this.action, this.onAction});

  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.m),
      child: Semantics(
        liveRegion: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: colors.warning),
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Padding(
            padding: const EdgeInsets.all(Space.s),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(PlumoIcons.warning, color: colors.warning),
                const SizedBox(width: Space.s),
                Expanded(child: Text(text)),
                if (action != null && onAction != null)
                  TextButton(onPressed: onAction, child: Text(action!)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
