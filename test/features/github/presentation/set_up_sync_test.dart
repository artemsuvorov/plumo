import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/github/domain/github_models.dart';
import 'package:plumo/features/github/presentation/github_access.dart';
import 'package:plumo/features/github/presentation/github_scope.dart';
import 'package:plumo/features/github/presentation/set_up_sync.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../support/fake_github.dart';
import '../support/github_ui_harness.dart';

/// The guided "Sync with GitHub" journey (M7, redesigned after the owner's
/// manual testing, 2026-11-29): F6's name checks and refusals at the field,
/// F9's access step that continues by itself, and one dialog to the end.
void main() {
  const Vault vault = Vault(
    id: VaultId('00000000000000000000000000000001'),
    name: 'Journal',
    location: ExternalVaultLocation('unused'),
  );
  const GitHubInstallation installation = GitHubInstallation(
    id: 7,
    accountId: 583231,
    accountLogin: 'octocat',
    organization: false,
    allRepositories: false,
  );

  test('free repository names ignore case and count up', () {
    expect(freeRepositoryName('Journal', <String>[]), 'Journal');
    expect(
      freeRepositoryName('Journal', <String>['journal', 'Journal-2']),
      'Journal-3',
    );
  });

  Future<void> open(WidgetTester tester, GitHubUiHarness h) async {
    await tester.pumpWidget(
      h.app(
        Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => showDialog<SetUpSyncFinish>(
              context: context,
              builder: (BuildContext _) => SetUpSyncDialog(
                vault: vault,
                scope: GitHubScope.maybeOf(context)!,
                installations: const <GitHubInstallation>[installation],
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await h.settle(tester, find.text('Create and continue'));
  }

  testWidgets('a name already used is said at the field as it is typed, '
      'with a free one offered', (WidgetTester tester) async {
    final GitHubUiHarness h = await GitHubUiHarness.start(tester);
    h.installed(
      repositories: <Map<String, Object?>>[
        h.gh.repositoryJson(
          id: 1,
          owner: 'octocat',
          ownerId: 583231,
          name: 'journal',
        ),
      ],
    );
    await open(tester, h);
    expect(find.textContaining('already has a repository'), findsOneWidget);
    final FilledButton create = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Create and continue'),
    );
    expect(create.onPressed, isNull, reason: 'nothing is sent');
    await tester.ensureVisible(find.text('Use "Journal-2"'));
    await tester.tap(find.text('Use "Journal-2"'));
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).decoration!.errorText,
      isNull,
    );
    expect(h.gh.to('POST', '/api/user/repos'), isEmpty);
    await h.close(tester);
  });

  testWidgets("GitHub's refusal of a name is said at the field", (
    WidgetTester tester,
  ) async {
    final GitHubUiHarness h = await GitHubUiHarness.start(tester);
    h.installed();
    h.gh.on(
      'POST',
      '/api/user/repos',
      (_) => const FakeReply(
        422,
        json: <String, Object?>{
          'message': 'Repository creation failed.',
          'errors': <Object?>[
            <String, Object?>{'message': 'name already exists on this account'},
          ],
        },
      ),
    );
    await open(tester, h);
    await tester.tap(find.text('Create and continue'));
    await h.settle(tester, find.textContaining('name already exists'));
    expect(find.text('Use "Journal-2"'), findsOneWidget);
    await h.close(tester);
  });

  testWidgets('a new repository leads to a plain confirmation; a place '
      'another vault here syncs with offers that vault', (
    WidgetTester tester,
  ) async {
    final GitHubUiHarness h = await GitHubUiHarness.start(tester);
    h.installed();
    h.gh.on(
      'POST',
      '/api/user/repos',
      (_) => FakeReply(
        201,
        json: h.gh.repositoryJson(
          id: 9,
          owner: 'octocat',
          ownerId: 583231,
          name: 'Journal',
        ),
      ),
    );
    await open(tester, h);
    // Created, then found in the installation.
    h.installed(
      repositories: <Map<String, Object?>>[
        h.gh.repositoryJson(
          id: 9,
          owner: 'octocat',
          ownerId: 583231,
          name: 'Journal',
        ),
      ],
    );
    await tester.runAsync(
      () => h.services.attach(vault.id, h.device.storage, h.device.hooks),
    );
    await tester.tap(find.text('Create and continue'));
    await h.settle(tester, find.text('Upload and sync'));
    expect(find.text('Upload "Journal" to octocat/Journal?'), findsOneWidget);

    // Back, and choose it again while another vault here syncs with it.
    await tester.tap(find.text('Back'));
    await tester.pump();
    await tester.runAsync(
      () => h.device.bindings.save(
        SyncBinding(
          bindingId: StableVaultId.generate().value,
          vault: const VaultId('00000000000000000000000000000002'),
          vaultId: StableVaultId.generate(),
          remoteUrl: 'https://github.com/octocat/Journal.git',
          hosted: const HostedRemote(
            provider: 'github',
            accountId: 583231,
            repositoryId: 9,
            displayName: 'octocat/Journal',
          ),
        ),
      ),
    );
    await tester.tap(find.text('octocat/Journal'));
    await h.settle(tester, find.text('Open that vault'));
    await tester.tap(find.text('Open that vault'));
    await tester.pumpAndSettle();
    expect(find.byType(SetUpSyncDialog), findsNothing);
    await h.close(tester);
  });

  testWidgets('without access, the step opens GitHub and continues by '
      'itself once Plumo is installed', (WidgetTester tester) async {
    final GitHubUiHarness h = await GitHubUiHarness.start(tester);
    h.notInstalled();
    final List<List<GitHubInstallation>> ready = <List<GitHubInstallation>>[];
    await tester.pumpWidget(
      h.app(
        Builder(
          builder: (BuildContext context) => GitHubAccessStep(
            scope: GitHubScope.maybeOf(context)!,
            poll: const Duration(milliseconds: 50),
            onReady: ready.add,
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open GitHub'));
    await tester.pump();
    expect(h.opened.single, h.accounts.installUrl);
    expect(find.textContaining('Waiting for GitHub'), findsOneWidget);
    h.installed();
    for (int i = 0; i < 50 && ready.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(ready.single.single.accountLogin, 'octocat');
    await tester.pumpWidget(const SizedBox());
    await h.close(tester);
  });
}
