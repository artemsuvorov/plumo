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
/// it started empty), gives up. A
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

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _error == null) {
        unawaited(_submit());
      }
    });
  }

  @override
  void dispose() {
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
