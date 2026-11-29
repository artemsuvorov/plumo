import '../features/data_root/domain/data_area.dart';
import '../features/index/data/index_area.dart';
import '../features/index/data/vault_indexes.dart';
import '../features/links/data/file_link_offer_store.dart';
import '../features/links/data/file_link_update_journals.dart';
import '../features/links/data/link_areas.dart';
import '../features/settings/data/json_app_settings_store.dart';
import '../features/settings/data/settings_area.dart';
import '../features/sync/data/json_sync_accounts.dart';
import '../features/sync/data/json_sync_bindings.dart';
import '../features/sync/data/json_sync_records.dart';
import '../features/sync/data/sync_area.dart';
import '../features/vaults/data/json_vault_registry.dart';
import '../features/vaults/data/vault_registry_area.dart';
import '../features/workspace/data/json_workspace_layout_store.dart';
import '../features/workspace/data/workspace_layout_area.dart';

/// Every store's area of the data root (ADR-016, section 1), at its place
/// in [layout], in the order the data-root manager prepares them:
/// background work first (sync, whose steps write notes, then the
/// indexes), then the stores that write only when asked, the registry
/// last. Windows uses [AreaLayout.dataRoot]; Android registers the same
/// areas over its support directory with [AreaLayout.legacy], so its
/// paths stay as they are.
List<DataArea> dataAreas({
  required AreaLayout layout,
  required VaultIndexes indexes,
  required FileLinkUpdateJournals linkJournals,
  required FileLinkOfferStore linkOffers,
  required JsonWorkspaceLayoutStore layouts,
  required JsonAppSettingsStore settings,
  required JsonVaultRegistry registry,
  required JsonSyncBindings sync,
  JsonSyncRecords? syncRecords,
  JsonSyncAccounts? syncAccounts,
  Future<void> Function()? stopSync,
}) => <DataArea>[
  SyncArea(
    sync,
    path: layout.sync,
    records: syncRecords,
    accounts: syncAccounts,
    stopWork: stopSync,
  ),
  IndexArea(indexes, path: layout.indexes),
  LinkJournalArea(linkJournals, path: layout.linkJournals),
  LinkOfferArea(linkOffers, path: layout.linkOffers),
  WorkspaceLayoutArea(layouts, path: layout.workspace),
  SettingsArea(settings, path: layout.settings),
  VaultRegistryArea(registry, path: layout.registry),
];
