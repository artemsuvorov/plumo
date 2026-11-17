import 'package:flutter/widgets.dart';

import '../../../design/design.dart';
import 'command.dart';

/// Opens the command palette, a quick pick of [commands] with their
/// shortcuts, and returns the command the user chose, or null. The caller
/// runs it once the palette is gone, so focus is back where the command
/// expects it.
Future<Command?> showCommandPalette(
  BuildContext context, {
  required List<Command> commands,
}) => showQuickPick<Command>(
  context,
  hint: 'Type a command',
  nothingFound: 'No matching command',
  search: (String query) => <QuickPickItem<Command>>[
    for (final Command command in matchCommands(commands, query))
      QuickPickItem<Command>(
        value: command,
        label: command.label,
        icon: command.icon,
        detail: command.shortcutText,
      ),
  ],
);
