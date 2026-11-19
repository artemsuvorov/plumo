import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:plumo/features/index/application/in_process_vault_index.dart';
import 'package:plumo/features/index/application/vault_index.dart';
import 'package:plumo/features/index/application/vault_indexer.dart';
import 'package:plumo/features/index/data/sqlite_index_store.dart';
import 'package:plumo/features/search/application/note_catalog.dart';
import 'package:plumo/features/vaults/application/serialized_vault_storage.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

/// Real vault indexes for widget tests: the indexer and the SQLite store
/// run in the test's isolate (no index isolate), over the fake files, fed
/// by the vault storage's change events as in the app.
///
/// Create one inside each test, so that its futures belong to the test's
/// fake-async zone, and call [closeAll] at the end of the test body.
final class TestIndexes {
  final Directory _dir = Directory.systemTemp.createTempSync('plumo_test_ix_');
  final List<VaultIndex> _open = <VaultIndex>[];

  /// For `PlumoApp.openCatalog`.
  Future<NoteCatalog> open(
    Vault vault,
    String rootPath,
    SerializedVaultStorage storage,
  ) => openFor(storage, name: vault.id.value);

  /// An opened index of [storage].
  Future<VaultIndex> openFor(
    SerializedVaultStorage storage, {
    String name = 'vault',
  }) async {
    final File file = File(p.join(_dir.path, '$name-${_open.length}.sqlite'));
    final InProcessVaultIndex index = InProcessVaultIndex(
      VaultIndexer(
        storage: storage,
        openStore: () => SqliteIndexStore.open(file),
        deleteStore: () => SqliteIndexStore.deleteFiles(file),
        isCorruption: isCorruption,
        retryDelay: Duration.zero,
      ),
      fallback: WalkingNoteCatalog(storage),
    );
    storage.changes.listen(index.notify);
    await index.indexer.open();
    _open.add(index);
    return index;
  }

  Future<void> closeAll() async {
    for (final VaultIndex index in _open) {
      await index.close();
    }
    _open.clear();
    try {
      _dir.deleteSync(recursive: true);
    } on FileSystemException {
      // A temporary folder; the system clears it eventually.
    }
  }
}
