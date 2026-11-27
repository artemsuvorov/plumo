import 'dart:convert';
import 'dart:io';

import '../../../core/atomic_file.dart';
import '../../../core/write_gate.dart';
import '../../notes/domain/editor_mode.dart';
import '../domain/app_settings.dart';

/// [AppSettingsStore] kept as one versioned JSON file in app support
/// storage, replaced atomically on save.
///
/// A file that cannot be parsed is renamed aside (it is never overwritten
/// silently) and the defaults are used. A file written by a newer version of
/// the app is left untouched: the defaults are used and saving is refused
/// for the rest of the session, so going back to the newer version finds
/// its settings intact.
class JsonAppSettingsStore implements AppSettingsStore {
  JsonAppSettingsStore(this._file, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  static const int formatVersion = 1;

  final File _file;
  final DateTime Function() _clock;
  bool _readOnly = false;
  final WriteGate _gate = WriteGate();

  /// Stops new saves and waits for one in flight, for a data-root move
  /// (ADR-016). A save after it throws [StoreClosedForMove].
  Future<void> closeForMove() => _gate.close();

  /// What is wrong with the settings in [file], or null when they can be
  /// used: missing (defaults), readable, or from a newer Plumo (kept as
  /// they are). Reads only; [load] would set a damaged file aside.
  static Future<String?> problemIn(File file) async {
    final String text;
    try {
      if (!await file.exists()) {
        return null;
      }
      text = await file.readAsString();
    } on FileSystemException catch (error) {
      return 'cannot be read: ${error.message}';
    } on FormatException {
      return 'is not UTF-8 text';
    }
    try {
      final Map<String, Object?> json =
          jsonDecode(text)! as Map<String, Object?>;
      final int version = json['version']! as int;
      if (version <= formatVersion) {
        _decode(json);
      }
      return null;
    } on Object catch (error) {
      return 'is damaged: $error';
    }
  }

  @override
  Future<SettingsLoad> load() async {
    final String text;
    try {
      if (!await _file.exists()) {
        return const SettingsLoad(AppSettings.defaults);
      }
      text = await _file.readAsString();
    } on FileSystemException catch (error) {
      return SettingsLoad(
        AppSettings.defaults,
        problem:
            'The settings could not be read (${error.message}). '
            'Defaults are used.',
      );
    }

    final Object? json;
    final int version;
    try {
      json = jsonDecode(text);
      version = (json! as Map<String, Object?>)['version']! as int;
    } on Object {
      return SettingsLoad(AppSettings.defaults, problem: await _setAside());
    }
    if (version > formatVersion) {
      _readOnly = true;
      return const SettingsLoad(
        AppSettings.defaults,
        problem:
            'The settings were saved by a newer version of Plumo. '
            'Defaults are used, and changes made now are not saved.',
      );
    }
    try {
      return SettingsLoad(_decode(json as Map<String, Object?>));
    } on Object {
      return SettingsLoad(AppSettings.defaults, problem: await _setAside());
    }
  }

  @override
  Future<void> save(AppSettings settings) => _gate.run(() => _save(settings));

  Future<void> _save(AppSettings settings) async {
    if (_readOnly) {
      throw const SettingsNotSaved(
        'the stored settings file is kept unchanged in this session',
      );
    }
    final String text = const JsonEncoder.withIndent('  ')
        .convert(<String, Object>{
          'version': formatVersion,
          'theme': settings.theme.name,
          'defaultMode': settings.defaultMode.name,
        });
    try {
      await _file.parent.create(recursive: true);
      await writeFileAtomically(_file, utf8.encode('$text\n'));
    } on FileSystemException catch (error) {
      throw SettingsNotSaved(error.message);
    }
  }

  static AppSettings _decode(Map<String, Object?> json) {
    final String? theme = json['theme'] as String?;
    final String? mode = json['defaultMode'] as String?;
    return AppSettings(
      // Added in slice 4 of M3.5. Older files lack it, so the format
      // version did not change.
      defaultMode:
          EditorMode.values.asNameMap()[mode] ??
          AppSettings.defaults.defaultMode,
      // An unknown value falls back to the default for that setting only.
      theme:
          ThemePreference.values.asNameMap()[theme] ??
          AppSettings.defaults.theme,
    );
  }

  /// Renames an unreadable file so that it is kept for inspection.
  Future<String> _setAside() async {
    final String stamp = _clock()
        .toUtc()
        .toIso8601String()
        .replaceAll(RegExp(r'[^0-9]'), '')
        .substring(0, 14);
    final String aside = '${_file.path}.unreadable-$stamp';
    try {
      await _file.rename(aside);
      return 'The settings file was damaged and has been kept as $aside. '
          'Defaults are used.';
    } on FileSystemException catch (error) {
      _readOnly = true;
      return 'The settings file is damaged and could not be set aside '
          '(${error.message}). Defaults are used, and changes made now are '
          'not saved.';
    }
  }
}
