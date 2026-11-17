import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/notes/domain/editor_mode.dart';
import 'package:plumo/features/settings/data/json_app_settings_store.dart';
import 'package:plumo/features/settings/domain/app_settings.dart';

void main() {
  late Directory dir;
  late File file;
  late JsonAppSettingsStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('plumo_settings_');
    file = File(p.join(dir.path, 'settings.json'));
    store = JsonAppSettingsStore(
      file,
      clock: () => DateTime.utc(2026, 11, 16, 12, 30, 5),
    );
  });

  tearDown(() => dir.delete(recursive: true));

  List<String> filesInDir() =>
      dir.listSync().map((FileSystemEntity e) => p.basename(e.path)).toList()
        ..sort();

  test('a missing file gives the defaults without a problem', () async {
    final SettingsLoad loaded = await store.load();

    expect(loaded.settings, AppSettings.defaults);
    expect(loaded.problem, isNull);
    expect(filesInDir(), isEmpty);
  });

  test('saved settings are loaded again', () async {
    await store.save(const AppSettings(theme: ThemePreference.dark));

    final SettingsLoad loaded = await JsonAppSettingsStore(file).load();

    expect(loaded.settings.theme, ThemePreference.dark);
    expect(loaded.problem, isNull);
    final Map<String, Object?> json =
        jsonDecode(await file.readAsString()) as Map<String, Object?>;
    expect(json['version'], JsonAppSettingsStore.formatVersion);
    expect(filesInDir(), <String>['settings.json'], reason: 'no temp files');
  });

  test('a damaged file is set aside, not overwritten', () async {
    await file.writeAsString('{"version": 1, "theme": ');

    final SettingsLoad loaded = await store.load();

    expect(loaded.settings, AppSettings.defaults);
    expect(loaded.problem, contains('damaged'));
    expect(filesInDir(), <String>['settings.json.unreadable-20261116123005']);
    expect(
      await File(p.join(dir.path, 'settings.json.unreadable-20261116123005'))
          .readAsString(),
      '{"version": 1, "theme": ',
    );

    await store.save(const AppSettings(theme: ThemePreference.light));
    expect(
      (await JsonAppSettingsStore(file).load()).settings.theme,
      ThemePreference.light,
    );
  });

  test('a file of the wrong shape is set aside', () async {
    await file.writeAsString('[1, 2, 3]');

    final SettingsLoad loaded = await store.load();

    expect(loaded.settings, AppSettings.defaults);
    expect(loaded.problem, isNotNull);
    expect(await file.exists(), isFalse);
  });

  test('a file from a newer version is kept and not written', () async {
    const String newer = '{"version": 99, "theme": "dark", "future": true}';
    await file.writeAsString(newer);

    final SettingsLoad loaded = await store.load();

    expect(loaded.settings, AppSettings.defaults);
    expect(loaded.problem, contains('newer version'));
    await expectLater(
      store.save(const AppSettings(theme: ThemePreference.light)),
      throwsA(isA<SettingsNotSaved>()),
    );
    expect(await file.readAsString(), newer);
  });

  test('the mode notes open in is saved and loaded', () async {
    await store.save(
      const AppSettings(
        theme: ThemePreference.dark,
        defaultMode: EditorMode.reading,
      ),
    );

    final SettingsLoad loaded = await JsonAppSettingsStore(file).load();

    expect(loaded.settings.defaultMode, EditorMode.reading);
    expect(loaded.settings.theme, ThemePreference.dark);
  });

  test('a file from before the mode setting opens in Live Preview', () async {
    await file.writeAsString('{"version": 1, "theme": "light"}');

    final SettingsLoad loaded = await store.load();

    expect(loaded.settings.defaultMode, EditorMode.livePreview);
    expect(loaded.settings.theme, ThemePreference.light);
    expect(loaded.problem, isNull);
  });

  test('an unknown value falls back for that setting only', () async {
    await file.writeAsString('{"version": 1, "theme": "sepia"}');

    final SettingsLoad loaded = await store.load();

    expect(loaded.settings.theme, ThemePreference.system);
    expect(loaded.problem, isNull);
    expect(await file.exists(), isTrue);
  });

  test('a failed write is reported', () async {
    // A directory where the file should be makes the rename fail.
    await Directory(file.path).create();

    await expectLater(
      store.save(const AppSettings(theme: ThemePreference.dark)),
      throwsA(isA<SettingsNotSaved>()),
    );
  });
}
