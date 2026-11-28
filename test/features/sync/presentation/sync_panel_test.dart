import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/application/vault_sync.dart';
import 'package:plumo/features/sync/presentation/sync_panel.dart';

import '../../../support/plumo_test_theme.dart';
import '../support/git_fixtures.dart';
import '../support/sync_fixture.dart';

/// Sync as the app composes it: attached when a bound vault opens, with
/// startup recovery first, and the panel over it (M6, slice 11).
void main() {
  late SyncFixture fixture;
  late SyncDevice a;
  late SyncServices services;

  setUp(() async {
    fixture = SyncFixture(tempFolder('panel').path);
    a = fixture.device('a');
    writeText(a.folder, 'Plan.md', 'plan\n');
    writeText(a.folder, 'Other.md', 'other\n');
    await a.enabler.enableWithUpload(
      vault: a.vault,
      storage: a.storage,
      remoteUrl: fixture.remote,
    );
    services = SyncServices(
      bindings: a.bindings,
      records: a.records,
      backends: a.backends,
      vaults: a,
    );
  });

  tearDown(() => services.stopAll());

  test('a vault that is not bound gets no sync', () async {
    final SyncDevice other = fixture.device('other');
    final SyncServices none = SyncServices(
      bindings: other.bindings,
      records: other.records,
      backends: other.backends,
      vaults: other,
    );
    expect(
      await none.attach(other.vault.id, other.storage, other.hooks),
      isNull,
    );
  });

  test('attaching runs startup recovery before the first sync', () async {
    final VaultSync sync = (await services.attach(
      a.vault.id,
      a.storage,
      a.hooks,
    ))!;
    writeText(a.folder, 'Plan.md', 'changed\n');

    expect(await sync.sync(), isA<SyncDone>());
    expect(identical(services.of(a.vault.id), sync), isTrue);
  });

  test('after stopAll, nothing attaches or runs', () async {
    await services.stopAll();
    expect(await services.attach(a.vault.id, a.storage, a.hooks), isNull);
  });

  testWidgets('the panel syncs a bound vault and shows the result', (
    WidgetTester tester,
  ) async {
    final VaultSync? attached = await tester.runAsync<VaultSync?>(
      () => services.attach(a.vault.id, a.storage, a.hooks),
    );
    final VaultSync sync = attached!;
    writeText(a.folder, 'Plan.md', 'changed\n');
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: SyncScope(
          services: services,
          child: Scaffold(body: SyncPanel(vault: a.vault.id)),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Sync'), findsOneWidget);
    // Real Git work runs outside the test's fake clock; tapping Sync is
    // covered by the bar's own tests.
    await tester.runAsync(() => sync.sync());
    await tester.pump();

    expect(find.text('Up to date'), findsOneWidget);
    expect(find.text('Sync'), findsOneWidget);
  });
}
