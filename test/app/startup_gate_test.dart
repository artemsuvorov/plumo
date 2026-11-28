import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/app/app_stores.dart';
import 'package:plumo/app/idle_detector.dart';
import 'package:plumo/core/storage_activity.dart';
import 'package:plumo/app/startup_gate.dart';
import 'package:plumo/features/data_root/application/data_root_manager.dart';
import 'package:plumo/features/data_root/application/data_root_startup.dart';
import 'package:plumo/features/data_root/application/destination_check.dart';
import 'package:plumo/features/data_root/domain/data_area.dart';
import 'package:plumo/features/data_root/domain/data_root_records.dart';

/// A startup that answers with the states it is given, in order.
final class _ScriptedStartup implements AppStartup {
  _ScriptedStartup(this.runs, {this.afterSetUp, this.afterVerification});

  final List<StartupState> runs;
  final StartupState? afterSetUp;
  final StartupState Function(bool passed)? afterVerification;
  int ran = 0;
  int setUps = 0;
  final List<bool> verified = <bool>[];

  @override
  Future<StartupState> finishVerification({required bool passed}) async {
    verified.add(passed);
    return afterVerification!(passed);
  }

  @override
  Future<StartupState> run() async {
    final StartupState state = runs[ran < runs.length ? ran : runs.length - 1];
    ran++;
    return state;
  }

  @override
  Future<StartupState> setUpNewRoot([String? path]) async {
    setUps++;
    setUpAt.add(path);
    return afterSetUp!;
  }

  final List<String?> setUpAt = <String?>[];
  final List<String> used = <String>[];
  int legacyMoves = 0;
  int legacyKept = 0;
  StartupState Function(String path)? afterUse;
  StartupState? afterLegacy;

  @override
  Future<StartupState> useExistingRoot(String path) async {
    used.add(path);
    return afterUse!(path);
  }

  @override
  Future<StartupState> moveLegacyData() async {
    legacyMoves++;
    return afterLegacy!;
  }

  @override
  Future<StartupState> useLegacyForNow() async {
    legacyKept++;
    return afterLegacy!;
  }

  SetupProblem? checkAnswer;
  StartupState? afterChange;
  Future<void>? changeGate;
  final List<String> changedTo = <String>[];
  final List<CleanupAttempt> cleanupAnswers = <CleanupAttempt>[];
  int cleanups = 0;

  @override
  Future<SetupProblem?> checkNewLocation(
    String destination, {
    List<String> vaultFolders = const <String>[],
  }) async => checkAnswer;

  @override
  Future<StartupState> changeLocation(
    String destination, {
    required DataRootManager areas,
    List<String> vaultFolders = const <String>[],
    void Function(MoveProgress progress)? onProgress,
  }) async {
    changedTo.add(destination);
    onProgress?.call(const MoveProgress(MovePhase.copying, filesCopied: 3));
    await changeGate;
    return afterChange!;
  }

