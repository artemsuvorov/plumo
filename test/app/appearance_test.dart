import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/app/plumo_app.dart';
import 'package:plumo/design/design.dart';
import 'package:plumo/features/markdown/presentation/markdown_view.dart';
import 'package:plumo/features/notes/domain/editor_mode.dart';
import 'package:plumo/features/settings/domain/app_settings.dart';
import 'package:plumo/features/vaults/application/vault_service.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

import '../support/vault_fakes.dart';

void main() {
  Future<InMemoryAppSettingsStore> pumpApp(
    WidgetTester tester, {
    ThemePreference theme = ThemePreference.system,
  }) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final InMemoryAppSettingsStore store = InMemoryAppSettingsStore(
      AppSettings(theme: theme),
    );
    await tester.pumpWidget(
      PlumoApp(vaultService: fakeVaultService().service, settingsStore: store),
    );
    await tester.pumpAndSettle();
    return store;
  }

  PlumoColors colorsOnScreen(WidgetTester tester) =>
      PlumoColors.of(tester.element(find.byType(Scaffold).first));

  testWidgets('follows the system brightness by default', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

    await pumpApp(tester);

    expect(colorsOnScreen(tester), PlumoColors.dark);
  });

  testWidgets('a stored choice overrides the system', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

    await pumpApp(tester, theme: ThemePreference.light);

    expect(colorsOnScreen(tester), PlumoColors.light);
  });

  testWidgets('the theme is chosen in Settings and saved', (tester) async {
    final InMemoryAppSettingsStore store = await pumpApp(tester);
    expect(colorsOnScreen(tester), PlumoColors.light);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();

    expect(colorsOnScreen(tester), PlumoColors.dark);
    expect(store.settings.theme, ThemePreference.dark);
  });

  testWidgets('notes open in the mode chosen in Settings', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ({
      VaultService service,
      InMemoryVaultRegistry registry,
      FakeVaultLocations locations,
    })
    fakes = fakeVaultService();
    final Vault vault = await fakes.service.createVault('Work');
    await fakes.service.openVault(vault.id);
    fakes.locations.folder(vault.location).addFile('a.md', '# A');
    await tester.pumpWidget(
      PlumoApp(
        vaultService: fakes.service,
        layout: AppLayout.workspace,
        settingsStore: InMemoryAppSettingsStore(
          const AppSettings(defaultMode: EditorMode.reading),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Edit'), findsOne, reason: 'opened in Reading');
    expect(find.byType(MarkdownView), findsOne);
  });
}
