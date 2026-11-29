import 'dart:io';

import '../core/directory_sync.dart';
import '../features/data_root/application/data_root_manager.dart';
import '../features/data_root/domain/data_area.dart';
import '../features/index/data/vault_indexes.dart';
import '../features/links/data/file_link_offer_store.dart';
import '../features/links/data/file_link_update_journals.dart';
import '../features/settings/data/json_app_settings_store.dart';
import '../features/sync/data/json_sync_accounts.dart';
import '../features/sync/data/json_sync_bindings.dart';
import '../features/sync/data/json_sync_records.dart';
import '../features/vaults/data/json_vault_registry.dart';
import '../features/workspace/data/json_workspace_layout_store.dart';
import 'data_areas.dart';

/// The seven stores over a data root that startup has validated (ADR-016),
/// each at its place in the root's [AreaLayout], and the data-root
/// manager over their areas. Built only from a ready or verifying startup
/// state, never before.
final class AppStores {
  /// The stores over [root], for normal use.
  AppStores.over(this.root, this.layout, {DirectorySync? syncDirectory})
    : registry = JsonVaultRegistry(
        File(resolveAreaPath(root, layout.registry)),
      ),
      settings = JsonAppSettingsStore(
        File(resolveAreaPath(root, layout.settings)),
      ),
      layouts = JsonWorkspaceLayoutStore(
        Directory(resolveAreaPath(root, layout.workspace)),
      ),
      // One index per vault, never inside a vault (ADR-012).
      indexes = VaultIndexes(Directory(resolveAreaPath(root, layout.indexes))),
      // Durable against power loss on Android; Windows is scoped to
      // crashes and termination (ADR-013, section 10).
      linkJournals = FileLinkUpdateJournals(
        Directory(resolveAreaPath(root, layout.linkJournals)),
        syncDirectory: syncDirectory,
      ),
      linkOffers = FileLinkOfferStore(
        Directory(resolveAreaPath(root, layout.linkOffers)),
        syncDirectory: syncDirectory,
      ),
      // Bindings and Git directories (ADR-015, section 1).
      syncBindings = JsonSyncBindings(
        Directory(resolveAreaPath(root, layout.sync)),
      ),
      // Sync records beside the bindings (doc 18).
      syncRecords = JsonSyncRecords(
        Directory(resolveAreaPath(root, layout.sync)),
      ),
      // Account references, never secrets (ADR-017, section 6).
      syncAccounts = JsonSyncAccounts(
        Directory(resolveAreaPath(root, layout.sync)),
      );

  /// The stores over [root], every one closed before it is returned, for
  /// the read-only verification phase (ADR-016, section 7, step 4): any
  /// write throws `StoreClosedForMove`, and no indexing, reconciliation,
  /// or sweep runs. Throws [StateError] if an area cannot be closed.
  static Future<AppStores> readOnly(String root, AreaLayout layout) async {
    final AppStores stores = AppStores.over(root, layout);
    final PrepareResult closed = await stores.manager.prepare();
    if (closed is PrepareFailed) {
      throw StateError('the ${closed.area} area could not be closed');
    }
    return stores;
  }

  final String root;
  final AreaLayout layout;
  final JsonVaultRegistry registry;
  final JsonAppSettingsStore settings;
  final JsonWorkspaceLayoutStore layouts;
  final VaultIndexes indexes;
  final FileLinkUpdateJournals linkJournals;
  final FileLinkOfferStore linkOffers;
  final JsonSyncBindings syncBindings;
  final JsonSyncRecords syncRecords;
  final JsonSyncAccounts syncAccounts;

  /// Stops sync before its area is prepared for a move (ADR-016); set by
  /// the composition root once sync exists.
  Future<void> Function()? stopSync;

  /// The registered areas over these stores (slice 4).
  late final DataRootManager manager = DataRootManager(
    dataAreas(
      layout: layout,
      indexes: indexes,
      linkJournals: linkJournals,
      linkOffers: linkOffers,
      layouts: layouts,
      settings: settings,
      registry: registry,
      sync: syncBindings,
      syncRecords: syncRecords,
      syncAccounts: syncAccounts,
      stopSync: () async => stopSync?.call(),
    ),
  );
}
