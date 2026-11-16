import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/app/plumo_app.dart';
import 'package:plumo/design/design.dart';
import 'package:plumo/features/settings/domain/app_settings.dart';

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
}
