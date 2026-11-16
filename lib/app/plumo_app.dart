import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../design/design.dart';
import '../features/markdown/domain/link_target.dart';
import '../features/markdown/presentation/external_links.dart';
import '../features/settings/application/settings_controller.dart';
import '../features/settings/domain/app_settings.dart';
import '../features/vaults/application/vault_service.dart';
import '../features/vaults/presentation/vault_list_page.dart';
import '../features/vaults/presentation/vault_list_view_model.dart';
import 'app_shell.dart';

class PlumoApp extends StatefulWidget {
  const PlumoApp({
    super.key,
    required this.vaultService,
    this.pickDirectory,
    this.storageNotice,
    this.openExternalLink,
    this.settingsStore,
  });

  final VaultService vaultService;
  final DirectoryPicker? pickDirectory;
  final String? storageNotice;

  /// Opens web and email links outside the app. Without it, following a
  /// link reports that it could not be opened.
  final ExternalLinkOpener? openExternalLink;

  /// Where app settings are kept. Without it they last for the session.
  final AppSettingsStore? settingsStore;

  @override
  State<PlumoApp> createState() => _PlumoAppState();
}

class _PlumoAppState extends State<PlumoApp> {
  late final VaultListViewModel _vaults = VaultListViewModel(
    widget.vaultService,
  );

  late final SettingsController _settings = SettingsController(
    widget.settingsStore ?? InMemoryAppSettingsStore(),
  );

  final PlumoDensity _density = PlumoDensity.forPlatform(defaultTargetPlatform);
  late final ThemeData _light = buildPlumoTheme(
    PlumoColors.light,
    density: _density,
  );
  late final ThemeData _dark = buildPlumoTheme(
    PlumoColors.dark,
    density: _density,
  );

  @override
  void initState() {
    super.initState();
    _vaults.load();
    _settings.load();
  }

  @override
  void dispose() {
    _vaults.dispose();
    _settings.dispose();
    super.dispose();
  }

  static ThemeMode _modeOf(ThemePreference preference) => switch (preference) {
    ThemePreference.system => ThemeMode.system,
    ThemePreference.light => ThemeMode.light,
    ThemePreference.dark => ThemeMode.dark,
  };

  @override
  Widget build(BuildContext context) {
    final ExternalLinkOpener? openExternalLink = widget.openExternalLink;
    final Widget app = ListenableBuilder(
      listenable: _settings,
      builder: (BuildContext context, Widget? home) => MaterialApp(
        title: 'Plumo',
        theme: _light,
        darkTheme: _dark,
        themeMode: _modeOf(_settings.settings.theme),
        home: home,
      ),
      child: AppShell(
        settings: _settings,
        home: VaultListPage(
          viewModel: _vaults,
          pickDirectory: widget.pickDirectory,
          storageNotice: widget.storageNotice,
          openLastVault: true,
        ),
      ),
    );
    return openExternalLink == null
        ? app
        : ExternalLinks(open: openExternalLink, child: app);
  }
}
