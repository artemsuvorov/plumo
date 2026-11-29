import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/github/application/device_authorization.dart';
import 'package:plumo/features/github/application/github_accounts.dart';
import 'package:plumo/features/github/domain/github_models.dart';
import 'package:plumo/features/github/presentation/connect_github.dart';
import 'package:plumo/features/github/presentation/repository_picker.dart';

import '../../../support/plumo_test_theme.dart';

/// Connect GitHub's safeguards on screen (M7, slice 6; ADR-017, section 1).
void main() {
  final DateTime now = DateTime.utc(2026, 11, 29, 12);
  final DeviceCode code = DeviceCode(
    deviceCode: 'dc-secret',
    userCode: 'WDJB-MJHT',
    verificationUri: Uri.parse('https://github.com/login/device'),
    expiresAt: now.add(const Duration(minutes: 15)),
    interval: const Duration(seconds: 5),
  );

  Future<DeviceAuthorizationOutcome?> open(
    WidgetTester tester,
    _Attempt attempt,
    List<Uri> opened,
  ) async {
    DeviceAuthorizationOutcome? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () async {
              result = await showDialog<DeviceAuthorizationOutcome>(
                context: context,
                builder: (_) => DeviceCodeDialog(
                  authorization: attempt,
                  openUrl: (Uri u) async {
                    opened.add(u);
                    return true;
                  },
                  now: () => now,
                ),
              );
            },
            child: const Text('Connect'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Connect'));
    await tester.pump();
    return result;
  }

  testWidgets('no code before GitHub issued one; then the code, the page '
      'as text, the rule, and the countdown', (WidgetTester tester) async {
    final _Attempt attempt = _Attempt();
    final List<Uri> opened = <Uri>[];
    await open(tester, attempt, opened);
    expect(find.text('WDJB-MJHT'), findsNothing);
    expect(find.text('Open GitHub'), findsNothing);

    attempt.issue(code);
    await tester.pump();
    expect(find.text('WDJB-MJHT'), findsOneWidget);
    expect(find.text('https://github.com/login/device'), findsOneWidget);
    expect(
      find.textContaining('Never enter a code someone sent you'),
      findsOneWidget,
    );
    expect(find.textContaining('expires in 15:00'), findsOneWidget);
    expect(find.textContaining('dc-secret'), findsNothing);

    await tester.tap(find.text('Open GitHub'));
    expect(opened, <Uri>[Uri.parse('https://github.com/login/device')]);
    attempt.finish(const DeviceAuthorizationCancelled());
    await tester.pumpAndSettle();
  });

  testWidgets('Cancel stops the attempt and closes', (
    WidgetTester tester,
  ) async {
    final _Attempt attempt = _Attempt();
    await open(tester, attempt, <Uri>[]);
    attempt.issue(code);
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(attempt.cancelled, isTrue);
    expect(find.byType(DeviceCodeDialog), findsNothing);
  });

  testWidgets('a denial, an expiry, and a failure are said, with nothing '
      'connected', (WidgetTester tester) async {
    for (final (DeviceAuthorizationOutcome o, String text)
        in <(DeviceAuthorizationOutcome, String)>[
          (const DeviceAuthorizationDenied(), 'You declined on GitHub'),
          (const DeviceAuthorizationExpired(), 'The code expired'),
          (
            const DeviceAuthorizationFailed(
              'The GitHub App does not allow device sign-in.',
              retry: false,
            ),
            'does not allow device sign-in',
          ),
        ]) {
      final _Attempt attempt = _Attempt();
      await open(tester, attempt, <Uri>[]);
      attempt.issue(code);
      await tester.pump();
      attempt.finish(o);
      await tester.pump();
      await tester.pump();
      expect(find.textContaining(text), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('the account is confirmed before it is kept, and switching '
      'accounts says what it does', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: const ConfirmAccountDialog(
          user: GitHubUser(id: 1, login: 'octocat'),
          before: GitHubNoAccount(),
        ),
      ),
    );
    expect(find.textContaining('@octocat'), findsWidgets);
    expect(find.text('Yes, this is me'), findsOneWidget);
    expect(find.text('No, cancel'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: const ConfirmAccountDialog(
          user: GitHubUser(id: 1, login: 'octocat'),
          before: GitHubConnected(GitHubUser(id: 2, login: 'other')),
        ),
      ),
    );
    expect(find.textContaining('@other is disconnected'), findsOneWidget);
    expect(find.textContaining('Nothing is changed on GitHub'), findsOneWidget);
    expect(find.text('Yes, switch to @octocat'), findsOneWidget);
  });

  test('repository names suggested from vault names', () {
    expect(suggestedRepositoryName('My Notes'), 'My-Notes');
    expect(suggestedRepositoryName('  Журнал  '), 'plumo-vault');
    expect(suggestedRepositoryName('a/b:c'), 'a-b-c');
    expect(suggestedRepositoryName('.hidden.'), 'hidden');
  });
}

final class _Attempt implements DeviceAuthorizationAttempt {
  void Function(DeviceCode)? _onCode;
  final Completer<DeviceAuthorizationOutcome> _end =
      Completer<DeviceAuthorizationOutcome>();
  bool cancelled = false;

  void issue(DeviceCode code) => _onCode!(code);

  void finish(DeviceAuthorizationOutcome o) {
    if (!_end.isCompleted) {
      _end.complete(o);
    }
  }

  @override
  Future<DeviceAuthorizationOutcome> run({
    required void Function(DeviceCode code) onCode,
  }) {
    _onCode = onCode;
    return _end.future;
  }

  @override
  void cancel() {
    cancelled = true;
    finish(const DeviceAuthorizationCancelled());
  }
}
