import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/design/design.dart';
import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/vaults/presentation/vault_list_page.dart';
import 'package:plumo/features/vaults/presentation/vault_list_view_model.dart';

import '../../../support/vault_fakes.dart';
import '../../../support/plumo_test_theme.dart';

void main() {
  // Built lazily inside each test body: futures created in setUp belong to
  // a zone the widget tester's fake async does not drive.
  ({
    VaultService service,
    InMemoryVaultRegistry registry,
    FakeVaultLocations locations,
  })?
  current;
  setUp(() => current = null);
  VaultService service() => (current ??= fakeVaultService()).service;
  InMemoryVaultRegistry registry() => (current ??= fakeVaultService()).registry;
  FakeVaultLocations locations() => (current ??= fakeVaultService()).locations;

  Future<void> pumpPage(
    WidgetTester tester, {
    DirectoryPicker? pickDirectory,
    String? storageNotice,
    bool openLastVault = false,
  }) async {
    final VaultListViewModel viewModel = VaultListViewModel(service());
    addTearDown(viewModel.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: VaultListPage(
          viewModel: viewModel,
          pickDirectory: pickDirectory,
          storageNotice: storageNotice,
          openLastVault: openLastVault,
        ),
      ),
    );
    await viewModel.load();
    await tester.pumpAndSettle();
  }

  /// Names a new vault in the field that New vault shows in the list.
  Future<void> createInPlace(WidgetTester tester, String name) async {
    await tester.tap(find.byTooltip('New vault'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(InlineNameField),
        matching: find.byType(EditableText),
      ),
      name,
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  testWidgets('empty state offers to create a vault', (tester) async {
    await pumpPage(tester);
    expect(find.text('No vaults yet'), findsOneWidget);
    expect(find.byTooltip('New vault'), findsOneWidget);
    expect(find.byTooltip('Open folder'), findsNothing);
  });

  testWidgets('creating a vault adds it to the list', (tester) async {
    await pumpPage(tester);
    await createInPlace(tester, 'Personal');

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(InlineNameField), findsNothing);
    expect(find.text('Personal'), findsOneWidget);
    expect(find.text('Plumo/Personal'), findsOneWidget);
    expect(find.text('No vaults yet'), findsNothing);
    expect(registry().saved.single.name, 'Personal');
  });

  testWidgets('an invalid name is explained and nothing is created', (
    tester,
  ) async {
    await pumpPage(tester);
    await createInPlace(tester, 'a/b');

    expect(find.byType(InlineNameField), findsOneWidget);
    expect(find.textContaining('/'), findsWidgets);
    expect(registry().saved, isEmpty);
  });

  testWidgets('Escape gives up on a new vault', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byTooltip('New vault'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.byType(InlineNameField), findsNothing);
    expect(find.text('No vaults yet'), findsOneWidget);
    expect(registry().saved, isEmpty);
  });

  group('the vault used last', () {
    testWidgets('opens at start, and Back returns to the list', (tester) async {
      await service().createVault('Personal');
      final Vault work = await service().createVault('Work');
      await service().openVault(work.id);
      await pumpPage(tester, openLastVault: true);
      await tester.pumpAndSettle();

      expect(find.text('Work'), findsOneWidget, reason: 'browser title');
      expect(find.text('Vaults'), findsNothing);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Vaults'), findsOneWidget);
      expect(find.text('Personal'), findsOneWidget);
    });

    testWidgets('the vault name in the browser switches vaults', (
      tester,
    ) async {
      final Vault work = await service().createVault('Work');
      await service().openVault(work.id);
      await pumpPage(tester, openLastVault: true);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Switch vault'));
      await tester.pumpAndSettle();
      expect(find.text('Vaults'), findsOneWidget);
    });

    testWidgets('a vault never opened is not opened by itself', (tester) async {
      await service().createVault('Personal');
      await pumpPage(tester, openLastVault: true);
      await tester.pumpAndSettle();

      expect(find.text('Vaults'), findsOneWidget);
    });

    testWidgets('a missing vault is skipped', (tester) async {
      final Vault gone = await service().createVault('Gone');
      await service().openVault(gone.id);
      locations().folder(gone.location).available = false;
      await pumpPage(tester, openLastVault: true);
      await tester.pumpAndSettle();

      expect(find.text('Vaults'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  testWidgets('Open folder registers the picked folder', (tester) async {
    await pumpPage(tester, pickDirectory: () async => 'D:/Notes/Work');
    await tester.tap(find.byTooltip('Open folder'));
    await tester.pumpAndSettle();

    expect(find.text('Work'), findsOneWidget);
    expect(
      registry().saved.single.location,
      const ExternalVaultLocation('D:/Notes/Work'),
    );
  });

  testWidgets('a cancelled folder picker changes nothing', (tester) async {
    await pumpPage(tester, pickDirectory: () async => null);
    await tester.tap(find.byTooltip('Open folder'));
    await tester.pumpAndSettle();
    expect(registry().saved, isEmpty);
  });

  testWidgets('an unavailable vault is marked and does not open', (
    tester,
  ) async {
    final Vault vault = await service().createVault('Gone');
    locations().folder(vault.location).available = false;
    await pumpPage(tester);

    expect(find.text('Folder not found: Plumo/Gone'), findsOneWidget);
    expect(find.text('No vaults yet'), findsNothing);

    await tester.tap(find.text('Gone'));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.text('Vaults'), findsOneWidget, reason: 'stays on the list');
  });

  testWidgets('removing asks first and keeps the folder', (tester) async {
    final Vault vault = await service().createVault('Personal');
    await pumpPage(tester);

    await tester.tap(find.byTooltip('Actions for Personal'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from list'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Nothing is deleted'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Remove from list'));
    await tester.pumpAndSettle();
    expect(find.text('No vaults yet'), findsOneWidget);
    expect(locations().folders.containsKey('app:${vault.name}'), isTrue);
  });

  testWidgets('cancelling removal keeps the vault', (tester) async {
    await service().createVault('Personal');
    await pumpPage(tester);

    await tester.tap(find.byTooltip('Actions for Personal'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from list'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(registry().saved, hasLength(1));
  });

  testWidgets('an unreadable registry shows an error, not an empty list', (
    tester,
  ) async {
    registry().unreadable = true;
    await pumpPage(tester);

    expect(find.textContaining('could not be read'), findsOneWidget);
    expect(find.text('No vaults yet'), findsNothing);
    expect(find.byTooltip('New vault'), findsNothing);
  });

  testWidgets('shows the storage notice when given', (tester) async {
    await pumpPage(tester, storageNotice: 'Stored only in this app.');
    expect(find.text('Stored only in this app.'), findsOneWidget);
  });

  testWidgets('opening a vault shows folders first, then notes', (
    tester,
  ) async {
    final Vault vault = await service().createVault('Personal');
    locations().folder(vault.location)
      ..addFile('zeta.md')
      ..addFile('Alpha.md')
      ..addFile('image.png')
      ..addFile('.hidden.md')
      ..addFolder('Projects')
      ..addFile('Projects/Plumo.md');
    await pumpPage(tester);

    await tester.tap(find.text('Personal'));
    await tester.pumpAndSettle();

    final List<String> shown = tester
        .widgetList<ListTile>(find.byType(ListTile))
        .map((ListTile tile) => (tile.title! as Text).data!)
        .toList();
    expect(shown, <String>['Projects', 'Alpha.md', 'zeta.md']);

    await tester.tap(find.text('Projects'));
    await tester.pumpAndSettle();
    expect(find.text('Plumo.md'), findsOneWidget);
    expect(find.text('Alpha.md'), findsNothing);
  });

  testWidgets('an empty vault says so', (tester) async {
    await service().createVault('Personal');
    await pumpPage(tester);
    await tester.tap(find.text('Personal'));
    await tester.pumpAndSettle();
    expect(find.text('No notes or folders here yet'), findsOneWidget);
  });

  testWidgets('a vault that was just used moves to the top', (tester) async {
    await service().createVault('First');
    await service().createVault('Second');
    await pumpPage(tester);

    List<String> shown() => tester
        .widgetList<ListTile>(find.byType(ListTile))
        .map((ListTile tile) => (tile.title! as Text).data!)
        .toList();
    expect(shown(), <String>['First', 'Second']);

    await tester.tap(find.text('Second'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(shown(), <String>['Second', 'First']);
  });
}
