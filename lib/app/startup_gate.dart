import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../design/design.dart';
import '../features/data_root/application/data_root_manager.dart';
import '../features/data_root/application/data_root_startup.dart';
import '../features/data_root/application/destination_check.dart';
import '../features/data_root/domain/data_area.dart';
import '../features/data_root/domain/data_root_records.dart';
import '../features/data_root/application/cleanup_retrier.dart';
import '../core/storage_activity.dart';
import 'app_stores.dart';
import 'idle_detector.dart';

/// Runs the startup protocol before anything else, then shows the app for
/// a ready root, the read-only check for a moved root, or a full screen
/// that says what is wrong and offers only what is safe (ADR-016, sections
/// 5 and 7). No store exists until [startup] says so.
class StartupGate extends StatefulWidget {
  const StartupGate({
    super.key,
    required this.startup,
    required this.appFor,
    this.readOnlyStores = AppStores.readOnly,
    this.pickFolder,
    this.idle,
  });

  /// When Plumo is idle enough for background cleanup; by default, no
  /// input for 20 seconds and no storage work in flight.
  final IdleDetector? idle;

  final AppStartup startup;

  /// Lets the user choose a folder, or null where there is no picker;
  /// setup then offers only what needs none.
  final Future<String?> Function()? pickFolder;

  /// The app over a root startup found ready: stores are built here.
  /// [host] lets the app change where its data is.
  final Widget Function(StartupReady ready, DataLocationHost host) appFor;

  /// The stores of a root in its verification phase, all closed.
  final Future<AppStores> Function(String root, AreaLayout layout)
  readOnlyStores;

