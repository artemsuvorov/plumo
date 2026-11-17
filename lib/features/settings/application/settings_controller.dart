import 'package:flutter/foundation.dart';

import '../../notes/domain/editor_mode.dart';
import '../domain/app_settings.dart';

/// Holds the current settings for the UI and saves changes.
///
/// A change takes effect at once even if it cannot be saved; the failure is
/// reported to the caller so that the user learns it will not persist.
class SettingsController extends ChangeNotifier {
  SettingsController(this._store);

  final AppSettingsStore _store;

  AppSettings _settings = AppSettings.defaults;
  String? _loadProblem;

  AppSettings get settings => _settings;

  /// Why the stored settings were not used, if they were not.
  String? get loadProblem => _loadProblem;

  Future<void> load() async {
    final SettingsLoad loaded = await _store.load();
    _settings = loaded.settings;
    _loadProblem = loaded.problem;
    notifyListeners();
  }

  /// Applies [theme] and saves it. Completes with an error message when the
  /// setting could not be saved, otherwise with null.
  Future<String?> setTheme(ThemePreference theme) =>
      _update(_settings.copyWith(theme: theme));

  /// Sets the mode notes open in and saves it.
  Future<String?> setDefaultMode(EditorMode mode) =>
      _update(_settings.copyWith(defaultMode: mode));

  Future<String?> _update(AppSettings next) async {
    if (next == _settings) {
      return null;
    }
    _settings = next;
    notifyListeners();
    try {
      await _store.save(next);
      return null;
    } on SettingsNotSaved catch (failure) {
      return 'The setting applies now but was not saved: ${failure.message}.';
    }
  }
}
