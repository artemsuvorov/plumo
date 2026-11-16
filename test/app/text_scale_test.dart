import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/app/plumo_app.dart';
import 'package:plumo/design/design.dart';

import '../support/vault_fakes.dart';

/// Every screen of the app at 200% text, on a phone and on a desktop
/// window. A clipped or overlapping control shows up as an overflow error,
/// which fails the test.
Future<void> _typeName(WidgetTester tester, String name) async {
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

void main() {
  const Map<String, Size> windows = <String, Size>{
    'phone': Size(360, 780),
    'desktop': Size(1280, 720),
  };

  for (final MapEntry<String, Size> window in windows.entries) {
    testWidgets('200% text on a ${window.key}', (tester) async {
      tester.view.physicalSize = window.value;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await tester.pumpWidget(
        PlumoApp(
          vaultService: fakeVaultService().service,
          storageNotice:
              'Notes are stored only inside this app on this device. '
              'Uninstalling the app deletes them.',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No vaults yet'), findsOne);

      // A vault, named in place, with a refused name explained first.
      await tester.tap(find.byTooltip('New vault'));
      await tester.pumpAndSettle();
      await _typeName(tester, 'a/b');
      expect(find.byType(InlineNameField), findsOne);
      await _typeName(tester, 'Personal');

      // Settings, with the theme control.
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Theme'), findsOne);
      await tester.tap(find.text('Home'));
      await tester.pumpAndSettle();

      // The vault browser, a folder, and a note in the editor.
      await tester.drag(find.byType(ListView), const Offset(0, -2000));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Personal'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('New folder'));
      await tester.pumpAndSettle();
      await _typeName(tester, 'Projects');
      await tester.tap(find.byTooltip('New note'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Rename note'));
      await tester.pumpAndSettle();
      await _typeName(tester, 'Ideas');
      await tester.enterText(find.byType(TextField), '# Ideas\n\nSome text.');
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('View mode'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reading').last);
      await tester.pumpAndSettle();
      expect(find.text('Some text.'), findsOne);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Projects'), findsOne);
      expect(tester.takeException(), isNull);
    });
  }
}
