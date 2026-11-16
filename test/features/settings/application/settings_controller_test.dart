import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/settings/application/settings_controller.dart';
import 'package:plumo/features/settings/domain/app_settings.dart';

final class _FailingStore implements AppSettingsStore {
  @override
  Future<SettingsLoad> load() async => const SettingsLoad(
    AppSettings(theme: ThemePreference.light),
    problem: 'kept aside',
  );

  @override
  Future<void> save(AppSettings settings) async =>
      throw const SettingsNotSaved('disk full');
}

void main() {
  test('loads the stored settings and their problem', () async {
    final SettingsController controller = SettingsController(_FailingStore());

    await controller.load();

    expect(controller.settings.theme, ThemePreference.light);
    expect(controller.loadProblem, 'kept aside');
  });

  test('a change is applied, saved, and announced', () async {
    final InMemoryAppSettingsStore store = InMemoryAppSettingsStore();
    final SettingsController controller = SettingsController(store);
    int notified = 0;
    controller.addListener(() => notified++);

    final String? problem = await controller.setTheme(ThemePreference.dark);

    expect(problem, isNull);
    expect(controller.settings.theme, ThemePreference.dark);
    expect(store.settings.theme, ThemePreference.dark);
    expect(notified, 1);
  });

  test('a change that cannot be saved still applies and says so', () async {
    final SettingsController controller = SettingsController(_FailingStore());

    final String? problem = await controller.setTheme(ThemePreference.dark);

    expect(controller.settings.theme, ThemePreference.dark);
    expect(problem, contains('disk full'));
  });
}
