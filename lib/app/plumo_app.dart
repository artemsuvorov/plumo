import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../design/design.dart';
import '../features/links/application/link_offer_store.dart';
import '../features/links/application/link_update_journals.dart';
import '../features/links/application/vault_scanner.dart';
import '../features/markdown/domain/link_target.dart';
import '../features/markdown/presentation/external_links.dart';
import '../features/notes/presentation/default_editor_mode.dart';
import '../features/settings/application/settings_controller.dart';
import '../features/settings/domain/app_settings.dart';
import '../features/github/application/github_accounts.dart';
import '../features/vaults/domain/vault.dart';
import '../features/github/application/github_remote_directory.dart';
import '../features/sync/application/sync_setup.dart';
import '../features/github/presentation/github_scope.dart';
import '../features/github/presentation/import_vault.dart';
import '../features/sync/application/vault_identity_store.dart';
import '../features/sync/application/vault_import.dart';
import '../features/vaults/domain/vault_storage.dart';
import '../features/github/presentation/set_up_sync.dart';
import '../features/sync/application/note_sync_hooks.dart';
import '../features/sync/application/sync_services.dart';
import '../features/sync/presentation/sync_panel.dart';
import '../features/sync/presentation/vault_marks.dart';
import '../features/vaults/application/vault_service.dart';
import '../features/vaults/presentation/vault_list_page.dart';
import '../features/vaults/presentation/vault_list_view_model.dart';
import '../features/workspace/domain/workspace_layout_store.dart';
import '../features/workspace/presentation/workspace_shell.dart';
import 'app_shell.dart';
import 'data_location.dart';

/// How the app arranges vaults and notes.
enum AppLayout {
  /// One persistent screen: sidebar with vault switcher and folder tree,
  /// the selected note beside it (Windows).
  workspace,

  /// Separate screens for vaults, a folder, and a note, with Back between
  /// them (Android).
  screens;

  static AppLayout forPlatform(TargetPlatform platform) => switch (platform) {
    TargetPlatform.windows ||
    TargetPlatform.linux ||
    TargetPlatform.macOS => workspace,
    _ => screens,
  };
}

class PlumoApp extends StatefulWidget {
  const PlumoApp({
    super.key,
    required this.vaultService,
    this.pickDirectory,
    this.storageNotice,
    this.openExternalLink,
    this.settingsStore,
    this.layout,
    this.layoutStore,
    this.openCatalog,
    this.linkJournals,
    this.linkOffers,
    this.linkScanner,
    this.dataLocation,
    this.sync,
    this.github,
  });

  final VaultService vaultService;
  final DirectoryPicker? pickDirectory;
  final String? storageNotice;

  /// Opens web and email links outside the app. Without it, following a
  /// link reports that it could not be opened.
  final ExternalLinkOpener? openExternalLink;

  /// Where app settings are kept. Without it they last for the session.
  final AppSettingsStore? settingsStore;

  /// How the app is arranged; by default the workspace on desktop
  /// platforms and separate screens on phones.
  final AppLayout? layout;

  /// Where each vault's workspace layout is saved. Without it, layouts
  /// last for the session.
  final WorkspaceLayoutStore? layoutStore;

  /// Gives each opened vault its index. Without it, notes are listed by
  /// walking the folders.
  final NoteCatalogOpener? openCatalog;

  /// Where link updates are recorded (ADR-013). Without it, there are no
  /// link updates.
  final LinkUpdateJournals? linkJournals;

  /// Where pending link-update offers are kept across restarts.
  final LinkOfferStore? linkOffers;

  /// Reads a vault for link updates; on a background isolate in the app.
  final VaultScannerFactory? linkScanner;

  /// Where Plumo keeps its data, shown and changed in Settings; null where
  /// it cannot be changed.
  final DataLocation? dataLocation;

  /// Sync of the vaults bound on this device (M6); null without sync.
  final SyncServices? sync;

  /// GitHub's accounts and its discovery port (M7, F5); null without
  /// GitHub.
  final ({GitHubAccounts accounts, GitHubRemoteDirectory directory})? github;

  @override
  State<PlumoApp> createState() => _PlumoAppState();
}

class _PlumoAppState extends State<PlumoApp> {
  late final VaultListViewModel _vaults = VaultListViewModel(
    widget.vaultService,
    openCatalog: widget.openCatalog,
    linkJournals: widget.linkJournals,
    linkOffers: widget.linkOffers,
    scannerFor: widget.linkScanner,
    onOpened: switch (widget.sync) {
      final SyncServices sync => (vault, storage, notes) async {
        try {
          await sync.attach(
            vault,
            storage,
            NoteSyncHooks(
              notes: notes,
              journals: widget.linkJournals,
              vault: vault.value,
            ),
          );
        } on Object catch (error) {
          // The vault opens either way; its sync shows nothing.
          debugPrint('Sync could not start for $vault: $error');
        }
      },
      null => null,
    },
    // Every vault refuses relocating an unresolved conflict's files.
    relocationGuard: SyncServices.relocationReason,
  );

