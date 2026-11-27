import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/app/app_stores.dart';
import 'package:plumo/app/startup_gate.dart';
import 'package:plumo/features/data_root/application/data_root_startup.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/data_root/domain/data_root_records.dart';

/// A startup that answers with the states it is given, in order.
final class _ScriptedStartup implements AppStartup {
  _ScriptedStartup(this.runs, {this.afterSetUp});

  final List<StartupState> runs;
  final StartupState? afterSetUp;
  int ran = 0;
  int setUps = 0;

  @override
  Future<StartupState> run() async {
    final StartupState state = runs[ran < runs.length ? ran : runs.length - 1];
    ran++;
    return state;
  }

  @override
  Future<StartupState> setUpDefaultRoot() async {
    setUps++;
    return afterSetUp!;
  }
}

final RootId _a = RootId('0123456789abcdef0123456789abcdef');
final RootId _b = RootId('fedcba9876543210fedcba9876543210');

void main() {
  late List<StartupReady> built;

  setUp(() => built = <StartupReady>[]);

  Future<void> show(
    WidgetTester tester,
    AppStartup startup, {
    Future<AppStores> Function(String root, AreaLayout layout)? stores,
  }) async {
    await tester.pumpWidget(
      StartupGate(
        startup: startup,
        appFor: (StartupReady ready) {
          built.add(ready);
          return const Directionality(
            textDirection: TextDirection.ltr,
            child: Text('The app'),
          );
        },
        readOnlyStores: stores ?? AppStores.readOnly,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a ready root shows the app, built once', (tester) async {
    await show(
      tester,
      _ScriptedStartup(<StartupState>[
        const StartupReady(root: 'R', layout: AreaLayout.dataRoot),
      ]),
    );
    expect(find.text('The app'), findsOne);
    expect(built, hasLength(1));
  });

  testWidgets('a first launch is set up only on the user\'s choice', (
    tester,
  ) async {
    final _ScriptedStartup startup = _ScriptedStartup(<StartupState>[
      const StartupSetupNeeded(
        defaultRoot: r'C:\L\Plumo\Data',
        defaultRootFound: false,
      ),
    ], afterSetUp: const StartupReady(root: 'R', layout: AreaLayout.dataRoot));
    await show(tester, startup);
    expect(find.text('Set up Plumo'), findsOne);
    expect(find.text(r'C:\L\Plumo\Data'), findsOne);
    expect(startup.setUps, 0, reason: 'nothing is created by itself');
    expect(built, isEmpty);
    await tester.tap(find.text('Set up a new data folder'));
    await tester.pumpAndSettle();
    expect(startup.setUps, 1);
    expect(find.text('The app'), findsOne);
  });

  testWidgets('a found root is never replaced from the setup screen', (
    tester,
  ) async {
    await show(
      tester,
      _ScriptedStartup(<StartupState>[
        const StartupSetupNeeded(defaultRoot: 'D', defaultRootFound: true),
      ]),
    );
    expect(find.text('Set up a new data folder'), findsNothing);
    expect(find.text('Try again'), findsOne);
  });

  group('every stopping state has its screen and Try again', () {
    final RootMove move = RootMove(
      id: MoveId('00112233445566778899aabbccddeeff'),
      state: MoveState.copying,
      source: RootLocation(path: 'S', rootId: _a),
      destination: RootLocation(path: 'D', rootId: _b),
      startedAt: DateTime.utc(2026),
    );
    final Map<String, StartupState> states = <String, StartupState>{
      'Plumo is already running': const StartupAlreadyRunning(),
      'Plumo cannot find its place on this computer':
          const StartupFoldersUnavailable('HRESULT'),
      'Plumo cannot use its settings folder':
          const StartupBootstrapInaccessible('B', 'denied'),
      'Plumo cannot read where its data is': const StartupBootstrapUnreadable(
        'torn',
      ),
      'This data needs a newer Plumo': const StartupNeedsNewerPlumo('B'),
      "Plumo's data folder is not available": const StartupRootUnavailable(
        r'E:\Plumo',
        'no folder',
      ),
      'Plumo cannot write to its data folder': const StartupRootInaccessible(
        'R',
        'denied',
      ),
      "This is not Plumo's data folder": const StartupNotADataRoot('R'),
      'This is a different Plumo data folder': StartupWrongRoot(
        'R',
        expected: _a,
      ),
      'This data folder was replaced': StartupRootRetired('R', _b),
      'Plumo is already running with this data folder': const StartupRootBusy(
        'R',
      ),
      'This data folder is in the middle of a move': const StartupRootMidMove(
        'R',
      ),
      'Plumo is finishing moving its data': StartupMigrationRecovery(move),
    };
    for (final MapEntry<String, StartupState> e in states.entries) {
      testWidgets(e.key, (tester) async {
        final _ScriptedStartup startup = _ScriptedStartup(<StartupState>[
          e.value,
          const StartupReady(root: 'R', layout: AreaLayout.dataRoot),
        ]);
        await show(tester, startup);
        expect(find.text(e.key), findsOne);
        expect(built, isEmpty, reason: 'no store before a ready root');
        await tester.tap(find.text('Try again'));
        await tester.pumpAndSettle();
        expect(startup.ran, 2);
        expect(find.text('The app'), findsOne);
      });
    }

    testWidgets('an unavailable root shows its path', (tester) async {
      await show(
        tester,
        _ScriptedStartup(<StartupState>[
          const StartupRootUnavailable(r'E:\Plumo Data', 'no folder'),
        ]),
      );
      expect(find.text(r'E:\Plumo Data'), findsOne);
    });
  });

  group('the verification phase', () {
    late Directory root;

    setUp(() => root = Directory.systemTemp.createTempSync('plumo_verify_'));
    tearDown(() => root.deleteSync(recursive: true));

    StartupVerifying verifying() => StartupVerifying(
      root: root.path,
      layout: AreaLayout.dataRoot,
      move: RootMove(
        id: MoveId('00112233445566778899aabbccddeeff'),
        state: MoveState.switched,
        source: RootLocation(path: 'S', rootId: _a),
        destination: RootLocation(path: root.path, rootId: _b),
        startedAt: DateTime.utc(2026),
      ),
    );

    /// Mounts the gate on a verifying start; the check reads real files,
    /// so it runs in real time.
    Future<void> mount(
      WidgetTester tester,
      Future<AppStores> Function(String root, AreaLayout layout) stores,
    ) async {
      await tester.pumpWidget(
        StartupGate(
          startup: _ScriptedStartup(<StartupState>[verifying()]),
          appFor: (StartupReady ready) {
            built.add(ready);
            return const SizedBox();
          },
          readOnlyStores: stores,
        ),
      );
      await tester.pump();
    }

    /// Pumps, letting real time pass for the file reads, until [text]
    /// shows.
    Future<void> untilShown(WidgetTester tester, String text) async {
      for (int i = 0; i < 100 && find.text(text).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(find.text(text), findsOne);
    }

    testWidgets('checks the moved data full-screen, opening no editor', (
      tester,
    ) async {
      final List<AppStores> opened = <AppStores>[];
      await mount(tester, (String r, AreaLayout layout) async {
        final AppStores s = await AppStores.readOnly(r, layout);
        opened.add(s);
        return s;
      });
      expect(find.text('Checking moved data'), findsOne);
      await untilShown(tester, 'The moved data passed every check.');
      expect(built, isEmpty, reason: 'the app is not built');
      expect(opened, hasLength(1));
      expect(opened.single.manager.prepared, isTrue, reason: 'all closed');
    });

    testWidgets('damaged moved data does not pass, and nothing is changed', (
      tester,
    ) async {
      Directory(p.join(root.path, 'vaults')).createSync();
      File(p.join(root.path, 'vaults', 'registry.json'))
          .writeAsStringSync('{"vers');
      await mount(tester, AppStores.readOnly);
      await untilShown(
        tester,
        'The moved data did not pass every check. Nothing was changed.',
      );
      expect(
        File(p.join(root.path, 'vaults', 'registry.json')).readAsStringSync(),
        '{"vers',
      );
    });
  });
}
