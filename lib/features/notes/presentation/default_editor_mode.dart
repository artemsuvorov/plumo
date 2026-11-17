import 'package:flutter/widgets.dart';

import '../domain/editor_mode.dart';

/// The mode notes open in, provided by the app from its settings. A note
/// opened with no mode of its own starts in this one.
class DefaultEditorMode extends InheritedWidget {
  const DefaultEditorMode({
    super.key,
    required this.mode,
    required super.child,
  });

  final EditorMode mode;

  /// The mode notes open in under [context]; Live Preview when none is
  /// provided. Read once when a note opens, so it does not subscribe.
  static EditorMode of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<DefaultEditorMode>()?.mode ??
      EditorMode.livePreview;

  @override
  bool updateShouldNotify(DefaultEditorMode oldWidget) =>
      mode != oldWidget.mode;
}
