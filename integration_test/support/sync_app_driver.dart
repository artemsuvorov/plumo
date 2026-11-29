import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/app/app_stores.dart';
import 'package:plumo/app/compose_plumo.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/github/domain/credential_store.dart';
import 'package:plumo/features/github/domain/github_models.dart';
import 'package:plumo/features/markdown/domain/link_target.dart';
import 'package:plumo/features/sync/domain/hosted_transport.dart';
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/application/vault_identity_store.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../../test/features/sync/support/sync_fixture.dart';
import 'app_driver.dart';
import 'fake_github_world.dart';

/// The whole app, as `main` composes it ([composePlumo]), over temporary
/// folders, an in-memory secure store, and the fake GitHub world, driven
/// through its UI (M7 end-to-end suite, 2026-11-30). Only the endpoints,
/// the secure store, and the folders differ from the app on a device.
class SyncAppDriver extends AppDriver {
  SyncAppDriver(
    super.tester, {
    required super.documents,
    required super.support,
    required this.world,
  });

  final FakeGitHubWorld world;

  /// Survives restarts, as the platform's secure storage does.
  final MemorySecureStore secure = MemorySecureStore();
  final List<Uri> opened = <Uri>[];
  AppStores? _stores;

  AppStores get stores => _stores!;

  @override
  Future<void> start({ExternalLinkOpener? openExternalLink}) async {
    await stop();
    final AppStores stores = _stores = AppStores.over(
      support.path,
      AreaLayout.dataRoot,
    );
    await tester.pumpWidget(
      KeyedSubtree(
        key: UniqueKey(),
        child: composePlumo(
          PlumoComposition(
            stores: stores,
            appVaults: p.join(documents.path, 'Plumo'),
            secureStore: secure,
            // The suite's remotes are local bare repositories.
            hosted: const HostedTransportAllowed(),
            githubApp: const GitHubAppConfig(
              clientId: 'Iv1.e2e',
              slug: 'plumo-e2e',
            ),
            endpoints: world.endpoints,
            openExternalLink: (Uri u) async {
              opened.add(u);
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Stops this app's sync and indexes, as the process ending would.
  /// Each test calls it at its end, with [unmount], while the tester is
  /// in use; tearDown calls it without, for a test that failed midway: a
  /// tearDown that pumps the tester conflicts with the framework's own pump
  /// (CI, 2026-11-30).
  Future<void> stop({bool unmount = true}) async {
    final AppStores? old = _stores;
    if (old != null) {
      if (unmount) {
        // The app goes away first, so none of its work outlives its
        // folders.
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(milliseconds: 500));
      }
      await old.stopSync?.call();
      await old.indexes.closeAll();
    }
    _stores = null;
  }

  /// Pumps while real I/O, Git, and HTTP run, until [finder] matches.
  Future<void> waitFor(Finder finder, {int seconds = 30}) async {
    for (int i = 0; i < seconds * 10 && finder.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    if (finder.evaluate().isEmpty) {
      // What the screen held, so a failure explains itself from its log.
      final List<String> texts = <String>[
        for (final Element e in find.byType(Text).evaluate())
          (e.widget as Text).data ?? '',
      ].where((String t) => t.isNotEmpty).take(40).toList();
      // ignore: avoid_print
      print('SCREEN: ${texts.join(' | ')}');
    }
    expect(finder, findsWidgets, reason: 'waited ${seconds}s');
  }

  Future<void> tapText(String text, {int seconds = 30}) async {
    final Finder f = find.text(text);
    await waitFor(f, seconds: seconds);
    await _tapWhenHittable(f);
  }

  /// Taps [finder] once it can take the tap: scrolled into view, and
  /// nothing moving or lying over it. On CI's emulator the on-screen
  /// keyboard opens for a focused field and moves the dialog, and a tap
  /// sent meanwhile landed on another widget (CI, 2026-11-30).
  Future<void> _tapWhenHittable(Finder finder) async {
    await tester.ensureVisible(finder.last);
    await settle();
    final Finder hittable = finder.hitTestable();
    await waitFor(hittable, seconds: 10);
    await tester.tap(hittable.last);
    await tester.pump();
  }

  /// Lets animations end, for at most a few seconds: a dialog's countdown
  /// would otherwise keep frames coming.
  Future<void> settle() async {
    try {
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
    } on FlutterError {
      // Still animating: the tap waits for hit-testability instead.
    }
  }

  /// The sync card's headline.
  String headline() => tester
      .widget<Text>(find.byKey(const ValueKey<String>('sync headline')))
      .data!;

  Future<void> waitForHeadline(Pattern want, {int seconds = 30}) async {
    bool matches() {
      final Finder f = find.byKey(const ValueKey<String>('sync headline'));
      if (f.evaluate().isEmpty) {
        return false;
      }
      final String h = headline();
      return want is String ? h == want : want.allMatches(h).isNotEmpty;
    }

    for (int i = 0; i < seconds * 10 && !matches(); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      matches(),
      isTrue,
      reason: 'headline was "${_headlineOrNone()}", detail "${_detail()}"',
    );
  }

  String _detail() {
    final Finder f = find.byKey(const ValueKey<String>('sync detail'));
    return f.evaluate().isEmpty ? '(none)' : tester.widget<Text>(f).data!;
  }

  String _headlineOrNone() {
    final Finder f = find.byKey(const ValueKey<String>('sync headline'));
    return f.evaluate().isEmpty ? '(none)' : headline();
  }

  /// Connect GitHub through the device flow: the code dialog, the page
  /// opened in the "browser", the approval, and the account confirmed.
  Future<void> connectThroughDialogs() async {
    await tapText('Open GitHub');
    expect(opened.last, world.endpoints.verificationUri);
    await tapText('Yes, this is me');
  }

  /// "Sync with GitHub" on the open vault, to a new private repository
  /// named [repository] (the suggested name when null).
  Future<void> syncWithNewRepository({
    String? repository,
    bool connect = true,
  }) async {
    await tapSyncWithGitHub();
    if (connect) {
      await connectThroughDialogs();
    }
    await waitFor(find.text('Create and continue'));
    if (repository != null) {
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        repository,
      );
      await tester.pump();
    }
    await tapText('Create and continue');
    await tapText('Upload and sync');
    await tapText('Done', seconds: 60);
    await tester.pumpAndSettle();
  }

  /// The "Sync with GitHub" button of a vault that is only on this device.
  Future<void> tapSyncWithGitHub() async {
    final Finder button = find.ancestor(
      of: find.text('Sync with GitHub'),
      matching: find.byWidgetPredicate((Widget w) => w is FilledButton),
    );
    await waitFor(button);
    await _tapWhenHittable(button.first);
  }

  /// "Get a vault from GitHub" from the vault list or empty workspace.
  Future<void> startImport() async {
    if (!workspace) {
      // The vault list holds it: back to it from a vault.
      // A page still sliding in leaves the list visible beneath it.
      await tester.pumpAndSettle();
      while (find.byTooltip('New vault').evaluate().isEmpty) {
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
    }
    // A message at the bottom of the screen would take the tap.
    for (
      int i = 0;
      i < 120 && find.byType(SnackBar).evaluate().isNotEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final Finder f = find.text('Get a vault from GitHub');
    if (f.evaluate().isEmpty && workspace) {
      await tapWhenShown(find.byTooltip('Switch vault'));
      await tapText('Get a vault from GitHub…');
      return;
    }
    await tapText('Get a vault from GitHub');
  }

  /// Waits until no message (snack bar) is shown: one at the bottom of the
  /// screen would take a tap meant for what is under it.
  Future<void> waitForMessagesGone() async {
    for (
      int i = 0;
      i < 200 && find.byType(SnackBar).evaluate().isNotEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Shows the vault called [name], from the switcher or the vault list.
  Future<void> openVaultNamed(String name) async {
    await waitForMessagesGone();
    if (workspace) {
      await tapWhenShown(find.byTooltip('Switch vault'));
      await tapText(name);
    } else {
      // A page still sliding in leaves the list visible beneath it.
      await tester.pumpAndSettle();
      while (find.byTooltip('New vault').evaluate().isEmpty) {
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
      await tapText(name);
      await waitFor(
        find.descendant(of: find.byType(AppBar), matching: find.text(name)),
      );
    }
    await tester.pumpAndSettle();
  }

  /// Removes the vault called [name] from Plumo's list, confirming.
  Future<void> removeVaultNamed(String name) async {
    if (workspace) {
      await tapWhenShown(find.byTooltip('Switch vault'));
      await tapText('Remove "$name" from list');
    } else {
      // A page still sliding in leaves the list visible beneath it.
      await tester.pumpAndSettle();
      while (find.byTooltip('New vault').evaluate().isEmpty) {
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
      await tapWhenShown(find.byTooltip('Actions for $name'));
      await tapText('Remove from list');
    }
    await waitFor(find.textContaining('Nothing is deleted'));
    await tapText('Remove from list');
    await tester.pumpAndSettle();
  }

  /// Picks the vault listed as [name] in "Get a vault from GitHub" and
  /// accepts the name offered.
  Future<void> pickRemoteVault(String repositoryFullName) async {
    await tapText(repositoryFullName);
    await waitFor(find.text('Get vault'));
  }

  /// The bindings this app's device keeps.
  Future<List<SyncBinding>> bindings() async =>
      (await stores.syncBindings.load()).bindings;

  File vaultFile(String vault, String path) => noteFile('$vault/$path');
}

/// Another device on the same remote, played by the sync engine over its
/// own folder and sync area, as another installation would be.
final class OtherDevice {
  OtherDevice._(this.device, this.services);

  static Future<OtherDevice> create(String root, String name) async {
    final SyncDevice d = SyncFixture(root).device(name);
    final SyncServices s = SyncServices(
      bindings: d.bindings,
      records: d.records,
      backends: d.backends,
      vaults: d,
    );
    await s.attach(d.vault.id, d.storage, d.hooks);
    return OtherDevice._(d, s);
  }

  final SyncDevice device;
  final SyncServices services;

  String get folder => device.folder;

  /// Uploads its vault to [repoPath] as the first device would.
  Future<StableVaultId> upload(String repoPath) async {
    await services.setUpWithUpload(device.vault, url: repoPath);
    return ((await readVaultIdentity(
      device.storage,
    )) as IdentityFound).identity.vaultId;
  }

  /// Downloads [vaultId] from [repoPath] into its empty vault.
  Future<void> download(String repoPath, StableVaultId vaultId) async {
    await services.setUpWithDownload(
      device.vault,
      vaultId: vaultId,
      url: repoPath,
    );
  }

  void write(String path, String text) =>
      File(p.joinAll(<String>[folder, ...path.split('/')]))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);

  String read(String path) =>
      File(p.joinAll(<String>[folder, ...path.split('/')])).readAsStringSync();

  Future<SyncOutcome> sync() => services.of(device.vault.id)!.sync();

  Future<void> close() => services.stopAll();
}

/// The vault [id] of this app's registry, by name.
VaultId? vaultNamed(List<Vault> vaults, String name) => vaults
    .where((Vault v) => v.name == name)
    .map((Vault v) => v.id)
    .firstOrNull;
