import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/app/data_location.dart';
import 'package:plumo/app/settings_page.dart';
import 'package:plumo/features/data_root/application/data_root_startup.dart';
import 'package:plumo/features/data_root/application/destination_check.dart';
import 'package:plumo/features/settings/application/settings_controller.dart';
import 'package:plumo/features/settings/domain/app_settings.dart';

import '../support/plumo_test_theme.dart';

void main() {
  late String? picked;
  late SetupProblem? problem;
  late List<String> checked;
  late List<String> changed;
  late ValueNotifier<bool> pending;
  late ValueNotifier<CleanupAttempt?> result;

  setUp(() {
    picked = r'E:\Plumo Data';
    problem = null;
    checked = <String>[];
    changed = <String>[];
    pending = ValueNotifier<bool>(false);
    result = ValueNotifier<CleanupAttempt?>(null);
  });

  Future<void> show(WidgetTester tester, {bool withLocation = true}) async {
    final SettingsController settings = SettingsController(
      InMemoryAppSettingsStore(),
    );
    addTearDown(settings.dispose);
    final Widget page = Scaffold(body: SettingsPage(settings: settings));
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: withLocation
            ? DataLocationScope(
                location: DataLocation(
                  path: r'C:\Users\U\AppData\Local\Plumo\Data',
                  pickFolder: () async => picked,
                  check: (String folder) async {
                    checked.add(folder);
                    return problem;
                  },
                  change: (String folder) async => changed.add(folder),
                  cleanupPending: pending,
                  cleanupResult: result,
                ),
                child: page,
              )
            : page,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shows where the data is, and nothing without a location', (
    tester,
  ) async {
    await show(tester);
    expect(find.text('DATA LOCATION'), findsOne);
    expect(find.text(r'C:\Users\U\AppData\Local\Plumo\Data'), findsOne);
    expect(find.text('Change location'), findsOne);
    await show(tester, withLocation: false);
    expect(find.text('DATA LOCATION'), findsNothing);
  });

  testWidgets('cancelling the folder picker does nothing', (tester) async {
    picked = null;
    await show(tester);
    await tester.tap(find.text('Change location'));
    await tester.pumpAndSettle();
    expect(checked, isEmpty);
    expect(changed, isEmpty);
  });

  testWidgets('a refused folder is explained, and nothing moves', (
    tester,
  ) async {
    problem = const SetupProblem(
      SetupProblemKind.destinationRefused,
      r'E:\Plumo Data',
      destination: DestinationProblem.notEmpty,
    );
    await show(tester);
    await tester.tap(find.text('Change location'));
    await tester.pumpAndSettle();
    expect(find.text('Plumo cannot move its data there'), findsOne);
    expect(
      find.text('That folder is not empty. Choose an empty or new folder.'),
      findsOne,
    );
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(changed, isEmpty);
  });

  testWidgets('the move starts only once confirmed', (tester) async {
    await show(tester);
    await tester.tap(find.text('Change location'));
    await tester.pumpAndSettle();
    expect(checked, <String>[r'E:\Plumo Data']);
    expect(find.text("Move Plumo's data?"), findsOne);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(changed, isEmpty);

    await tester.tap(find.text('Change location'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move'));
    await tester.pumpAndSettle();
    expect(changed, <String>[r'E:\Plumo Data']);
  });

  testWidgets('a cleanup still to finish, or a folder left, is said', (
    tester,
  ) async {
    await show(tester);
    expect(find.textContaining('not removed yet'), findsNothing);
    pending.value = true;
    await tester.pump();
    expect(find.textContaining('not removed yet'), findsOne);
    pending.value = false;
    result.value = CleanupAttempt.oldFolderLeft;
    await tester.pump();
    expect(find.textContaining('not removed yet'), findsNothing);
    expect(find.textContaining('left as it is'), findsOne);
  });
}
