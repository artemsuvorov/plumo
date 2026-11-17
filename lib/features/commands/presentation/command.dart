import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Something the user can do from the keyboard, the command palette, and
/// menus: one label, one icon, and one shortcut wherever it is offered.
///
/// A screen builds its commands from its current state, so [enabled]
/// and [run] always act on what is shown. Commands are plain values, not
/// a registry with plugins; the screen that owns the behavior owns them.
@immutable
final class Command {
  const Command({
    required this.id,
    required this.label,
    required this.run,
    this.icon,
    this.shortcuts = const <SingleActivator>[],
    this.enabled = true,
    this.inPalette = true,
  });

  /// Stable name, for tests and for telling commands apart.
  final String id;

  /// What it does, as menus and the palette say it.
  final String label;
  final IconData? icon;

  /// Keys that run it. The first one is the one shown.
  final List<SingleActivator> shortcuts;

  /// Whether it can run now. Disabled commands have no active shortcut
  /// and are left out of the palette.
  final bool enabled;

  /// Whether the palette offers it. Commands that only make sense as a
  /// key (cycling tabs backwards, Escape) stay out of the list.
  final bool inPalette;

  final VoidCallback run;

  /// The shortcut shown in menus and the palette, if any.
  SingleActivator? get shortcut => shortcuts.isEmpty ? null : shortcuts.first;

  /// [shortcut] as text, such as `Ctrl+Shift+N`; empty without one.
  String get shortcutText => shortcut == null ? '' : shortcutLabel(shortcut!);
}

/// The key bindings of the commands [current] returns: every shortcut of
/// every command. A key asks [current] again when pressed and runs the
/// command only if it is enabled then, so a binding never acts on state
/// older than the key press; the keys of a disabled command do nothing.
/// Two commands may not claim the same keys.
Map<ShortcutActivator, VoidCallback> shortcutBindings(
  List<Command> Function() current,
) {
  final Map<ShortcutActivator, VoidCallback> bindings =
      <ShortcutActivator, VoidCallback>{};
  final Map<String, String> owners = <String, String>{};
  for (final Command command in current()) {
    for (final SingleActivator keys in command.shortcuts) {
      final String text = shortcutLabel(keys);
      assert(
        !owners.containsKey(text),
        '$text belongs to both ${owners[text]} and ${command.id}',
      );
      owners[text] = command.id;
      final String id = command.id;
      bindings[keys] = () {
        for (final Command now in current()) {
          if (now.id == id) {
            if (now.enabled) {
              now.run();
            }
            return;
          }
        }
      };
    }
  }
  return bindings;
}

/// [keys] as people read them on Windows: `Ctrl+Shift+\`, `F2`.
String shortcutLabel(SingleActivator keys) => <String>[
  if (keys.control) 'Ctrl',
  if (keys.alt) 'Alt',
  if (keys.shift) 'Shift',
  if (keys.meta) 'Win',
  _keyName(keys.trigger),
].join('+');

String _keyName(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.pageDown) {
    return 'PgDn';
  }
  if (key == LogicalKeyboardKey.pageUp) {
    return 'PgUp';
  }
  if (key == LogicalKeyboardKey.escape) {
    return 'Esc';
  }
  final String label = key.keyLabel;
  return label.length == 1 ? label.toUpperCase() : label;
}

/// The palette's matches for [query]: every word of the query must start
/// a word of the label, or appear in it. Labels whose words start with
/// the query words come first; otherwise the order of [commands] is kept,
/// so related commands stay together.
List<Command> matchCommands(List<Command> commands, String query) {
  final List<String> words = _words(query);
  final List<Command> offered = <Command>[
    for (final Command c in commands)
      if (c.enabled && c.inPalette) c,
  ];
  if (words.isEmpty) {
    return offered;
  }
  final List<(int, int, Command)> scored = <(int, int, Command)>[];
  for (final (int index, Command command) in offered.indexed) {
    final String label = command.label.toLowerCase();
    final List<String> labelWords = _words(label);
    int score = 0;
    bool all = true;
    for (final String word in words) {
      if (labelWords.any((String w) => w.startsWith(word))) {
        score += 2;
      } else if (label.contains(word)) {
        score += 1;
      } else {
        all = false;
        break;
      }
    }
    if (all) {
      scored.add((score, index, command));
    }
  }
  scored.sort(
    ((int, int, Command) a, (int, int, Command) b) =>
        a.$1 != b.$1 ? b.$1.compareTo(a.$1) : a.$2.compareTo(b.$2),
  );
  return <Command>[for (final (_, _, Command c) in scored) c];
}

List<String> _words(String text) => text
    .toLowerCase()
    .split(RegExp(r'[\s\-_/]+'))
    .where((String w) => w.isNotEmpty)
    .toList();
