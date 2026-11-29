/// Choosing a repository for a vault (M7, slice 7; ADR-017, sections 2 and
/// 3): the repositories the installations give Plumo, never every
/// repository of the user, or a new private, empty repository. Creation
/// never falls back to public; a refusal says why and offers the list.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../application/github_accounts.dart';
import '../domain/github_failure.dart';
import '../domain/github_models.dart';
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

/// Opens the picker; the chosen or created repository, or null.
Future<GitHubRepository?> chooseRepository(
  BuildContext context, {
  required String vaultName,
}) => showDialog<GitHubRepository>(
  context: context,
  builder: (BuildContext context) =>
      RepositoryPickerDialog(vaultName: vaultName),
);

class RepositoryPickerDialog extends StatefulWidget {
  const RepositoryPickerDialog({super.key, required this.vaultName});

  final String vaultName;

  @override
  State<RepositoryPickerDialog> createState() => _RepositoryPickerState();
}

class _RepositoryPickerState extends State<RepositoryPickerDialog> {
  List<GitHubInstallation>? _installations;
  final Map<int, List<GitHubRepository>> _repositories =
      <int, List<GitHubRepository>>{};
  String? _problem;
  bool _busy = false;
  bool _creating = false;
  GitHubInstallation? _owner;
  late final TextEditingController _name = TextEditingController(
    text: suggestedRepositoryName(widget.vaultName),
  );

  GitHubAccounts get _accounts => GitHubScope.maybeOf(context)!.accounts;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_installations == null && !_busy) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final List<GitHubInstallation> all = await _accounts.installations();
      final Map<int, List<GitHubRepository>> repos =
          <int, List<GitHubRepository>>{};
      for (final GitHubInstallation i in all) {
        repos[i.id] = await _accounts.repositoriesOf(i.id);
      }
      if (mounted) {
        setState(() {
          _installations = all;
          _repositories
            ..clear()
            ..addAll(repos);
          _owner =
              all
                  .where((GitHubInstallation i) => !i.organization)
                  .firstOrNull ??
              all.firstOrNull;
        });
      }
    } on GitHubAccessFailure catch (e) {
      _fail(e.message);
    } on GitHubFailure catch (e) {
      _fail(_describe(e));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _fail(String message) {
    if (mounted) {
      setState(() => _problem = message);
    }
  }

  Future<void> _create() async {
    final GitHubInstallation? owner = _owner;
    final String name = _name.text.trim();
    if (owner == null || name.isEmpty) {
      return;
    }
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final GitHubRepository created = await _accounts.createRepository(
        name: name,
        organization: owner.organization ? owner.accountLogin : null,
      );
      // A created repository should join the installation (ADR-017,
      // section 2); if it did not, say so instead of failing at sync.
      final List<GitHubRepository> visible = await _accounts.repositoriesOf(
        owner.id,
      );
      if (!visible.any((GitHubRepository r) => r.id == created.id)) {
        _fail(
          '${created.fullName} was created, but Plumo cannot reach it yet. '
          'Add it to Plumo\'s repository access on GitHub, then choose it.',
        );
        return;
      }
      if (mounted) {
        Navigator.of(context).pop(created);
      }
    } on GitHubAccessFailure catch (e) {
      _fail(e.message);
    } on GitHubFailure catch (e) {
      _fail(_createFailure(e, owner));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  static String _describe(GitHubFailure e) => switch (e.kind) {
    GitHubFailureKind.offline => 'No network: GitHub could not be reached.',
    GitHubFailureKind.connection => 'The connection to GitHub failed.',
    GitHubFailureKind.tls => "GitHub's certificate was not trusted.",
    GitHubFailureKind.rateLimited =>
      'GitHub asked Plumo to wait. Try again later.',
    GitHubFailureKind.ssoRequired =>
      'This organization requires single sign-on. Sign in to it on GitHub, '
          'then try again.',
    GitHubFailureKind.forbidden =>
      'GitHub refused: Plumo may need updated permissions approved on '
          'GitHub.',
    _ => 'GitHub refused the request.',
  };

  static String _createFailure(
    GitHubFailure e,
    GitHubInstallation owner,
  ) => switch (e.kind) {
    GitHubFailureKind.validation =>
      'GitHub refused the name: ${e.message.replaceFirst(RegExp(r'^HTTP \d+: '), '')}',
    GitHubFailureKind.forbidden when owner.organization =>
      '${owner.accountLogin}\'s settings do not let Plumo create a private '
          'repository. Choose an existing repository instead.',
    GitHubFailureKind.forbidden =>
      'GitHub refused to create the repository. Plumo may need updated '
          'permissions approved on GitHub.',
    _ => _describe(e),
  };

  @override
  Widget build(BuildContext context) {
    final List<GitHubInstallation>? installations = _installations;
    final PlumoTypography type = PlumoTypography.of(context);
    final List<Widget> children = <Widget>[];
    if (_problem case final String problem) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: Space.s),
          child: Text(problem, style: type.small),
        ),
      );
    }
    if (installations == null) {
      if (_busy) {
        children.add(const LinearProgressIndicator());
      }
    } else if (installations.isEmpty) {
      children.add(
        const Text(
          'Plumo is not installed on any GitHub account yet. Install it in '
          'Settings, then choose a repository.',
        ),
      );
    } else if (_creating) {
      children.addAll(<Widget>[
        DropdownButton<GitHubInstallation>(
          value: _owner,
          isExpanded: true,
          items: <DropdownMenuItem<GitHubInstallation>>[
            for (final GitHubInstallation i in installations)
              DropdownMenuItem<GitHubInstallation>(
                value: i,
                child: Text(i.accountLogin),
              ),
          ],
          onChanged: _busy
              ? null
              : (GitHubInstallation? i) => setState(() => _owner = i),
        ),
        TextField(
          controller: _name,
          enabled: !_busy,
          decoration: const InputDecoration(labelText: 'Repository name'),
        ),
        const SizedBox(height: Space.xs),
        Text(
          'The repository is created private and empty. Plumo never makes '
          'a repository public.',
          style: type.small,
        ),
        if (_busy) const LinearProgressIndicator(),
      ]);
    } else {
      final List<GitHubRepository> all = <GitHubRepository>[
        for (final GitHubInstallation i in installations)
          ...?_repositories[i.id],
      ];
      if (all.isEmpty) {
        children.add(
          const Text(
            'Plumo can reach no repository yet. Create one, or add one to '
            'Plumo\'s repository access on GitHub.',
          ),
        );
      }
      for (final GitHubRepository r in all) {
        children.add(
          ListTile(
            dense: true,
            leading: Icon(r.private ? PlumoIcons.sync : PlumoIcons.warning),
            title: Text(r.fullName),
            subtitle: r.private ? null : const Text('Public: not offered'),
            enabled: r.private,
            onTap: r.private ? () => Navigator.of(context).pop(r) : null,
          ),
        );
      }
    }
    return AlertDialog(
      title: Text(_creating ? 'New private repository' : 'Choose a repository'),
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
        if (installations != null && installations.isNotEmpty && !_creating)
          TextButton(
            onPressed: _busy ? null : () => setState(() => _creating = true),
            child: const Text('New repository'),
          ),
        if (_creating)
          FilledButton(
            onPressed: _busy ? null : () => unawaited(_create()),
            child: const Text('Create'),
          ),
      ],
    );
  }
}
