/// One vault's sync history and its remote, as the sync application layer
/// uses them (ADR-014, section 1). Provider-neutral; with Git, one worker
/// isolate implements it.
library;

import 'history.dart';
import 'remote_transport.dart';
import 'sync_binding.dart';
import 'sync_repository.dart';

abstract interface class SyncBackend
    implements HistoryReader, SyncRepository, RemoteTransport {
  /// Prepares the bytes on disk at [paths] for the next recorded revision,
  /// in batches of [batchSize], reporting progress; [cancelled] takes
  /// effect between batches. False when cancelled. A later
  /// [SyncRepository.prepareResult] records them with its own paths.
  Future<bool> stageInBatches(
    List<String> paths, {
    int batchSize,
    void Function(int staged, int total)? onProgress,
    bool Function()? cancelled,
  });

  /// Points the history at [url]. Only test fixtures call this in M6 (M6,
  /// decision 1); M7 sets remotes through account setup.
  Future<void> setRemote(String url);

  /// Finishes running work and releases the history.
  Future<void> close();
}

/// Opens the backend of a binding, or creates its history.
abstract interface class SyncBackends {
  /// Creates the binding's history, which must not exist yet.
  Future<SyncBackend> create(SyncBinding binding);

  /// Opens the binding's existing history.
  Future<SyncBackend> open(SyncBinding binding);

  /// Removes a history [create] made for [binding] in a bind that was then
  /// refused, before the binding was saved: it holds nothing of the vault's.
  /// Never used on a saved binding's history (ADR-015, section 4).
  Future<void> discardNew(SyncBinding binding);

  /// Moves a corrupt history aside under a new name, never deleting it
  /// (ADR-015, section 4), and returns that name. The binding then has no
  /// history until recovery makes a new one.
  Future<String> setAside(SyncBinding binding);
}
