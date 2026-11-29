/// Connect GitHub through the device flow, with ADR-017's safeguards
/// (section 1): the code appears only after the user pressed Connect, on
/// the same screen; the rule is said there; the verification page is shown
/// as text and opened in the system browser; a countdown and Cancel; and
/// the account is confirmed before anything is linked.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';
import '../application/device_authorization.dart';
import '../application/github_accounts.dart';
import '../domain/credential_store.dart';
import '../domain/github_models.dart';
import 'github_scope.dart';

/// Runs Connect GitHub. True when an account is connected afterwards.
Future<bool> connectGitHub(BuildContext context) async {
  final GitHubScope? scope = GitHubScope.maybeOf(context);
  if (scope == null || !scope.accounts.configured) {
    return false;
  }
  final GitHubAccounts accounts = scope.accounts;
  final DeviceAuthorizationOutcome? outcome =
      await showDialog<DeviceAuthorizationOutcome>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext context) => DeviceCodeDialog(
          authorization: accounts.startConnect(),
          openUrl: scope.openUrl,
        ),
      );
  if (outcome is! DeviceAuthorized || !context.mounted) {
    return false;
  }
  final GitHubAccountState before = await accounts.state();
  if (!context.mounted) {
    return false;
  }
  final bool? mine = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (BuildContext context) =>
        ConfirmAccountDialog(user: outcome.user, before: before),
  );
  if (!(mine ?? false)) {
    // Not kept: the approval is dropped, and nothing is stored.
    return false;
  }
  try {
    await accounts.confirm(outcome);
  } on SecureStoreFailure catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'GitHub could not be connected: secure storage on this device '
            'is not available (${e.message}). Nothing was stored.',
          ),
        ),
      );
    }
    return false;
  }
  return true;
}

/// One device-flow attempt, from the code to its end. Pops with the
/// outcome.
class DeviceCodeDialog extends StatefulWidget {
  const DeviceCodeDialog({
    super.key,
    required this.authorization,
    required this.openUrl,
    this.now = DateTime.now,
  });

  final DeviceAuthorizationAttempt authorization;
  final Future<bool> Function(Uri uri) openUrl;
  final DateTime Function() now;

  @override
  State<DeviceCodeDialog> createState() => _DeviceCodeDialogState();
}

class _DeviceCodeDialogState extends State<DeviceCodeDialog> {
  DeviceCode? _code;
  DeviceAuthorizationOutcome? _end;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  Future<void> _run() async {
    final DeviceAuthorizationOutcome o = await widget.authorization.run(
      onCode: (DeviceCode c) {
        if (mounted) {
          setState(() => _code = c);
        }
      },
    );
    if (!mounted) {
      return;
    }
    if (o is DeviceAuthorized || o is DeviceAuthorizationCancelled) {
      Navigator.of(context).pop(o);
    } else {
      setState(() => _end = o);
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    widget.authorization.cancel();
    super.dispose();
  }

  String _remaining(DeviceCode c) {
    final Duration left = c.expiresAt.difference(widget.now());
    if (left.isNegative) {
      return 'The code has expired.';
    }
    final int m = left.inMinutes;
    final int s = left.inSeconds % 60;
    return 'The code expires in $m:${s.toString().padLeft(2, '0')}.';
  }

  @override
  Widget build(BuildContext context) {
    final PlumoTypography type = PlumoTypography.of(context);
    final DeviceCode? code = _code;
    final DeviceAuthorizationOutcome? end = _end;
    final List<Widget> body;
    if (end != null) {
      body = <Widget>[
        Text(switch (end) {
          DeviceAuthorizationDenied() =>
            'You declined on GitHub. Nothing was connected.',
          DeviceAuthorizationExpired() =>
            'The code expired before it was approved. Nothing was connected.',
          DeviceAuthorizationFailed(:final String reason) => reason,
          _ => '',
        }),
      ];
    } else if (code == null) {
      body = const <Widget>[
        Row(
          children: <Widget>[
            SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: Space.s),
            Expanded(child: Text('Asking GitHub for a code…')),
          ],
        ),
      ];
    } else {
      body = <Widget>[
        const Text('1. Open this page on GitHub:'),
        const SizedBox(height: Space.xs),
        SelectableText(code.verificationUri.toString(), style: type.body),
        const SizedBox(height: Space.s),
        const Text('2. Enter this code:'),
        const SizedBox(height: Space.xs),
        Row(
          children: <Widget>[
            SelectableText(
              code.userCode,
              style: type.title.copyWith(letterSpacing: 2),
            ),
            IconButton(
              tooltip: 'Copy the code',
              icon: const Icon(PlumoIcons.copy),
              onPressed: () =>
                  Clipboard.setData(ClipboardData(text: code.userCode)),
            ),
          ],
        ),
        const SizedBox(height: Space.s),
        Text(
          'Enter this code only on github.com/login/device, and only because '
          'you just pressed Connect in Plumo. Never enter a code someone '
          'sent you.',
          style: type.small,
        ),
        const SizedBox(height: Space.s),
        Text(_remaining(code), style: type.small),
        const SizedBox(height: Space.xs),
        Text('Waiting for your approval on GitHub…', style: type.small),
      ];
    }
    return AlertDialog(
      title: const Text('Connect GitHub'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: body,
          ),
        ),
      ),
      actions: <Widget>[
        if (end == null && code != null)
          TextButton(
            onPressed: () => unawaited(widget.openUrl(code.verificationUri)),
            child: const Text('Open GitHub'),
          ),
        TextButton(
          onPressed: () {
            widget.authorization.cancel();
            Navigator.of(context)
                .pop(end ?? const DeviceAuthorizationCancelled());
          },
          child: Text(end == null ? 'Cancel' : 'Close'),
        ),
      ],
    );
  }
}

/// After approval, before anything is kept: is this the user's account?
class ConfirmAccountDialog extends StatelessWidget {
  const ConfirmAccountDialog({
    super.key,
    required this.user,
    required this.before,
  });

  final GitHubUser user;

  /// The device's account before this connection.
  final GitHubAccountState before;

  @override
  Widget build(BuildContext context) {
    final GitHubUser? other = switch (before) {
      GitHubConnected(:final GitHubUser user) ||
      GitHubReconnectRequired(:final GitHubUser user) ||
      GitHubNotConnected(:final GitHubUser user) => user,
      _ => null,
    };
    final bool switching = other != null && other.id != user.id;
    return AlertDialog(
      // Scrolls on a small screen with the keyboard open (CI, 2026-11-30).
      scrollable: true,
      title: const Text('Is this your GitHub account?'),
      content: Text(
        <String>[
          'GitHub connected Plumo as @${user.login}.',
          if (switching)
            '\nThis device was connected as @${other.login}. Plumo connects '
                'one GitHub account per device, so @${other.login} is '
                'disconnected on this device, and its vaults stop syncing '
                'here until you connect it again. Nothing is changed on '
                'GitHub.',
        ].join('\n'),
      ),
      actions: <Widget>[
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('No, cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(
            switching ? 'Yes, switch to @${user.login}' : 'Yes, this is me',
          ),
        ),
      ],
    );
  }
}