  /// Setting sync up with GitHub's discovery port (F5), made once.
  SyncSetup? _setup;

  SyncSetup _setupFor(
    SyncServices sync,
    ({GitHubAccounts accounts, GitHubRemoteDirectory directory}) github,
  ) => _setup ??= SyncSetup(sync: sync, directory: github.directory);

  /// Imports through the app's own vault list, so that a new vault is
  /// created, listed, and opened as any other (F4).
  VaultImport _importerFor(
    SyncServices sync,
    ({GitHubAccounts accounts, GitHubRemoteDirectory directory}) github,
  ) => VaultImport(
    setup: _setupFor(sync, github),
    bindings: sync.bindings,
    vaultNames: () async => <String>[
      for (final VaultSummary s in await widget.vaultService.listVaults())
        s.vault.name,
    ],
    create: (String name) async => switch (await _vaults.createVault(name)) {
      VaultActionDone<Vault>(:final Vault value) => value,
      VaultActionFailed<Vault>(:final String message) =>
        throw VaultImportRejected(message),
    },
    open: (VaultId id) async {
      if (await _vaults.openVault(id) case VaultActionFailed<Object?>(
        :final String message,
      )) {
        throw VaultImportRejected(message);
      }
    },
    // A vault folder that is here but not in the list (owner, 2026-11-30).
    folderIdentity: (String name) async {
      final VaultStorage? there = await widget.vaultService.unlistedAppFolder(
        name,
      );
      return there == null ? null : readVaultIdentity(there);
    },
    unlistedFolders: widget.vaultService.unlistedAppFolders,
    register: (String name) async =>
        switch (await _vaults.registerAppFolder(name)) {
          VaultActionDone<Vault>(:final Vault value) => value,
          VaultActionFailed<Vault>(:final String message) =>
            throw VaultImportRejected(message),
        },
  );

  /// Marks of the vault shown, above every route (M6).
  final VaultMarksController _marks = VaultMarksController();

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
    _marks.dispose();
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
        builder: (BuildContext context, Widget? child) => DefaultEditorMode(
          mode: _settings.settings.defaultMode,
          child: child!,
        ),
        home: home,
      ),
      child: switch (widget.layout ??
          AppLayout.forPlatform(defaultTargetPlatform)) {
        AppLayout.workspace => WorkspaceShell(
          vaults: _vaults,
          settings: _settings,
          pickDirectory: widget.pickDirectory,
          layoutStore: widget.layoutStore,
        ),
        AppLayout.screens => AppShell(
          settings: _settings,
          home: VaultListPage(
            viewModel: _vaults,
            pickDirectory: widget.pickDirectory,
            storageNotice: widget.storageNotice,
            openLastVault: true,
          ),
        ),
      },
    );
    final DataLocation? location = widget.dataLocation;
    final SyncServices? sync = widget.sync;
    final Widget marked = VaultMarks(marks: _marks, child: app);
    final ({GitHubAccounts accounts, GitHubRemoteDirectory directory})? github =
        widget.github;
    final ExternalLinkOpener? opener = widget.openExternalLink;
    Future<Vault?> vaultOf(VaultId id) async {
      for (final VaultSummary s in await widget.vaultService.listVaults()) {
        if (s.vault.id == id) {
          return s.vault;
        }
      }
      return null;
    }

    final bool githubReady =
        github != null && opener != null && github.accounts.configured;
    final Widget synced = sync == null
        ? marked
        : SyncScope(
            services: sync,
            setUp: github == null
                ? null
                : (VaultId vault, VoidCallback onDone) =>
                      SetUpSyncOffer(vault: vault, onDone: onDone),
            // Offered right after a vault is created (M7).
            providerName: github == null ? null : 'GitHub',
            openVault: _vaults.requestOpen,
            // A vault that exists on GitHub, as a new vault here (F4).
            importVault: githubReady
                ? (BuildContext context) =>
                      importVaultFromGitHub(context, _importerFor(sync, github))
                : null,
            offerSetUp: githubReady
                ? (BuildContext context, VaultId id) async {
                    final Vault? vault = await vaultOf(id);
                    if (vault != null && context.mounted) {
                      await setUpSync(context, vault);
                    }
                  }
                : null,
            child: github == null || opener == null
                ? marked
                : GitHubScope(
                    accounts: github.accounts,
                    directory: github.directory,
                    setup: _setupFor(sync, github),
                    openUrl: opener,
                    vaultOf: vaultOf,
                    child: marked,
                  ),
          );
    final Widget scoped = location == null
        ? synced
        : DataLocationScope(location: location, child: synced);
    return openExternalLink == null
        ? scoped
        : ExternalLinks(open: openExternalLink, child: scoped);
  }
}
