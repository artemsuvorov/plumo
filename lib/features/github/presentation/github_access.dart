/// "Give Plumo access" (F9, owner, 2026-11-29): the step after Connect when
/// the GitHub account has no installation of Plumo yet. It says in plain
/// words what GitHub will ask, opens GitHub's page in the system browser,
/// and watches for the installation, so the journey continues by itself;
/// the user never meets "not installed" later.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../application/github_accounts.dart';
import '../domain/github_failure.dart';
import '../domain/github_models.dart';
import 'github_scope.dart';

/// The installations of the connected account, after giving Plumo access
/// if it has none; null when the user stopped, or GitHub cannot be read
/// (said in a message).
Future<List<GitHubInstallation>?> ensureGitHubAccess(
  BuildContext context,
) async {
  final GitHubScope? scope = GitHubScope.maybeOf(context);
  if (scope == null) {
    return null;
  }
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  void say(String message) =>
      messenger.showSnackBar(SnackBar(content: Text(message)));
  try {
    final List<GitHubInstallation> found = await scope.accounts.installations();
    if (found.isNotEmpty) {
      return found;
    }
  } on GitHubAccessFailure catch (e) {
    say(e.message);
    return null;
  } on GitHubFailure {
    say('GitHub could not be reached. Try again later.');
    return null;
  }
  if (!context.mounted) {
    return null;
  }
  return showDialog<List<GitHubInstallation>>(
    context: context,
    barrierDismissible: false,
    builder: (BuildContext context) => AlertDialog(
      // Scrolls on a small screen with the keyboard open (CI, 2026-11-30).
      scrollable: true,
      title: const Text('Give Plumo access on GitHub'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: GitHubAccessStep(
          scope: scope,
          onReady: (List<GitHubInstallation> found) =>
              Navigator.of(context).pop(found),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Not now'),
        ),
      ],
    ),
  );
}

/// The step itself, for a dialog of its own or inside the setup flow.
class GitHubAccessStep extends StatefulWidget {
  const GitHubAccessStep({
    super.key,
    required this.scope,
    required this.onReady,
    this.poll = const Duration(seconds: 3),
  });

  /// Passed in: a dialog's route need not be below the scope.
  final GitHubScope scope;

  /// Called once, when the account has an installation.
  final ValueChanged<List<GitHubInstallation>> onReady;

  /// How often GitHub is asked again while the step is shown.
  final Duration poll;

  @override
  State<GitHubAccessStep> createState() => _GitHubAccessStepState();
}

class _GitHubAccessStepState extends State<GitHubAccessStep> {
  Timer? _timer;
  bool _opened = false;
  bool _asking = false;
  bool _done = false;
  String? _problem;

  GitHubAccounts get _accounts => widget.scope.accounts;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.poll, (_) => unawaited(_look()));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _look() async {
    if (_asking || _done) {
      return;
    }
    _asking = true;
    try {
      final List<GitHubInstallation> found = await _accounts.installations();
      if (!mounted) {
        return;
      }
      setState(() => _problem = null);
      if (found.isNotEmpty) {
        _done = true;
        _timer?.cancel();
        widget.onReady(found);
      }
    } on GitHubAccessFailure catch (e) {
      if (mounted) {
        setState(() => _problem = e.message);
      }
    } on GitHubFailure {
      if (mounted) {
        setState(() => _problem = 'GitHub could not be reached yet.');
      }
    } finally {
      _asking = false;
    }
  }

  Future<void> _open() async {
    setState(() => _opened = true);
    await widget.scope.openUrl(_accounts.installUrl);
  }

  @override
  Widget build(BuildContext context) {
    final PlumoTypography type = PlumoTypography.of(context);
    final PlumoColors colors = PlumoColors.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const Text(
          'Plumo can use only the GitHub repositories you allow. GitHub '
          'asks which ones on the next page.',
        ),
        const SizedBox(height: Space.s),
        Text(
          'Choose "All repositories", or "Only select repositories" and '
          'pick the ones for your vaults. Either way, Plumo can create a '
          'new private repository for a vault.',
          style: type.small.copyWith(color: colors.textMuted),
        ),
        const SizedBox(height: Space.m),
        FilledButton.icon(
          autofocus: true,
          onPressed: () => unawaited(_open()),
          icon: const Icon(PlumoIcons.externalLink),
          label: Text(_opened ? 'Open GitHub again' : 'Open GitHub'),
        ),
        const SizedBox(height: Space.s),
        Semantics(
          liveRegion: true,
          child: Row(
            children: <Widget>[
              if (_opened) ...<Widget>[
                const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: Space.s),
              ],
              Expanded(
                child: Text(
                  _problem ??
                      (_opened
                          ? 'Waiting for GitHub. Come back here when you '
                                'are done; Plumo continues by itself.'
                          : 'Nothing is shared with Plumo before you '
                                'choose.'),
                  style: type.small.copyWith(color: colors.textMuted),
                ),
              ),
            ],
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => unawaited(_look()),
            child: const Text('Check again'),
          ),
        ),
      ],
    );
  }
}
