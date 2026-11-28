import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../features/data_root/application/data_root_startup.dart';

/// Where Plumo keeps its data, and the way to change it, for Settings
/// (ADR-016, section 7). Built by the composition root for a data root on
/// Windows; there is none on Android or while the earlier version's data
/// is used as it is.
final class DataLocation {
  const DataLocation({
    required this.path,
    required this.pickFolder,
    required this.check,
    required this.change,
    required this.cleanupPending,
    required this.cleanupResult,
  });

  /// The data folder in use.
  final String path;

  /// Lets the user choose a folder; null if they cancel.
  final Future<String?> Function() pickFolder;

  /// Checks a folder, reading only: null if the data can move there, or
  /// why not.
  final Future<SetupProblem?> Function(String folder) check;

  /// Moves the data there: the app closes, the data is moved and checked,
  /// and the app opens again.
  final Future<void> Function(String folder) change;

  /// Whether the previous data folder of a finished move is still to be
  /// removed.
  final ValueListenable<bool> cleanupPending;

  /// How removing the previous data folder ended, once it has.
  final ValueListenable<CleanupAttempt?> cleanupResult;
}

/// Makes the [DataLocation] available to Settings in either shell.
class DataLocationScope extends InheritedWidget {
  const DataLocationScope({
    super.key,
    required this.location,
    required super.child,
  });

  final DataLocation location;

  static DataLocation? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DataLocationScope>()?.location;

  @override
  bool updateShouldNotify(DataLocationScope oldWidget) =>
      location != oldWidget.location;
}