  @override
  State<StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<StartupGate> {
  StartupState? _state;
  bool _working = true;
  Widget? _app;

  /// While the data moves, its progress; the app is gone meanwhile.
  ValueNotifier<MoveProgress>? _moving;

  /// Whether the state shown comes from a move the user just made, whose
  /// result is said before the app opens again.
  bool _afterMove = false;

  final ValueNotifier<bool> _cleanupPending = ValueNotifier<bool>(false);
  final ValueNotifier<CleanupAttempt?> _cleanupResult =
      ValueNotifier<CleanupAttempt?>(null);
  CleanupRetrier? _retrier;
  late final DataLocationHost _host = DataLocationHost._(this);
  late final IdleDetector _idle = widget.idle ?? IdleDetector();

  @override
  void initState() {
    super.initState();
    _idle.attach();
    unawaited(_do(widget.startup.run));
  }

  @override
  void dispose() {
    _idle.detach();
    _retrier?.stop();
    _moving?.dispose();
    _cleanupPending.dispose();
    _cleanupResult.dispose();
    super.dispose();
  }

  Future<void> _do(Future<StartupState> Function() step) async {
    setState(() => _working = true);
    final StartupState state = await step();
    if (mounted) {
      _show(state);
    }
  }

  void _show(StartupState state) {
    setState(() {
      _state = state;
      _working = false;
      if (state is StartupReady) {
        _watchCleanup(state);
        if (!_saysResult(state)) {
          _afterMove = false;
          _app = widget.appFor(state, _host);
        }
      }
    });
  }

  /// Whether [ready] ends a move with something the user should read
  /// before the app opens: always an undone move or one that did not
  /// happen, and the result of a move the user just made.
  bool _saysResult(StartupReady ready) =>
      ready.notice == MoveNotice.undone ||
      ready.problem != null ||
      (_afterMove && ready.notice != null);

  /// Keeps removing the previous data folder of a finished move while
  /// Plumo runs, if it could not be removed yet.
  void _watchCleanup(StartupReady ready) {
    switch (ready.notice) {
      case MoveNotice.cleanupPending:
        _cleanupPending.value = true;
        _retrier?.stop();
        _retrier = CleanupRetrier(
          attempt: widget.startup.retryCleanup,
          // Only while Plumo is idle: never during editing, saves, other
          // storage work, or a move.
          isBusy: () => _moving != null || !_idle.isIdle,
          onFinished: (CleanupAttempt result) {
            _cleanupPending.value = false;
            _cleanupResult.value = result;
          },
        )..start();
      case MoveNotice.oldFolderLeft:
        _cleanupResult.value = CleanupAttempt.oldFolderLeft;
      default:
        break;
    }
  }

  Future<void> _changeLocation(
    String folder, {
    required DataRootManager areas,
    required List<String> vaultFolders,
  }) async {
    _retrier?.stop();
    final ValueNotifier<MoveProgress> progress = ValueNotifier<MoveProgress>(
      const MoveProgress(MovePhase.preparing),
    );
    setState(() {
      _app = null;
      _moving = progress;
      _afterMove = true;
    });
    // The app and everything it holds open is gone before its stores are
    // closed for the move.
    await WidgetsBinding.instance.endOfFrame;
    // Saves the closing app started finish first; the stores' own gates
    // then wait for their writes in flight as they close.
    await StorageActivity.instance.untilIdle().timeout(
      const Duration(seconds: 30),
      onTimeout: () {},
    );
    final StartupState state = await widget.startup.changeLocation(
      folder,
      areas: areas,
      vaultFolders: vaultFolders,
      onProgress: (MoveProgress p) => progress.value = p,
    );
    if (!mounted) {
      return;
    }
    setState(() => _moving = null);
    progress.dispose();
    _show(state);
  }

  /// Asks for a folder, then runs [step] with it; nothing if the user
  /// cancels.
  Future<void> _withFolder(
    Future<StartupState> Function(String folder) step,
  ) async {
    final String? folder = await widget.pickFolder?.call();
    if (folder != null && mounted) {
      await _do(() => step(folder));
    }
  }

  @override
  Widget build(BuildContext context) {
    final Widget? app = _app;
    if (app != null) {
      return app;
    }
    final ValueNotifier<MoveProgress>? moving = _moving;
    final PlumoDensity density = PlumoDensity.forPlatform(
      defaultTargetPlatform,
    );
    final StartupState? state = _state;
    return MaterialApp(
      title: 'Plumo',
      theme: buildPlumoTheme(PlumoColors.light, density: density),
      darkTheme: buildPlumoTheme(PlumoColors.dark, density: density),
      home: switch (state) {
        _ when moving != null => MovingScreen(progress: moving),
        null => const _Waiting(),
        StartupVerifying() => VerificationScreen(
          key: ObjectKey(state),
          state: state,
          readOnlyStores: (String root) =>
              widget.readOnlyStores(root, state.layout),
          onChecked: (bool passed) {
            _afterMove = true;
            unawaited(
              _do(() => widget.startup.finishVerification(passed: passed)),
            );
          },
        ),
        StartupReady() => MoveResultScreen(
          state: state,
          onContinue: () => setState(() {
            _afterMove = false;
            _app = widget.appFor(state, _host);
          }),
        ),
        StartupSetupNeeded() => SetupScreen(
          state: state,
          working: _working,
          canPick: widget.pickFolder != null,
          onUseFound: () =>
              _do(() => widget.startup.useExistingRoot(state.defaultRoot)),
          onBrowse: () => _withFolder(widget.startup.useExistingRoot),
          onMoveLegacy: () => _do(widget.startup.moveLegacyData),
          onKeepLegacy: () => _do(widget.startup.useLegacyForNow),
          onSetUpDefault: () => _do(widget.startup.setUpNewRoot),
          onSetUpElsewhere: () => _withFolder(widget.startup.setUpNewRoot),
        ),
        _ => StartupScreen(
          state: state,
          working: _working,
          onTryAgain: () => _do(widget.startup.run),
        ),
      },
    );
  }
}

class _Waiting extends StatelessWidget {
  const _Waiting();

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: CircularProgressIndicator()));
}

