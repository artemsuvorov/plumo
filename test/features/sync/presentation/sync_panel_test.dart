import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/sync/application/sync_services.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/application/vault_sync.dart';
import 'package:plumo/features/sync/presentation/sync_panel.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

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

    expect(find.text('Sync now'), findsOneWidget);
    // Real Git work runs outside the test's fake clock; tapping Sync is
    // covered by the bar's own tests.
    await tester.runAsync(() => sync.sync());
    await tester.pump();

    expect(find.textContaining('Synced at'), findsOneWidget);
    expect(find.text('Sync now'), findsOneWidget);
  });

  testWidgets('an unbound vault offers to set sync up, and so does the next '
      'one; a bound vault does not', (WidgetTester tester) async {
    final SyncDevice b = fixture.device('b');
    final SyncDevice c = fixture.device('c');
    final SyncServices unbound = SyncServices(
      bindings: b.bindings,
      records: b.records,
      backends: b.backends,
      vaults: b,
    );
    addTearDown(unbound.stopAll);
    await tester.runAsync(() async {
      await unbound.attach(b.vault.id, b.storage, b.hooks);
      await unbound.attach(c.vault.id, c.storage, c.hooks);
    });
    // The offer is found from files on disk: real time, bounded.
    Future<void> settle(WidgetTester tester) async {
      for (
        int i = 0;
        i < 50 && find.textContaining('Set up').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
    }

    final List<VaultId> offered = <VaultId>[];
    Widget panel(VaultId vault) => MaterialApp(
      theme: plumoTestTheme,
      home: SyncScope(
        services: unbound,
        setUp: (VaultId v, VoidCallback onDone) {
          offered.add(v);
          return Text('Set up sync for ${v.value}');
        },
        child: Scaffold(body: SyncPanel(vault: vault)),
      ),
    );

    await tester.pumpWidget(panel(b.vault.id));
    await settle(tester);
    expect(find.text('Set up sync for ${b.vault.id.value}'), findsOneWidget);

    // Another unbound vault in the same panel: checked again, its own offer.
    await tester.pumpWidget(panel(c.vault.id));
    await settle(tester);
    expect(find.text('Set up sync for ${c.vault.id.value}'), findsOneWidget);
    expect(find.text('Set up sync for ${b.vault.id.value}'), findsNothing);
  });

  testWidgets('a bound vault shows its sync, not the offer', (
    WidgetTester tester,
  ) async {
    await tester.runAsync(
      () => services.attach(a.vault.id, a.storage, a.hooks),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: SyncScope(
          services: services,
          setUp: (VaultId v, VoidCallback onDone) => const Text('offer'),
          child: Scaffold(body: SyncPanel(vault: a.vault.id)),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('offer'), findsNothing);
    expect(find.text('Sync now'), findsOneWidget);
  });
}
