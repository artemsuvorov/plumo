import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/design.dart';

/// The bar of Find in note: a field, where the current match stands, and
/// buttons for the previous and next match and for closing.
///
/// Keys in the field: Enter or F3 go to the next match, Shift+Enter or
/// Shift+F3 to the previous one, Escape closes the bar. There is no
/// Replace (not part of M4).
class FindBar extends StatelessWidget {
  const FindBar({
    super.key,
    required this.query,
    required this.focusNode,
    required this.status,
    required this.canMove,
    required this.onChanged,
    required this.onNext,
    required this.onPrevious,
    required this.onClose,
  });

  final TextEditingController query;
  final FocusNode focusNode;

  /// Such as "3 of 7" or "No matches"; empty while nothing is typed.
  final String status;

  /// Whether there is a match to move to.
  final bool canMove;
  final ValueChanged<String> onChanged;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final VoidCallback onClose;

  /// Runs [action] and keeps the keyboard in the field, so that a click
  /// on a button does not leave the next keys typed nowhere.
  VoidCallback _thenField(VoidCallback action) => () {
    action();
    focusNode.requestFocus();
  };

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    final PlumoTypography type = PlumoTypography.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.chrome,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.s,
          vertical: Space.xs,
        ),
        child: CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.enter, shift: true):
                onPrevious,
            const SingleActivator(LogicalKeyboardKey.f3): onNext,
            const SingleActivator(LogicalKeyboardKey.f3, shift: true):
                onPrevious,
            const SingleActivator(LogicalKeyboardKey.escape): onClose,
          },
          child: Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: query,
                  focusNode: focusNode,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  decoration: const InputDecoration(
                    hintText: 'Find in note',
                    prefixIcon: Icon(PlumoIcons.search),
                  ),
                  onChanged: onChanged,
                  onSubmitted: (_) {
                    onNext();
                    focusNode.requestFocus();
                  },
                ),
              ),
              const SizedBox(width: Space.s),
              Semantics(
                liveRegion: true,
                child: Text(
                  status,
                  style: type.small.copyWith(color: colors.textMuted),
                ),
              ),
              IconButton(
                tooltip: 'Previous match (Shift+Enter)',
                onPressed: canMove ? _thenField(onPrevious) : null,
                icon: const Icon(PlumoIcons.findPrevious),
              ),
              IconButton(
                tooltip: 'Next match (Enter)',
                onPressed: canMove ? _thenField(onNext) : null,
                icon: const Icon(PlumoIcons.findNext),
              ),
              IconButton(
                tooltip: 'Close find',
                onPressed: onClose,
                icon: const Icon(PlumoIcons.close),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
