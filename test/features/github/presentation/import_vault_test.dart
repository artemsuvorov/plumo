import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/github/presentation/import_vault.dart';
import 'package:plumo/features/sync/application/sync_setup.dart';
import 'package:plumo/features/sync/application/vault_import.dart';
import 'package:plumo/features/sync/domain/remote_directory.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../../sync/support/fake_remote_directory.dart';
import '../support/github_ui_harness.dart';

/// "Get a vault from GitHub" (F4, owner, 2026-11-29): the vaults found are
/// listed by name; a name already used on this device is said so, with
/// another offered, never taken silently; a vault already here is opened
/// instead of copied.
void main() {
  const RemoteLocation location = RemoteLocation(
    hosted: HostedRemote(
      provider: 'github',
      accountId: 583231,
      repositoryId: 42,
      displayName: 'octocat/Journal',
    ),
    url: 'unused',
    name: 'Journal',
  );

  ({VaultImport importer, List<String> created}) importerFor(
    GitHubUiHarness h,
    FakeRemoteDirectory found,
  ) {
    final List<String> created = <String>[];
    return (
      importer: VaultImport(
        folderIdentity: (_) async => null,
        register: (_) async => throw StateError('no folder here'),
        setup: SyncSetup(sync: h.services, directory: found),
        bindings: h.device.bindings,
        vaultNames: () async => <String>['journal'],
        create: (String name) async {
          created.add(name);
          throw const VaultImportRejected('Stopped here by the test.');
        },
        open: (_) async {},
      ),
      created: created,
    );
  }

  Future<void> start(
    WidgetTester tester,
    GitHubUiHarness h,
    VaultImport importer,
  ) async {
    await tester.pumpWidget(
      h.app(
        Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () => importVaultFromGitHub(context, importer),
            child: const Text('import'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('import'));
  }

  testWidgets('a taken name is refused explicitly, and the offered name is '
      'used only when chosen', (WidgetTester tester) async {
    final GitHubUiHarness h = await GitHubUiHarness.start(tester);
    h.installed();
    final FakeRemoteDirectory found = FakeRemoteDirectory()
      ..listed.add(location)
      ..contents[location] = RemoteHoldsVault(StableVaultId.generate());
    final i = importerFor(h, found);
    await start(tester, h, i.importer);
    await h.settle(tester, find.text('octocat/Journal'));
    await tester.tap(find.text('octocat/Journal'));
    await h.settle(tester, find.text('Get vault'));
    await tester.tap(find.text('Get vault'));
    await h.settle(tester, find.textContaining('already on this device'));
    expect(i.created, isEmpty, reason: 'nothing is created under a taken name');

    await tester.tap(find.text('Use "Journal 2"'));
    await tester.pump();
    await tester.tap(find.text('Get vault'));
    await h.settle(tester, find.text('Stopped here by the test.'));
    expect(i.created, <String>['Journal 2']);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await h.close(tester);
  });

  testWidgets('a vault already on this device is opened, not copied', (
    WidgetTester tester,
  ) async {
    final GitHubUiHarness h = await GitHubUiHarness.start(tester);
    h.installed();
    final VaultId here = h.device.register(h.device.folder);
    final StableVaultId id = StableVaultId.generate();
    await tester.runAsync(
      () => h.device.bindings.save(
        SyncBinding(
          bindingId: StableVaultId.generate().value,
          vault: here,
          vaultId: id,
          remoteUrl: 'https://github.com/octocat/Journal.git',
          hosted: location.hosted,
        ),
      ),
    );
    final FakeRemoteDirectory found = FakeRemoteDirectory()
      ..listed.add(location)
      ..contents[location] = RemoteHoldsVault(id);
    final i = importerFor(h, found);
    await start(tester, h, i.importer);
    await h.settle(tester, find.textContaining('Already on this device'));
    await tester.tap(find.text('Journal'));
    await tester.pump();
    expect(h.openedVaults, <VaultId>[here]);
    expect(i.created, isEmpty);
    await h.close(tester);
  });
}
