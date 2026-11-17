import 'package:material_ui/material_ui.dart';

import '../design/design.dart';
import '../features/notes/domain/editor_mode.dart';
import '../features/settings/application/settings_controller.dart';
import '../features/settings/domain/app_settings.dart';
import 'about_page.dart';

/// The width settings rows may take on a wide window.
const double _settingsMeasure = 640;

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.settings});

  final SettingsController settings;

  Future<void> _setTheme(BuildContext context, ThemePreference theme) =>
      _report(context, settings.setTheme(theme));

  /// Shows why a change could not be saved, if it could not.
  Future<void> _report(BuildContext context, Future<String?> change) async {
    final String? problem = await change;
    if (problem != null && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(problem)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final PlumoColors colors = PlumoColors.of(context);
    return ListenableBuilder(
      listenable: settings,
      builder: (BuildContext context, Widget? _) {
        final String? loadProblem = settings.loadProblem;
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _settingsMeasure),
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: Space.s),
              children: <Widget>[
                if (loadProblem != null)
                  ListTile(
                    leading: Icon(PlumoIcons.warning, color: colors.warning),
                    title: Text(loadProblem),
                  ),
                const SectionLabel('Appearance'),
                _SettingRow(
                  icon: PlumoIcons.appearance,
                  label: 'Theme',
                  control: SegmentedButton<ThemePreference>(
                    showSelectedIcon: false,
                    segments: <ButtonSegment<ThemePreference>>[
                      for (final ThemePreference theme
                          in ThemePreference.values)
                        ButtonSegment<ThemePreference>(
                          value: theme,
                          label: Text(theme.label),
                        ),
                    ],
                    selected: <ThemePreference>{settings.settings.theme},
                    onSelectionChanged: (Set<ThemePreference> chosen) =>
                        _setTheme(context, chosen.single),
                  ),
                ),
                const SectionLabel('Notes'),
                _SettingRow(
                  icon: PlumoIcons.viewMode,
                  label: 'Notes open in',
                  control: SegmentedButton<EditorMode>(
                    showSelectedIcon: false,
                    segments: <ButtonSegment<EditorMode>>[
                      for (final EditorMode mode in EditorMode.values)
                        ButtonSegment<EditorMode>(
                          value: mode,
                          label: Text(mode.label),
                        ),
                    ],
                    selected: <EditorMode>{settings.settings.defaultMode},
                    onSelectionChanged: (Set<EditorMode> chosen) => _report(
                      context,
                      settings.setDefaultMode(chosen.single),
                    ),
                  ),
                ),
                const SectionLabel('Plumo'),
                ListTile(
                  leading: const Icon(PlumoIcons.info),
                  title: const Text('About'),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (BuildContext context) => const AboutPage(),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// A labelled setting. The control sits beside the label when there is
/// room and wraps below it otherwise, such as with large text on a phone.
class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.icon,
    required this.label,
    required this.control,
  });

  final IconData icon;
  final String label;
  final Widget control;

  @override
  Widget build(BuildContext context) {
    final PlumoDensity density = PlumoDensity.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: density.rowHeight),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: density.rowPadding,
          vertical: Space.xs,
        ),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: Space.m,
          runSpacing: Space.s,
          children: <Widget>[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(icon),
                SizedBox(width: density.isTouch ? Space.l : Space.s),
                Flexible(child: Text(label)),
              ],
            ),
            // A choice wider than the screen (large text on a phone)
            // scrolls sideways instead of overflowing or shrinking.
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: control,
            ),
          ],
        ),
      ),
    );
  }
}
