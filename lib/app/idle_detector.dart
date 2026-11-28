import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import '../core/storage_activity.dart';

/// Whether Plumo is idle: the user has not touched, clicked, scrolled, or
/// typed for [quiet], and no storage work (note saves, vault writes, app
/// data writes) is in flight. Background work that should not compete
/// with editing, such as removing an old data folder, runs only then.
final class IdleDetector {
  IdleDetector({
    this.quiet = const Duration(seconds: 20),
    DateTime Function()? now,
    StorageActivity? storage,
  }) : _now = now ?? DateTime.now,
       _storage = storage ?? StorageActivity.instance {
    _lastInput = _now();
  }

  final Duration quiet;
  final DateTime Function() _now;
  final StorageActivity _storage;
  late DateTime _lastInput;
  bool _attached = false;

  /// Watches every pointer and key event in the app.
  void attach() {
    if (_attached) {
      return;
    }
    _attached = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  void detach() {
    if (!_attached) {
      return;
    }
    _attached = false;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    HardwareKeyboard.instance.removeHandler(_onKey);
  }

  /// Counts as user input now.
  void noteInput() => _lastInput = _now();

  bool get isIdle => _now().difference(_lastInput) >= quiet && _storage.isIdle;

  void _onPointer(PointerEvent event) => noteInput();

  bool _onKey(KeyEvent event) {
    noteInput();
    // Only watching: the event goes on to whoever handles it.
    return false;
  }
}
