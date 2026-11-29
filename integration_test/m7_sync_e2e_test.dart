import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/presentation/sync_status.dart';

import 'support/app_driver.dart';
import 'support/fake_github_world.dart';
import 'support/sync_app_driver.dart';

/// M7 end to end (owner, 2026-11-30), on Windows and Android: the app as
/// `main` composes it, driven through its navigation and dialogs, over real
/// storage and real Git to local bare repositories, with a fake GitHub for
/// the device flow, installations, and the REST API. Another device is
/// played by the sync engine on its own folder. Only GitHub's real browser
/// authorization and looking at the screens stay manual.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory documents;
  late Directory support;
  late Directory other;
  late FakeGitHubWorld world;
  late SyncAppDriver app;
  final List<OtherDevice> devices = <OtherDevice>[];

  setUp(() async {
    (documents, support) = await AppDriver.createDirectories('m7');
    other = await support.createTemp('other_');
    world = await FakeGitHubWorld.start(other.path);
  });

  tearDown(() async {
    for (final OtherDevice d in devices) {
      await d.close();
    }
    devices.clear();
    await app.stop(unmount: false);
    await world.close();
    await AppDriver.deleteDirectories(documents, support);
  });

  Future<OtherDevice> otherDevice(String name) async {
    final OtherDevice d = await OtherDevice.create(other.path, name);
    devices.add(d);
    return d;
  }

  String noteNamed(String vault, String title) =>
      app.vaultFile(vault, '$title.md').readAsStringSync();

  testWidgets('set up sync, sync both ways, Check now, and a conflict', (
    WidgetTester tester,
  ) async {
    app = SyncAppDriver(
      tester,
      documents: documents,
      support: support,
      world: world,
    );
    await app.start();
    await app.createVault('Journal');
    await app.createNote('Plan');
    await tester.enterText(app.editorField(), 'first\n');
    await app.leaveNote('Plan.md');

    // Connect, a new private repository, upload.
    await app.syncWithNewRepository();
    final WorldRepo repo = world.byName('Journal')!;
    expect(repo.private, isTrue);
    final SyncBinding binding = (await app.bindings()).single;
    expect(binding.hosted!.repositoryId, repo.id);
    await app.waitForHeadline(RegExp(r'^(Last s|S)ynced at '));

    // The other device gets it.
    final OtherDevice phone = await otherDevice('phone');
    await phone.download(repo.path, binding.vaultId);
    expect(phone.read('Plan.md'), 'first\n');

    // Its change is found by Check now, which changes nothing here.
    phone.write('Plan.md', 'from the phone\n');
    expect(await phone.sync(), isA<SyncDone>());
    await app.tapText('Check now');
    await app.waitForHeadline('New changes are waiting');
    expect(noteNamed('Journal', 'Plan'), 'first\n');

    // Sync now brings it, and the tree shows a note it adds.
    phone.write('Ideas/Idea.md', 'idea\n');
    expect(await phone.sync(), isA<SyncDone>());
    await app.tapText('Sync now');
    await app.waitForHeadline(RegExp(r'^Synced at '));
    expect(noteNamed('Journal', 'Plan'), 'from the phone\n');
    await app.waitFor(app.entry('Ideas'));

    // An edit here shows at once as not synced, and reaches the phone.
    await app.openNote('Plan.md');
    await tester.enterText(app.editorField(), 'from the app\n');
    await app.leaveNote('Plan.md');
    await app.waitForHeadline(notSyncedYet);
    await app.tapText('Sync now');
    await app.waitForHeadline(RegExp(r'^Synced at '));
    expect(await phone.sync(), isA<SyncDone>());
    expect(phone.read('Plan.md'), 'from the app\n');

    // Both change the same line: a conflict, both versions kept.
    phone.write('Plan.md', 'phone version\n');
    expect(await phone.sync(), isA<SyncDone>());
    await app.openNote('Plan.md');
    await tester.enterText(app.editorField(), 'app version\n');
    await app.leaveNote('Plan.md');
    await app.tapText('Sync now');
    await app.waitFor(find.text('1 conflict needs a choice'), seconds: 60);
    final String all = <String>[
      for (final FileSystemEntity f in Directory(
        p.join(documents.path, 'Plumo', 'Journal'),
      ).listSync(recursive: true))
        if (f is File && f.path.endsWith('.md')) f.readAsStringSync(),
    ].join('\n');
    expect(all, contains('app version'));
    expect(all, contains('phone version'));
    await app.tapText('1 conflict needs a choice');
    await app.waitFor(find.textContaining('Plan'));
    await app.stop();
  });

  /// A repository on GitHub that another device filled.
  Future<(WorldRepo, OtherDevice)> seeded(String name) async {
    final OtherDevice laptop = await otherDevice('laptop');
    laptop.write('Plan.md', 'from the laptop\n');
    final WorldRepo repo = world.addRepository(name);
    await laptop.upload(repo.path);
    return (repo, laptop);
  }

  testWidgets('import on an empty installation; removing keeps the files; '
      'getting it again reopens the folder as it is', (
    WidgetTester tester,
  ) async {
    app = SyncAppDriver(
      tester,
      documents: documents,
      support: support,
      world: world,
    );
    await seeded('Journal');
    await app.start();

    await app.startImport();
    await app.connectThroughDialogs();
    await app.pickRemoteVault('octocat/Journal');
    await app.tapText('Get vault');
    await app.waitFor(app.entry('Plan.md'), seconds: 60);
    expect(noteNamed('Journal', 'Plan'), 'from the laptop\n');
    await app.waitForHeadline(RegExp(r'^(Last s|S)ynced at '));
    expect(
      (await app.bindings()).single.hosted!.displayName,
      'octocat/Journal',
    );

    // Removed from the list: every file stays.
    await app.removeVaultNamed('Journal');
    expect(noteNamed('Journal', 'Plan'), 'from the laptop\n');
    app.vaultFile('Journal', 'Plan.md').writeAsStringSync('kept here\n');

    // Getting it again finds the folder: Reopen, nothing overwritten.
    await app.startImport();
    await app.pickRemoteVault('octocat/Journal');
    await app.tapText('Get vault');
    await app.waitFor(find.text('Reopen "Journal"?'));
    await app.tapText('Reopen');
    await app.waitFor(app.entry('Plan.md'), seconds: 60);
    expect(noteNamed('Journal', 'Plan'), 'kept here\n');
    final List<SyncBinding> bindings = await app.bindings();
    expect(bindings, hasLength(1), reason: 'the earlier binding, relinked');
    await app.waitForHeadline(notSyncedYet);
    await app.stop();
  });

  testWidgets('a name used here, and a repository another vault here '
      'already syncs with', (WidgetTester tester) async {
    app = SyncAppDriver(
      tester,
      documents: documents,
      support: support,
      world: world,
    );
    await seeded('Journal');
    await app.start();
    await app.createVault('Journal');

    await app.startImport();
    await app.connectThroughDialogs();
    await app.pickRemoteVault('octocat/Journal');
    await app.tapText('Get vault');
    await app.waitFor(find.textContaining('already on this device'));
    await app.tapText('Use "Journal 2"');
    await app.tapText('Get vault');
    await app.waitFor(app.entry('Plan.md'), seconds: 60);
    expect(noteNamed('Journal 2', 'Plan'), 'from the laptop\n');

    // The local "Journal" aimed at the repository "Journal 2" syncs with.
    await app.openVaultNamed('Journal');
    await app.tapSyncWithGitHub();
    await app.tapText('octocat/Journal');
    await app.waitFor(find.text('Already synced on this device'));
    await app.tapText('Open that vault');
    await app.waitFor(app.entry('Plan.md'));
    expect(await app.bindings(), hasLength(1), reason: 'nothing bound');
    await app.stop();
  });

  testWidgets('access given on GitHub continues by itself; a renamed '
      'repository is followed after consent; lost access keeps every note', (
    WidgetTester tester,
  ) async {
    app = SyncAppDriver(
      tester,
      documents: documents,
      support: support,
      world: world,
    );
    world.installed = false;
    await app.start();
    await app.createVault('Journal');
    await app.createNote('Plan');
    await tester.enterText(app.editorField(), 'mine\n');
    await app.leaveNote('Plan.md');

    await app.tapSyncWithGitHub();
    await app.connectThroughDialogs();
    await app.waitFor(find.text('Give Plumo access on GitHub'));
    await app.tapText('Open GitHub');
    expect(app.opened.last.path, contains('/installations/new'));
    world.installed = true; // The user chose repositories on GitHub.
    await app.tapText('Create and continue', seconds: 30);
    await app.tapText('Upload and sync');
    await app.tapText('Done', seconds: 60);
    await tester.pumpAndSettle();
    final WorldRepo repo = world.byName('Journal')!;

    // Renamed on GitHub: sync stops, says so, and follows only on consent.
    world.rename(repo, 'Diary');
    await app.tapText('Sync now');
    await app.waitFor(find.text('Use the new address'), seconds: 60);
    expect(app.headline(), 'Sync failed');
    await app.tapText('Use the new address');
    // Asked once more, with what changes: followed only on consent.
    await app.waitFor(find.text("Use the repository's new address?"));
    await app.tapText('Use the new address');
    await tester.pumpAndSettle();
    await app.tapText('Sync now');
    await app.waitForHeadline(RegExp(r'^Synced at '), seconds: 60);
    final SyncBinding b = (await app.bindings()).single;
    expect(b.remoteUrl, repo.path);
    expect(b.hosted!.repositoryId, repo.id);
    expect(b.hosted!.displayName, 'octocat/Diary');

    // Removed from Plumo's access: sync says so; nothing here changes.
    world.removeAccess(repo);
    await app.openNote('Plan.md');
    await tester.enterText(app.editorField(), 'still mine\n');
    await app.leaveNote('Plan.md');
    await app.tapText('Sync now');
    await app.waitFor(find.textContaining('can no longer reach'), seconds: 60);
    expect(noteNamed('Journal', 'Plan'), 'still mine\n');
    await app.stop();
  });
}
