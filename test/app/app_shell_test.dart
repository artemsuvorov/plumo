import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/app/plumo_app.dart';

import '../support/vault_fakes.dart';

const Size _wideWindow = Size(1280, 720);
const Size _compactWindow = Size(400, 800);

Future<void> _pumpApp(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(PlumoApp(vaultService: fakeVaultService().service));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('wide window uses a navigation rail', (tester) async {
    await _pumpApp(tester, _wideWindow);

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.text('No vaults yet'), findsOneWidget);
  });

  testWidgets('compact window uses a bottom navigation bar', (tester) async {
    await _pumpApp(tester, _compactWindow);

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.text('No vaults yet'), findsOneWidget);
  });

  for (final Size size in <Size>[_wideWindow, _compactWindow]) {
    testWidgets('navigates to About and back at $size', (tester) async {
      await _pumpApp(tester, size);

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('No vaults yet'), findsNothing);
      expect(find.text('About'), findsOneWidget);

      await tester.tap(find.text('About'));
      await tester.pumpAndSettle();
      expect(find.text('About Plumo'), findsOneWidget);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('About Plumo'), findsNothing);
      expect(find.text('About'), findsOneWidget);
    });
  }
}