/// What a startup state tells the user, in plain terms: no folder
/// structure, subsystem names, or sync terms (ADR-016, section 7).
({String title, String body, String? path}) describeStartup(
  StartupState state,
) => switch (state) {
  StartupAlreadyRunning() => (
    title: 'Plumo is already running',
    body: 'Close the other Plumo window, then try again.',
    path: null,
  ),
  StartupFoldersUnavailable(:final String reason) => (
    title: 'Plumo cannot find its place on this computer',
    body: 'Windows did not provide the folder for app data ($reason).',
    path: null,
  ),
  StartupBootstrapInaccessible(:final String path, :final String reason) => (
    title: 'Plumo cannot use its settings folder',
    body: 'The folder cannot be used ($reason).',
    path: path,
  ),
  StartupBootstrapUnreadable() => (
    title: 'Plumo cannot read where its data is',
    body:
        "The record of Plumo's data folder is damaged. It has been left as "
        'it is.',
    path: null,
  ),
  StartupNeedsNewerPlumo() => (
    title: 'This data needs a newer Plumo',
    body:
        'It was saved by a newer version of Plumo. Update Plumo, then try '
        'again.',
    path: null,
  ),
  StartupRootUnavailable(:final String root) => (
    title: "Plumo's data folder is not available",
    body:
        'The drive or folder is not there. Connect the drive, or wait '
        'until the folder is back, then try again.',
    path: root,
  ),
  StartupRootInaccessible(:final String root, :final String reason) => (
    title: 'Plumo cannot write to its data folder',
    body: 'The folder is there but cannot be written ($reason).',
    path: root,
  ),
  StartupNotADataRoot(:final String root) => (
    title: "This is not Plumo's data folder",
    body: 'The folder does not hold Plumo data. Nothing in it was changed.',
    path: root,
  ),
  StartupWrongRoot(:final String root) => (
    title: 'This is a different Plumo data folder',
    body:
        'The folder holds Plumo data, but not the data folder this Plumo '
        'uses. Nothing in it was changed.',
    path: root,
  ),
  StartupRootRetired(:final String root) => (
    title: 'This data folder was replaced',
    body:
        "Plumo's data moved to another folder, and this one is no longer "
        'used.',
    path: root,
  ),
  StartupRootBusy(:final String root) => (
    title: 'Plumo is already running with this data folder',
    body: 'Close the other Plumo, then try again.',
    path: root,
  ),
  StartupRootMidMove(:final String root) => (
    title: 'This data folder is in the middle of a move',
    body:
        'Another Plumo started moving it and has not finished. It is not '
        'opened until the move is finished.',
    path: root,
  ),
  StartupMigrationRecovery(:final RootMove move) => (
    title: 'Plumo is finishing moving its data',
    body:
        'Moving Plumo data did not finish, and Plumo cannot put its data '
        'back in place yet. Nothing has been opened. If another program '
        'is using these folders, close it, then try again.',
    path: move.source.path,
  ),
  StartupReady() ||
  StartupVerifying() ||
  StartupSetupNeeded() => (title: 'Plumo', body: '', path: null),
};

/// A startup state that stops Plumo before its data opens.
class StartupScreen extends StatelessWidget {
  const StartupScreen({
    super.key,
    required this.state,
    required this.onTryAgain,
    this.working = false,
  });

  final StartupState state;
  final VoidCallback onTryAgain;
  final bool working;

