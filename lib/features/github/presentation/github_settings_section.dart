/// GitHub in Settings (M7, slice 6; ADR-017, sections 2 and 7): the
/// account's state, Connect or Reconnect, the installation step, and
/// Disconnect on this device with links to GitHub's own pages for
/// revoking and for repository access.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../application/github_accounts.dart';
import '../domain/github_models.dart';
import 'connect_github.dart';
import 'github_access.dart';
import 'github_scope.dart';

class GitHubSettingsSection extends StatefulWidget {
  const GitHubSettingsSection({super.key});

  @override
  State<GitHubSettingsSection> createState() => _GitHubSettingsSectionState();
}

class _GitHubSettingsSectionState extends State<GitHubSettingsSection> {
  GitHubAccountState? _state;
  List<GitHubInstallation>? _installations;
  String? _problem;
  StreamSubscription<void>? _changes;
  GitHubAccounts? _accounts;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final GitHubAccounts? accounts = GitHubScope.maybeOf(context)?.accounts;
    if (!identical(accounts, _accounts)) {
      unawaited(_changes?.cancel());
      _accounts = accounts;
      _changes = accounts?.changes.listen((_) => unawaited(_load()));
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  Future<void> _load() async {
    final GitHubAccounts? accounts = _accounts;
    if (accounts == null) {
      return;
    }
    final GitHubAccountState state = await accounts.state();
    List<GitHubInstallation>? installations;
    String? problem;
    if (state is GitHubConnected) {
      try {
        installations = await accounts.installations();
      } on GitHubAccessFailure catch (e) {
        problem = e.message;
      } on Exception {
        problem = "GitHub could not be reached to see Plumo's access.";
      }
    }
    if (mounted) {
      setState(() {
        _state = state is GitHubConnected ? GitHubConnected(state.user) : state;
        _installations = installations;
        _problem = problem;
      });
      if (problem != null) {
        // The state may have changed to Reconnect required.
        final GitHubAccountState again = await accounts.state();
        if (mounted) {
          setState(() => _state = again);
        }
      }
    }
  }

  /// Connect, then give Plumo access if it has none (F9): the journey
  /// continues instead of leaving a hint to read.
  Future<void> _connect() async {
    final bool connected = await connectGitHub(context);
    if (connected && mounted) {
      final List<GitHubInstallation>? found = await ensureGitHubAccess(context);
      if (found != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            duration: Duration(seconds: 8),
            content: Text(
              'GitHub is ready. Open a vault and choose Sync with GitHub, '
              'or get a vault that is already on GitHub.',
            ),
          ),
        );
      }
    }
    await _load();
  }

  Future<void> _disconnect(GitHubUser user) async {
    final GitHubScope scope = GitHubScope.maybeOf(context)!;
    final bool? yes = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        // Scrolls on a small screen with the keyboard open (CI, 2026-11-30).
        scrollable: true,
        title: const Text('Disconnect GitHub on this device?'),
        content: Text(
          'Plumo deletes this device\'s GitHub connection for '
          '@${user.login}. Vaults synced with GitHub stay on this device '
          'and stop syncing here until you connect again.\n\n'
          'This does not revoke Plumo\'s access on GitHub, and other '
          'devices keep syncing. To revoke it, open GitHub\'s Authorized '
          'GitHub Apps settings.',
        ),
        actions: <Widget>[
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Disconnect on this device'),
          ),
        ],
      ),
    );
    if (!(yes ?? false)) {
      return;
    }
    await scope.accounts.disconnect(user.id);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Disconnected on this device. Plumo\'s access on GitHub is '
            'unchanged.',
          ),
          action: SnackBarAction(
            label: 'Revoke on GitHub',
            onPressed: () =>
                unawaited(scope.openUrl(scope.accounts.authorizedAppsUrl)),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final GitHubScope? scope = GitHubScope.maybeOf(context);
    if (scope == null) {
      return const SizedBox.shrink();
    }
    final GitHubAccounts accounts = scope.accounts;
    final PlumoTypography type = PlumoTypography.of(context);
    final GitHubAccountState? state = _state;
    final List<Widget> rows = <Widget>[
      const SectionLabel('GitHub'),
      switch (state) {
        null => const ListTile(title: Text('Checking GitHub…')),
        GitHubNotConfigured() => const ListTile(
          leading: Icon(PlumoIcons.notSynced),
          title: Text('GitHub is not configured in this build'),
        ),
        GitHubNoAccount() => ListTile(
          leading: const Icon(PlumoIcons.sync),
          title: const Text('Not connected'),
          subtitle: const Text(
            'Connect GitHub to sync vaults with private repositories. No '
            'personal access token is needed.',
          ),
          trailing: FilledButton(
            onPressed: () async {
              await _connect();
            },
            child: const Text('Connect'),
          ),
        ),
        GitHubConnected(:final GitHubUser user) => ListTile(
          leading: const Icon(PlumoIcons.sync),
          title: Text('Connected as @${user.login}'),
          trailing: TextButton(
            onPressed: () => unawaited(_disconnect(user)),
            child: const Text('Disconnect on this device'),
          ),
        ),
        GitHubReconnectRequired(:final GitHubUser user, :final reason) =>
          ListTile(
            leading: const Icon(PlumoIcons.warning),
            title: Text('Reconnect GitHub (@${user.login})'),
            subtitle: Text(reconnectMessage(reason)),
            trailing: FilledButton(
              onPressed: () async {
                await _connect();
              },
              child: const Text('Reconnect'),
            ),
          ),
        GitHubNotConnected(:final GitHubUser user) => ListTile(
          leading: const Icon(PlumoIcons.notSynced),
          title: Text('@${user.login} is not connected on this device'),
          subtitle: const Text(
            'Vaults synced with this account do not sync here until you '
            'connect.',
          ),
          trailing: FilledButton(
            onPressed: () async {
              await _connect();
            },
            child: const Text('Connect'),
          ),
        ),
      },
    ];
    if (state is GitHubConnected) {
      final List<GitHubInstallation>? installations = _installations;
      if (_problem case final String problem) {
        rows.add(ListTile(title: Text(problem, style: type.small)));
      } else if (installations != null && installations.isEmpty) {
        rows.add(
          ListTile(
            title: const Text('Give Plumo access on GitHub'),
            subtitle: const Text(
              'Plumo can use only the repositories you allow. GitHub asks '
              'which ones; then come back and choose Check again.',
            ),
            trailing: Wrap(
              spacing: Space.xs,
              children: <Widget>[
                TextButton(
                  onPressed: () =>
                      unawaited(scope.openUrl(accounts.installUrl)),
                  child: const Text('Open GitHub'),
                ),
                TextButton(
                  onPressed: () => unawaited(_load()),
                  child: const Text('Check again'),
                ),
              ],
            ),
          ),
        );
      } else if (installations != null) {
        rows.add(
          const ListTile(
            leading: Icon(PlumoIcons.info),
            title: Text('Next: open a vault and choose Sync with GitHub'),
            subtitle: Text(
              'A vault that is only on this device says so, with a Sync with '
              'GitHub button. To get a vault that is already on GitHub, '
              'choose Get a vault from GitHub in the vault list.',
            ),
          ),
        );
        for (final GitHubInstallation i in installations) {
          rows.add(
            ListTile(
              dense: true,
              title: Text('Access on ${i.accountLogin}'),
              subtitle: Text(
                i.allRepositories
                    ? 'Plumo may use all repositories'
                    : 'Plumo may use the repositories you chose',
              ),
              trailing: TextButton(
                onPressed: () => unawaited(
                  scope.openUrl(accounts.installationSettingsUrl(i)),
                ),
                child: const Text('Manage access'),
              ),
            ),
          );
        }
        rows.add(
          ListTile(
            dense: true,
            title: const Text('Give access on another account'),
            trailing: TextButton(
              onPressed: () => unawaited(scope.openUrl(accounts.installUrl)),
              child: const Text('Open GitHub'),
            ),
          ),
        );
      }
      rows.add(
        ListTile(
          dense: true,
          title: const Text('Review or revoke Plumo on GitHub'),
          trailing: TextButton(
            onPressed: () =>
                unawaited(scope.openUrl(accounts.authorizedAppsUrl)),
            child: const Text('Open GitHub'),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: rows,
    );
  }
}
