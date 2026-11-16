/// Which theme the app uses.
enum ThemePreference {
  /// Light or dark, following the system setting.
  system('System'),
  light('Light'),
  dark('Dark');

  const ThemePreference(this.label);

  final String label;
}

/// App-wide preferences. App metadata: stored in app support storage,
/// never inside a vault.
final class AppSettings {
  const AppSettings({this.theme = ThemePreference.system});

  static const AppSettings defaults = AppSettings();

  final ThemePreference theme;

  AppSettings copyWith({ThemePreference? theme}) =>
      AppSettings(theme: theme ?? this.theme);

  @override
  bool operator ==(Object other) =>
      other is AppSettings && other.theme == theme;

  @override
  int get hashCode => theme.hashCode;
}

/// What loading the settings found.
final class SettingsLoad {
  const SettingsLoad(this.settings, {this.problem});

  final AppSettings settings;

  /// Set when the stored settings could not be used and defaults were
  /// taken instead; says what happened to the stored file.
  final String? problem;
}

/// Where settings are kept.
abstract interface class AppSettingsStore {
  /// Never throws for a missing, corrupt, or unknown file: those give the
  /// defaults and a [SettingsLoad.problem].
  Future<SettingsLoad> load();

  /// Throws [SettingsNotSaved] when the settings cannot be written.
  Future<void> save(AppSettings settings);
}

final class SettingsNotSaved implements Exception {
  const SettingsNotSaved(this.message);

  final String message;

  @override
  String toString() => 'SettingsNotSaved: $message';
}

/// Keeps settings in memory only; for tests and when no store is given.
final class InMemoryAppSettingsStore implements AppSettingsStore {
  InMemoryAppSettingsStore([this.settings = AppSettings.defaults]);

  AppSettings settings;

  @override
  Future<SettingsLoad> load() async => SettingsLoad(settings);

  @override
  Future<void> save(AppSettings settings) async => this.settings = settings;
}