  @override
  Widget build(BuildContext context) {
    final ({String title, String body, String? path}) text = describeStartup(
      state,
    );
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(Space.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Semantics(
                  header: true,
                  child: Text(text.title, style: theme.textTheme.headlineSmall),
                ),
                const SizedBox(height: Space.m),
                Text(text.body),
                if (text.path != null) ...<Widget>[
                  const SizedBox(height: Space.s),
                  SelectableText(text.path!),
                ],
                const SizedBox(height: Space.l),
                Row(
                  children: <Widget>[
                    FilledButton(
                      onPressed: working ? null : onTryAgain,
                      child: const Text('Try again'),
                    ),
                    if (working) ...<Widget>[
                      const SizedBox(width: Space.m),
                      const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The read-only verification phase (ADR-016, section 7, step 4; owner,
/// 2026-11-28): a full screen that opens no editor. Its stores are built
/// closed, so no write can happen whatever this screen does, and every
/// area validates the moved data. Finishing or undoing the move after
/// the check is the move's own step (slice 7).
class VerificationScreen extends StatefulWidget {
  const VerificationScreen({
    super.key,
    required this.state,
    required this.readOnlyStores,
    this.onChecked,
  });

  final StartupVerifying state;
  final Future<AppStores> Function(String root) readOnlyStores;

  /// Told once whether every area passed, to complete the move or roll
  /// it back. A check that could not run did not pass.
  final void Function(bool passed)? onChecked;

  @override
  State<VerificationScreen> createState() => _VerificationScreenState();
}

class _VerificationScreenState extends State<VerificationScreen> {
  RootValidation? _result;
  Object? _failure;

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  Future<void> _check() async {
    try {
      final AppStores stores = await widget.readOnlyStores(widget.state.root);
      final RootValidation result = await stores.manager.validate(
        widget.state.root,
      );
      if (mounted) {
        setState(() => _result = result);
        widget.onChecked?.call(result.allowsSwitch);
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _failure = error);
        widget.onChecked?.call(false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final RootValidation? result = _result;
    final bool moved = widget.state.move != null;
    final String data = moved ? 'The moved data' : 'The data in this folder';
    final String after = moved
        ? 'Plumo is moving back to its data as it was.'
        : 'Plumo does not use it, and nothing was changed.';
    final String body = switch ((result, _failure)) {
      (null, null) =>
        moved
            ? 'Plumo is checking its moved data. Nothing is changed '
                  'while it checks.'
            : 'Plumo is checking the data in this folder before using it. '
                  'Nothing is changed while it checks.',
      (_, final Object _) => '$data could not be checked. $after',
      (final RootValidation r, _) when r.allowsSwitch =>
        '$data passed every check.',
      _ => '$data did not pass every check. $after',
    };
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(Space.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Semantics(
                  header: true,
                  child: Text(
                    widget.state.move != null
                        ? 'Checking moved data'
                        : 'Checking the data folder',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
                const SizedBox(height: Space.m),
                Semantics(liveRegion: true, child: Text(body)),
                if (result == null && _failure == null) ...<Widget>[
                  const SizedBox(height: Space.l),
                  const LinearProgressIndicator(),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// What the app over a ready root may ask of the gate about where its data
/// is: check a folder, move there, and how removing the previous folder
/// is going.
final class DataLocationHost {
  DataLocationHost._(this._gate);

  final _StartupGateState _gate;

  /// Checks [folder], reading only: null if the data can move there.
  Future<SetupProblem?> check(
    String folder, {
    List<String> vaultFolders = const <String>[],
  }) =>
      _gate.widget.startup.checkNewLocation(folder, vaultFolders: vaultFolders);

  /// Closes the app, moves its data to [folder] over the running stores'
  /// [areas], checks it read-only, and opens the app again, on the new
  /// folder or, if the move did not happen, on the original.
  Future<void> change(
    String folder, {
    required DataRootManager areas,
    List<String> vaultFolders = const <String>[],
  }) => _gate._changeLocation(folder, areas: areas, vaultFolders: vaultFolders);

  ValueListenable<bool> get cleanupPending => _gate._cleanupPending;

  ValueListenable<CleanupAttempt?> get cleanupResult => _gate._cleanupResult;
}

/// What a move's progress tells the user: what Plumo is doing, never how
/// its data is laid out.
String describeMoveProgress(MoveProgress progress) => switch (progress.phase) {
  MovePhase.preparing => 'Closing your notes and getting ready.',
  MovePhase.copying when progress.filesCopied > 0 =>
    'Copying Plumo data (${progress.filesCopied} '
        '${progress.filesCopied == 1 ? 'file' : 'files'} so far).',
  MovePhase.copying => 'Copying Plumo data.',
  MovePhase.checking => 'Checking the copy.',
  MovePhase.switching => 'Switching to the new folder.',
};

/// While Plumo moves its data: nothing else is open.
class MovingScreen extends StatelessWidget {
  const MovingScreen({super.key, required this.progress});

  final ValueListenable<MoveProgress> progress;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(Space.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Semantics(
                header: true,
                child: Text(
                  'Moving Plumo data',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              const SizedBox(height: Space.m),
              ValueListenableBuilder<MoveProgress>(
                valueListenable: progress,
                builder: (BuildContext context, MoveProgress value, _) =>
                    Semantics(
                      liveRegion: true,
                      child: Text(describeMoveProgress(value)),
                    ),
              ),
              const SizedBox(height: Space.l),
              const LinearProgressIndicator(),
              const SizedBox(height: Space.l),
              const Text(
                'Your data stays where it was until the copy is checked. '
                'If Plumo is closed meanwhile, it finishes or undoes the '
                'move the next time it starts.',
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// What the end of a move tells the user before the app opens again.
({String title, String body}) describeMoveResult(StartupReady ready) =>
    switch ((ready.notice, ready.problem)) {
      (MoveNotice.undone, _) => (
        title: 'Moving Plumo data was undone',
        body:
            'Plumo keeps using its data where it was, unchanged. Nothing you '
            'did was lost.',
      ),
      (_, final SetupProblem problem) => (
        title: "Plumo's data was not moved",
        body:
            '${describeSetupProblem(problem)} Plumo keeps using its data '
            'where it was, unchanged.',
      ),
      (MoveNotice.cleanupPending, _) => (
        title: "Plumo's data was moved",
        body:
            'Plumo now keeps its data in the new folder. The previous '
            'folder is still in use by another program; Plumo removes it '
            'as soon as it can.',
      ),
      (MoveNotice.oldFolderLeft, _) => (
        title: "Plumo's data was moved",
        body:
            'Plumo now keeps its data in the new folder. The previous '
            'folder was left as it is, because it no longer looked like '
            'the folder Plumo moved from.',
      ),
      _ => (
        title: "Plumo's data was moved",
        body:
            'Plumo now keeps its data in the new folder, and the previous '
            'folder was removed.',
      ),
    };

/// The end of a move, said before the app opens again.
class MoveResultScreen extends StatelessWidget {
  const MoveResultScreen({
    super.key,
    required this.state,
    required this.onContinue,
  });

  final StartupReady state;
  final VoidCallback onContinue;

  @override
  Widget build(BuildContext context) {
    final ({String title, String body}) text = describeMoveResult(state);
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(Space.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Semantics(
                  header: true,
                  child: Text(
                    text.title,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
                const SizedBox(height: Space.m),
                Text(text.body),
                if (state.problem != null) ...<Widget>[
                  const SizedBox(height: Space.s),
                  SelectableText(state.problem!.path),
                ],
                const SizedBox(height: Space.l),
                FilledButton(
                  onPressed: onContinue,
                  child: const Text('Continue'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// What a setup problem tells the user, in plain terms.
String describeSetupProblem(SetupProblem problem) => switch (problem.kind) {
  SetupProblemKind.unavailable =>
    'That folder is not there, or its drive is not connected.',
  SetupProblemKind.notAFolder => 'That is not a folder.',
  SetupProblemKind.notADataRoot => 'That folder does not hold Plumo data.',
  SetupProblemKind.retired =>
    "That folder was replaced when Plumo's data moved, and is no longer "
        'used.',
  SetupProblemKind.midMove =>
    'That folder is in the middle of a move and cannot be used now.',
  SetupProblemKind.busy => 'Another Plumo is using that folder.',
  SetupProblemKind.inaccessible => 'That folder cannot be written.',
  SetupProblemKind.newerPlumo =>
    "That folder's data is from a newer Plumo. Update Plumo first.",
  SetupProblemKind.notLocal =>
    'Plumo keeps its data on a drive of this computer, not on a network '
        'share.',
  SetupProblemKind.reservedFolder => "That is one of Plumo's own folders.",
  SetupProblemKind.failedChecks =>
    'The data in that folder did not pass the checks. Nothing in it was '
        'changed.',
  SetupProblemKind.moveFailed =>
    "Moving the earlier version's data did not succeed. It is unchanged; "
        'you can try again, or keep using it as it is for now.',
  SetupProblemKind.destinationRefused => switch (problem.destination) {
    DestinationProblem.notEmpty ||
    DestinationProblem.sourceFolder ||
    DestinationProblem.vaultFolder =>
      'That folder is not empty. Choose an empty or new folder.',
    DestinationProblem.networkShare ||
    DestinationProblem.notALocalDrive ||
    DestinationProblem.notALocalPath =>
      'Plumo keeps its data on a drive of this computer, not on a network '
          'share.',
    DestinationProblem.driveMissing || DestinationProblem.parentMissing =>
      'That folder is not there, or its drive is not connected.',
    DestinationProblem.notAFolder ||
    DestinationProblem.isALink => 'That is not a folder.',
    DestinationProblem.programFolder ||
    DestinationProblem.bootstrapFolder => "That is one of Plumo's own folders.",
    DestinationProblem.pathTooLong =>
      "That folder's path is too long. Choose one closer to the top of "
          'the drive.',
    DestinationProblem.notEnoughSpace =>
      'That drive does not have enough free space.',
    DestinationProblem.notWritable || null => 'That folder cannot be written.',
  },
};

/// Setup without a bootstrap (ADR-016, section 5; doc 09): what was
/// found, and only explicit choices. Using an existing folder comes first
/// and is the main action when one was found; a new data folder is never
/// set up over one that is there.
class SetupScreen extends StatelessWidget {
  const SetupScreen({
    super.key,
    required this.state,
    required this.canPick,
    required this.onUseFound,
    required this.onBrowse,
    required this.onMoveLegacy,
    required this.onKeepLegacy,
    required this.onSetUpDefault,
    required this.onSetUpElsewhere,
    this.working = false,
  });

  final StartupSetupNeeded state;

  /// Whether a folder picker is there for Browse and Elsewhere.
  final bool canPick;
  final VoidCallback onUseFound;
  final VoidCallback onBrowse;
  final VoidCallback onMoveLegacy;
  final VoidCallback onKeepLegacy;
  final VoidCallback onSetUpDefault;
  final VoidCallback onSetUpElsewhere;
  final bool working;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool found = state.defaultRootFound;
    final bool legacy = state.legacyRoot != null;
    VoidCallback? action(VoidCallback callback) => working ? null : callback;

    // The first offered choice is the main one.
    final List<(String, VoidCallback)> choices = <(String, VoidCallback)>[
      if (found) ('Use the data folder found', onUseFound),
      if (legacy) ('Move data from the earlier version', onMoveLegacy),
      if (canPick) ('Browse for an existing data folder', onBrowse),
      if (!found) ('Set up a new data folder', onSetUpDefault),
      if (!found && canPick)
        ('Set up a new data folder elsewhere', onSetUpElsewhere),
    ];
    final SetupProblem? problem = state.problem;
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.all(Space.xl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Semantics(
                    header: true,
                    child: Text(
                      'Set up Plumo',
                      style: theme.textTheme.headlineSmall,
                    ),
                  ),
                  const SizedBox(height: Space.m),
                  const Text(
                    'Plumo keeps its settings and app data in a data folder '
                    'on this computer. Your notes stay in their own folders.',
                  ),
                  if (found) ...<Widget>[
                    const SizedBox(height: Space.m),
                    const Text('A Plumo data folder was found:'),
                    SelectableText(state.defaultRoot),
                  ],
                  if (legacy) ...<Widget>[
                    const SizedBox(height: Space.m),
                    const Text(
                      'Data from an earlier version of Plumo was found. '
                      'Moving it keeps your vaults and settings.',
                    ),
                  ],
                  if (state.notice == MoveNotice.undone) ...<Widget>[
                    const SizedBox(height: Space.m),
                    const Text(
                      "Moving the earlier version's data did not finish. It "
                      'is unchanged, and nothing you did was lost.',
                    ),
                  ],
                  if (problem != null) ...<Widget>[
                    const SizedBox(height: Space.m),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        describeSetupProblem(problem),
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                    SelectableText(problem.path),
                  ],
                  const SizedBox(height: Space.l),
                  for (int i = 0; i < choices.length; i++) ...<Widget>[
                    if (i == 0)
                      FilledButton(
                        onPressed: action(choices[i].$2),
                        child: Text(choices[i].$1),
                      )
                    else
                      OutlinedButton(
                        onPressed: action(choices[i].$2),
                        child: Text(choices[i].$1),
                      ),
                    const SizedBox(height: Space.s),
                  ],
                  if (legacy)
                    TextButton(
                      onPressed: action(onKeepLegacy),
                      child: const Text(
                        'Keep using the earlier data as it is for now',
                      ),
                    ),
                  if (working) const LinearProgressIndicator(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