  @override
  Future<CleanupAttempt> retryCleanup() async {
    cleanups++;
    return cleanupAnswers.isEmpty
        ? CleanupAttempt.notNeeded
        : cleanupAnswers.removeAt(0);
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
    Future<String?> Function()? pickFolder,
  }) async {
    await tester.pumpWidget(
      StartupGate(
        startup: startup,
        appFor: (StartupReady ready, DataLocationHost _) {
          built.add(ready);
          return const Directionality(
            textDirection: TextDirection.ltr,
            child: Text('The app'),
          );
        },
        readOnlyStores: stores ?? AppStores.readOnly,
        pickFolder: pickFolder,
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

  group('setup', () {
    const StartupReady ready = StartupReady(
      root: 'R',
      layout: AreaLayout.dataRoot,
    );
    const StartupSetupNeeded fresh = StartupSetupNeeded(
      defaultRoot: r'C:\L\Plumo\Data',
      defaultRootFound: false,
    );

    testWidgets("a first launch is set up only on the user's choice", (
      tester,
    ) async {
      final _ScriptedStartup startup = _ScriptedStartup(<StartupState>[
        fresh,
      ], afterSetUp: ready);
      await show(tester, startup);
      expect(find.text('Set up Plumo'), findsOne);
      expect(startup.setUps, 0, reason: 'nothing is created by itself');
      expect(built, isEmpty);
      await tester.tap(find.text('Set up a new data folder'));
      await tester.pumpAndSettle();
      expect(startup.setUpAt, <String?>[null]);
      expect(find.text('The app'), findsOne);
    });

    testWidgets('a new folder elsewhere, or an existing one, is picked', (
      tester,
    ) async {
      final _ScriptedStartup startup = _ScriptedStartup(<StartupState>[
        fresh,
      ], afterSetUp: fresh)..afterUse = (String _) => fresh;
      String? picked = r'D:\Plumo Data';
      await show(tester, startup, pickFolder: () async => picked);
      await tester.tap(find.text('Set up a new data folder elsewhere'));
      await tester.pumpAndSettle();
      expect(startup.setUpAt, <String?>[r'D:\Plumo Data']);
      await tester.tap(find.text('Browse for an existing data folder'));
      await tester.pumpAndSettle();
      expect(startup.used, <String>[r'D:\Plumo Data']);
      // Cancelling the picker does nothing.
      picked = null;
      await tester.tap(find.text('Browse for an existing data folder'));
      await tester.pumpAndSettle();
      expect(startup.used, hasLength(1));
    });

    testWidgets('without a folder picker, only the default is offered', (
      tester,
    ) async {
      await show(tester, _ScriptedStartup(<StartupState>[fresh]));
      expect(find.text('Browse for an existing data folder'), findsNothing);
      expect(find.text('Set up a new data folder elsewhere'), findsNothing);
      expect(find.text('Set up a new data folder'), findsOne);
    });

    testWidgets('a found folder is offered first and never replaced', (
      tester,
    ) async {
      final _ScriptedStartup startup = _ScriptedStartup(<StartupState>[
        const StartupSetupNeeded(defaultRoot: 'D', defaultRootFound: true),
      ])..afterUse = (String _) => ready;
      await show(tester, startup, pickFolder: () async => 'X');
      expect(
        find.widgetWithText(FilledButton, 'Use the data folder found'),
        findsOne,
      );
      expect(find.text('Set up a new data folder'), findsNothing);
      expect(find.text('Set up a new data folder elsewhere'), findsNothing);
      await tester.tap(find.text('Use the data folder found'));
      await tester.pumpAndSettle();
      expect(startup.used, <String>['D']);
      expect(find.text('The app'), findsOne);
    });

    testWidgets('earlier data is offered to move, or to keep for now', (
      tester,
    ) async {
      final _ScriptedStartup startup =
          _ScriptedStartup(<StartupState>[
              const StartupSetupNeeded(
                defaultRoot: 'D',
                defaultRootFound: false,
                legacyRoot: 'R',
              ),
            ])
            ..afterLegacy = const StartupSetupNeeded(
              defaultRoot: 'D',
              defaultRootFound: false,
              legacyRoot: 'R',
            );
      await show(tester, startup);
      expect(
        find.widgetWithText(FilledButton, 'Move data from the earlier version'),
        findsOne,
      );
      await tester.tap(find.text('Move data from the earlier version'));
      await tester.pumpAndSettle();
      expect(startup.legacyMoves, 1);
      await tester.tap(
        find.text('Keep using the earlier data as it is for now'),
      );
      await tester.pumpAndSettle();
      expect(startup.legacyKept, 1);
    });

    testWidgets('a refused choice says why, with its folder', (tester) async {
      await show(
        tester,
        _ScriptedStartup(<StartupState>[
          const StartupSetupNeeded(
            defaultRoot: 'D',
            defaultRootFound: false,
            problem: SetupProblem(
              SetupProblemKind.destinationRefused,
              r'E:\Mine',
              destination: DestinationProblem.notEmpty,
            ),
          ),
        ]),
      );
      expect(
        find.text('That folder is not empty. Choose an empty or new folder.'),
        findsOne,
      );
      expect(find.text(r'E:\Mine'), findsOne);
    });

    testWidgets('an undone move of the earlier data is said', (tester) async {
      await show(
        tester,
        _ScriptedStartup(<StartupState>[
          const StartupSetupNeeded(
            defaultRoot: 'D',
            defaultRootFound: false,
            legacyRoot: 'R',
            notice: MoveNotice.undone,
          ),
        ]),
      );
      expect(
        find.text(
          "Moving the earlier version's data did not finish. It is "
          'unchanged, and nothing you did was lost.',
        ),
        findsOne,
      );
    });

    test('every problem has its own words', () {
      for (final SetupProblemKind kind in SetupProblemKind.values) {
        expect(
          describeSetupProblem(SetupProblem(kind, 'p')),
          isNotEmpty,
          reason: '$kind',
        );
      }
      for (final DestinationProblem problem in DestinationProblem.values) {
        expect(
          describeSetupProblem(
            SetupProblem(
              SetupProblemKind.destinationRefused,
              'p',
              destination: problem,
            ),
          ),
          isNotEmpty,
        );
      }
    });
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

  group('changing the data location', () {
    const StartupReady first = StartupReady(
      root: r'C:\First',
      layout: AreaLayout.dataRoot,
    );
    late DataLocationHost host;
    late Completer<void> moving;
    late DateTime clock;
    late StorageActivity storage;
    late IdleDetector idle;

    setUp(() {
      clock = DateTime.utc(2026, 11, 28, 12);
      storage = StorageActivity();
      idle = IdleDetector(
        quiet: const Duration(seconds: 20),
        now: () => clock,
        storage: storage,
      );
    });

    /// Lets [d] pass on the idle detector's clock and the test's.
    Future<void> wait(WidgetTester tester, Duration d) async {
      clock = clock.add(d);
      await tester.pump(d);
    }

    /// Mounts the gate on [first]; the move waits for [moving].
    Future<_ScriptedStartup> mount(
      WidgetTester tester,
      StartupReady after,
    ) async {
      moving = Completer<void>();
      final _ScriptedStartup startup = _ScriptedStartup(<StartupState>[first])
        ..afterChange = after
        ..changeGate = moving.future;
      await tester.pumpWidget(
        StartupGate(
          startup: startup,
          idle: idle,
          appFor: (StartupReady ready, DataLocationHost h) {
            built.add(ready);
            host = h;
            return Directionality(
              textDirection: TextDirection.ltr,
              child: Text('The app on ${ready.root}'),
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      return startup;
    }

    Future<void> move(WidgetTester tester, String to) async {
      unawaited(host.change(to, areas: DataRootManager(const <DataArea>[])));
      await tester.pump();
      await tester.pump();
    }

    testWidgets('the app closes, progress shows, and the result is said '
        'before the app opens again on the new folder', (tester) async {
      final _ScriptedStartup startup = await mount(
        tester,
        const StartupReady(
          root: r'E:\Second',
          layout: AreaLayout.dataRoot,
          notice: MoveNotice.moved,
        ),
      );
      await move(tester, r'E:\Second');
      expect(find.text(r'The app on C:\First'), findsNothing);
      expect(find.text('Moving Plumo data'), findsOne);
      expect(find.text('Copying Plumo data (3 files so far).'), findsOne);
      expect(startup.changedTo, <String>[r'E:\Second']);

      moving.complete();
      await tester.pumpAndSettle();
      expect(find.text("Plumo's data was moved"), findsOne);
      expect(find.textContaining('previous folder was removed'), findsOne);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text(r'The app on E:\Second'), findsOne);
      expect(built.map((StartupReady r) => r.root), <String>[
        r'C:\First',
        r'E:\Second',
      ]);
    });

    testWidgets('a move that did not happen says why, then reopens the '
        'original', (tester) async {
      await mount(
        tester,
        const StartupReady(
          root: r'C:\First',
          layout: AreaLayout.dataRoot,
          problem: SetupProblem(SetupProblemKind.moveFailed, r'E:\Second'),
        ),
      );
      await move(tester, r'E:\Second');
      moving.complete();
      await tester.pumpAndSettle();
      expect(find.text("Plumo's data was not moved"), findsOne);
      expect(find.textContaining('where it was, unchanged'), findsOne);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text(r'The app on C:\First'), findsOne);
    });

    testWidgets('a cleanup that cannot finish yet is retried, waiting '
        'longer each time, until it does', (tester) async {
      final _ScriptedStartup startup = await mount(
        tester,
        const StartupReady(
          root: r'E:\Second',
          layout: AreaLayout.dataRoot,
          notice: MoveNotice.cleanupPending,
        ),
      );
      startup.cleanupAnswers.addAll(<CleanupAttempt>[
        CleanupAttempt.pending,
        CleanupAttempt.pending,
        CleanupAttempt.done,
      ]);
      await move(tester, r'E:\Second');
      moving.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('still in use by another program'), findsOne);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(host.cleanupPending.value, isTrue);

      await wait(tester, const Duration(seconds: 30));
      expect(startup.cleanups, 1);
      await wait(tester, const Duration(seconds: 59));
      expect(startup.cleanups, 1, reason: 'the second wait is longer');
      await wait(tester, const Duration(seconds: 1));
      expect(startup.cleanups, 2);
      await wait(tester, const Duration(minutes: 2));
      expect(startup.cleanups, 3);
      expect(host.cleanupPending.value, isFalse);
      expect(host.cleanupResult.value, CleanupAttempt.done);
      await tester.pump(const Duration(hours: 1));
      expect(startup.cleanups, 3, reason: 'finished: no more attempts');
    });

    testWidgets('cleanup waits while the user works or storage is busy', (
      tester,
    ) async {
      final _ScriptedStartup startup = await mount(
        tester,
        const StartupReady(
          root: r'E:\Second',
          layout: AreaLayout.dataRoot,
          notice: MoveNotice.cleanupPending,
        ),
      );
      startup.cleanupAnswers.add(CleanupAttempt.done);
      await move(tester, r'E:\Second');
      moving.complete();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      // Typing and clicking every few seconds: never idle.
      for (int i = 0; i < 10; i++) {
        await wait(tester, const Duration(seconds: 10));
        idle.noteInput();
      }
      expect(startup.cleanups, 0, reason: 'not while the user works');

      // Quiet now, but a save is in flight.
      final Completer<void> save = Completer<void>();
      unawaited(storage.track(() => save.future));
      await wait(tester, const Duration(minutes: 2));
      expect(startup.cleanups, 0, reason: 'not while storage is busy');

      save.complete();
      await tester.pump();
      await wait(tester, const Duration(seconds: 15));
      expect(startup.cleanups, 1, reason: 'idle: tried soon after');
    });

    testWidgets('a cleanup pending at start opens the app at once and is '
        'retried', (tester) async {
      final _ScriptedStartup startup = _ScriptedStartup(<StartupState>[
        const StartupReady(
          root: r'E:\Second',
          layout: AreaLayout.dataRoot,
          notice: MoveNotice.cleanupPending,
        ),
      ])..cleanupAnswers.add(CleanupAttempt.done);
      await tester.pumpWidget(
        StartupGate(
          startup: startup,
          idle: idle,
          appFor: (StartupReady ready, DataLocationHost _) {
            built.add(ready);
            return const Directionality(
              textDirection: TextDirection.ltr,
              child: Text('The app'),
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('The app'), findsOne);
      await wait(tester, const Duration(seconds: 30));
      expect(startup.cleanups, 1);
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

    late _ScriptedStartup startup;

    /// Mounts the gate on a verifying start; the check reads real files,
    /// so it runs in real time. A passed check completes the move, a
    /// failed one undoes it.
    Future<void> mount(
      WidgetTester tester,
      Future<AppStores> Function(String root, AreaLayout layout) stores,
    ) async {
      startup = _ScriptedStartup(
        <StartupState>[verifying()],
        afterVerification: (bool passed) => StartupReady(
          root: passed ? root.path : 'S',
          layout: AreaLayout.dataRoot,
          notice: passed ? null : MoveNotice.undone,
        ),
      );
      await tester.pumpWidget(
        StartupGate(
          startup: startup,
          appFor: (StartupReady ready, DataLocationHost _) {
            built.add(ready);
            return const Directionality(
              textDirection: TextDirection.ltr,
              child: Text('The app'),
            );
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
      expect(
        startup.verified,
        isEmpty,
        reason: 'nothing ends before the check',
      );
      await untilShown(tester, 'The app');
      expect(opened, hasLength(1));
      expect(opened.single.manager.prepared, isTrue, reason: 'all closed');
      expect(startup.verified, <bool>[true]);
      expect(built.single.root, root.path);
    });

    testWidgets('damaged moved data does not pass, and nothing is changed', (
      tester,
    ) async {
      Directory(p.join(root.path, 'vaults')).createSync();
      File(p.join(root.path, 'vaults', 'registry.json'))
          .writeAsStringSync('{"vers');
      await mount(tester, AppStores.readOnly);
      await untilShown(tester, 'Moving Plumo data was undone');
      expect(startup.verified, <bool>[false]);
      expect(built, isEmpty, reason: 'the user is told first');
      expect(
        File(p.join(root.path, 'vaults', 'registry.json')).readAsStringSync(),
        '{"vers',
      );
      await tester.tap(find.text('Continue'));
      await tester.pump();
      expect(built.single.root, 'S');
    });

    testWidgets('a check that cannot run does not pass', (tester) async {
      await mount(
        tester,
        (String r, AreaLayout l) async => throw StateError('x'),
      );
      await untilShown(tester, 'Moving Plumo data was undone');
      expect(startup.verified, <bool>[false]);
    });
  });
}
