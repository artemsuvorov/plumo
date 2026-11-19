import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'plumo_metrics.dart';

/// Checks and applies a name. Completes with a message to show when the
/// name is refused, or null when it was applied.
typedef NameSubmitter = Future<String?> Function(String name);

/// A name edited in place, where the name is shown, instead of in a dialog.
///
/// It takes focus with the text selected. Enter or leaving the field
/// applies the name; Escape, or leaving the name unchanged (or empty when
/// it started empty), gives up. Switching to another window is not leaving
/// the field: editing goes on when the window is back. A
/// refused name stays in the field with the reason under it, so the user
/// can correct it without starting over.
class InlineNameField extends StatefulWidget {
  const InlineNameField({
    super.key,
    required this.initialValue,
    required this.onSubmit,
    required this.onDone,
    this.hintText,
    this.style,
    this.semanticLabel = 'Name',
  });

  final String initialValue;
  final NameSubmitter onSubmit;

  /// Called once editing is over, whether the name was applied or not.
  final VoidCallback onDone;
  final String? hintText;
  final TextStyle? style;
  final String semanticLabel;

  @override
  State<InlineNameField> createState() => _InlineNameFieldState();
}

class _InlineNameFieldState extends State<InlineNameField> {
  late final TextEditingController _text =
      TextEditingController(text: widget.initialValue)
        ..selection = TextSelection(
          baseOffset: 0,
          extentOffset: widget.initialValue.length,
        );
  final FocusNode _focus = FocusNode();
  String? _error;
  bool _busy = false;
  bool _done = false;

  /// Whether the window lost focus while the field had it, and the field
  /// waits to see where focus goes when the window gets it back.
  bool _awayFromWindow = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_focusChanged);
  }

  void _focusChanged() {
    if (_focus.hasFocus || _error != null) {
      return;
    }
    if (_windowLostFocus) {
      // Switching to another app is not leaving the field: editing goes on
      // when the window comes back. Before, this applied the name (or gave
      // up on an unchanged one) as soon as the window lost focus.
      if (!_awayFromWindow) {
        _awayFromWindow = true;
        FocusManager.instance.addListener(_windowFocusChanged);
      }
      return;
    }
    unawaited(_submit());
  }

  /// When a window loses focus, Flutter parks focus on the root scope
  /// (see `View.didChangeViewFocus`), so no widget of the app has it.
  static bool get _windowLostFocus =>
      FocusManager.instance.primaryFocus == FocusManager.instance.rootScope;

  void _windowFocusChanged() {
    if (_windowLostFocus) {
      return;
    }
    _stopWaitingForWindow();
    // Back in the field: keep editing. Anywhere else: the user left it.
    if (!_focus.hasFocus && _error == null) {
      unawaited(_submit());
    }
  }

  void _stopWaitingForWindow() {
    if (_awayFromWindow) {
      _awayFromWindow = false;
      FocusManager.instance.removeListener(_windowFocusChanged);
    }
  }

  @override
  void dispose() {
    _stopWaitingForWindow();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _finish() {
    if (_done) {
      return;
    }
    _done = true;
    widget.onDone();
  }

  Future<void> _submit() async {
    if (_busy || _done) {
      return;
    }
    final String name = _text.text;
    if (name.trim() == widget.initialValue.trim()) {
      _finish();
      return;
    }
    _busy = true;
    final String? problem = await widget.onSubmit(name);
    _busy = false;
    if (!mounted) {
      return;
    }
    if (problem == null) {
      _finish();
    } else {
      setState(() => _error = problem);
      _focus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _finish,
      },
      child: Semantics(
        label: widget.semanticLabel,
        textField: true,
        child: TextField(
          controller: _text,
          focusNode: _focus,
          autofocus: true,
          style: widget.style,
          textInputAction: TextInputAction.done,
          onChanged: (_) {
            if (_error != null) {
              setState(() => _error = null);
            }
          },
          onSubmitted: (_) => unawaited(_submit()),
          decoration: InputDecoration(
            isDense: true,
            hintText: widget.hintText,
            errorText: _error,
            errorMaxLines: 3,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: Space.s,
              vertical: Space.xs,
            ),
          ),
        ),
      ),
    );
  }
}
