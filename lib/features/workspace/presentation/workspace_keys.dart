import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The workspace's keyboard map (Windows), in one place, so commands and
/// the hints in menus cannot disagree. docs/17 lists the same map.
abstract final class WorkspaceKeys {
  static const SingleActivator newNote = SingleActivator(
    LogicalKeyboardKey.keyN,
    control: true,
  );
  static const SingleActivator newFolder = SingleActivator(
    LogicalKeyboardKey.keyN,
    control: true,
    shift: true,
  );
  static const SingleActivator rename = SingleActivator(LogicalKeyboardKey.f2);
  static const SingleActivator save = SingleActivator(
    LogicalKeyboardKey.keyS,
    control: true,
  );
  static const SingleActivator findInNote = SingleActivator(
    LogicalKeyboardKey.keyF,
    control: true,
  );
  static const SingleActivator toggleReading = SingleActivator(
    LogicalKeyboardKey.keyE,
    control: true,
  );
  static const SingleActivator closeTab = SingleActivator(
    LogicalKeyboardKey.keyW,
    control: true,
  );
  static const List<SingleActivator> nextTab = <SingleActivator>[
    SingleActivator(LogicalKeyboardKey.tab, control: true),
    SingleActivator(LogicalKeyboardKey.pageDown, control: true),
  ];
  static const List<SingleActivator> previousTab = <SingleActivator>[
    SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true),
    SingleActivator(LogicalKeyboardKey.pageUp, control: true),
  ];
  static const SingleActivator reopenTab = SingleActivator(
    LogicalKeyboardKey.keyT,
    control: true,
    shift: true,
  );
  static const SingleActivator splitRight = SingleActivator(
    LogicalKeyboardKey.backslash,
    control: true,
  );
  static const SingleActivator splitDown = SingleActivator(
    LogicalKeyboardKey.backslash,
    control: true,
    shift: true,
  );
  static const SingleActivator toggleSidebar = SingleActivator(
    LogicalKeyboardKey.keyB,
    control: true,
  );
  static const SingleActivator toggleBacklinks = SingleActivator(
    LogicalKeyboardKey.keyB,
    control: true,
    shift: true,
  );
  static const SingleActivator settings = SingleActivator(
    LogicalKeyboardKey.comma,
    control: true,
  );
  static const List<SingleActivator> quickOpen = <SingleActivator>[
    SingleActivator(LogicalKeyboardKey.keyO, control: true),
    SingleActivator(LogicalKeyboardKey.keyP, control: true),
  ];
  static const SingleActivator search = SingleActivator(
    LogicalKeyboardKey.keyF,
    control: true,
    shift: true,
  );
  static const SingleActivator commandPalette = SingleActivator(
    LogicalKeyboardKey.keyP,
    control: true,
    shift: true,
  );
  static const SingleActivator leave = SingleActivator(
    LogicalKeyboardKey.escape,
  );
}
