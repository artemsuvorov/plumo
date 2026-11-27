import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../design/design.dart';
import '../features/data_root/application/data_root_manager.dart';
import '../features/data_root/application/data_root_startup.dart';
import '../features/data_root/domain/data_area.dart';
import '../features/data_root/domain/data_root_records.dart';
import 'app_stores.dart';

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
  });

  final AppStartup startup;

  /// The app over a root startup found ready: stores are built here.
  final Widget Function(StartupReady ready) appFor;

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

  @override
  void initState() {
    super.initState();
    unawaited(_do(widget.startup.run));
  }

  Future<void> _do(Future<StartupState> Function() step) async {
    setState(() => _working = true);
    final StartupState state = await step();
    if (!mounted) {
      return;
    }
    setState(() {
      _state = state;
      _working = false;
      if (state is StartupReady && state.notice != MoveNotice.undone) {
        _app = widget.appFor(state);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final Widget? app = _app;
    if (app != null) {
      return app;
    }
    final PlumoDensity density = PlumoDensity.forPlatform(
      defaultTargetPlatform,
    );
    final StartupState? state = _state;
    return MaterialApp(
      title: 'Plumo',
      theme: buildPlumoTheme(PlumoColors.light, density: density),
      darkTheme: buildPlumoTheme(PlumoColors.dark, density: density),
      home: switch (state) {
        null => const _Waiting(),
        StartupVerifying() => VerificationScreen(
          state: state,
          readOnlyStores: (String root) =>
              widget.readOnlyStores(root, state.layout),
          onChecked: (bool passed) =>
              _do(() => widget.startup.finishVerification(passed: passed)),
        ),
        StartupReady(notice: MoveNotice.undone) => MoveUndoneScreen(
          onContinue: () => setState(() => _app = widget.appFor(state)),
        ),
        _ => StartupScreen(
          state: state,
          working: _working,
          onTryAgain: () => _do(widget.startup.run),
          onSetUp: () => _do(widget.startup.setUpDefaultRoot),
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
  StartupSetupNeeded(:final String defaultRoot, defaultRootFound: false) => (
    title: 'Set up Plumo',
    body:
        'Plumo keeps its settings and app data in a data folder on this '
        'computer. Your notes stay in their own folders.',
    path: defaultRoot,
  ),
  StartupSetupNeeded(:final String defaultRoot) => (
    title: 'A Plumo data folder was found',
    body:
        'Plumo found an existing data folder. It is not used before '
        'Plumo has checked it, which a later version of this screen offers. '
        'Nothing in it has been changed.',
    path: defaultRoot,
  ),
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
  StartupVerifying() => (title: 'Plumo', body: '', path: null),
};

/// A startup state that stops Plumo before its data opens.
class StartupScreen extends StatelessWidget {
  const StartupScreen({
    super.key,
    required this.state,
    required this.onTryAgain,
    required this.onSetUp,
    this.working = false,
  });

  final StartupState state;
  final VoidCallback onTryAgain;
  final VoidCallback onSetUp;
  final bool working;

  @override
  Widget build(BuildContext context) {
    final ({String title, String body, String? path}) text = describeStartup(
      state,
    );
    final bool setUp =
        state is StartupSetupNeeded &&
        !(state as StartupSetupNeeded).defaultRootFound;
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
                    if (setUp)
                      FilledButton(
                        onPressed: working ? null : onSetUp,
                        child: const Text('Set up a new data folder'),
                      )
                    else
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
    final String body = switch ((result, _failure)) {
      (null, null) =>
        'Plumo is checking its moved data. Nothing is changed '
            'while it checks.',
      (_, final Object _) =>
        'The moved data could not be checked. Plumo is moving back to its '
            'data as it was.',
      (final RootValidation r, _) when r.allowsSwitch =>
        'The moved data passed every check.',
      _ =>
        'The moved data did not pass every check. Plumo is moving back to '
            'its data as it was.',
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
                    'Checking moved data',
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

/// After a move was undone: the data is where it was, unchanged, and the
/// user says when to go on (ADR-016, section 7: "the move was undone").
class MoveUndoneScreen extends StatelessWidget {
  const MoveUndoneScreen({super.key, required this.onContinue});

  final VoidCallback onContinue;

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
                  'Moving Plumo data was undone',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              const SizedBox(height: Space.m),
              const Text(
                'Plumo keeps using its data where it was, unchanged. '
                'Nothing you did was lost.',
              ),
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
