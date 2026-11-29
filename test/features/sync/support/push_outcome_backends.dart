import 'dart:typed_data';

import 'package:plumo/features/sync/domain/history.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';
import 'package:plumo/features/sync/domain/sync_backend.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/domain/sync_repository.dart';

/// Real backends whose pushes report [outcome] instead of their own: with
/// [land], the push runs first and reaches the remote (an uncertain push
/// that in fact landed); without it, nothing is sent.
final class PushOutcomeBackends implements SyncBackends {
  PushOutcomeBackends(this._inner, this.outcome, {this.land = false});

  final SyncBackends _inner;
  final PushOutcome outcome;
  final bool land;

  @override
  Future<SyncBackend> create(SyncBinding binding) async =>
      _Backend(await _inner.create(binding), this);

  @override
  Future<SyncBackend> open(SyncBinding binding) async =>
      _Backend(await _inner.open(binding), this);

  @override
  Future<void> discardNew(SyncBinding binding) => _inner.discardNew(binding);

  @override
  Future<String> setAside(SyncBinding binding) => _inner.setAside(binding);
}

final class _Backend implements SyncBackend {
  _Backend(this._b, this._of);

  final SyncBackend _b;
  final PushOutcomeBackends _of;

  @override
  Future<PushOutcome> push(
    String target, {
    CredentialProvider credentials = const NoCredentials(),
    TransferCancellation? cancellation,
  }) async {
    if (_of.land) {
      await _b.push(target, credentials: credentials);
    }
    return _of.outcome;
  }

  @override
  Future<FetchOutcome> fetch(
    String target, {
    CredentialProvider credentials = const NoCredentials(),
    void Function(int received, int total)? onProgress,
    TransferCancellation? cancellation,
  }) => _b.fetch(
    target,
    credentials: credentials,
    onProgress: onProgress,
    cancellation: cancellation,
  );

  @override
  Future<bool> stageInBatches(
    List<String> paths, {
    int batchSize = 500,
    void Function(int staged, int total)? onProgress,
    bool Function()? cancelled,
  }) => _b.stageInBatches(
    paths,
    batchSize: batchSize,
    onProgress: onProgress,
    cancelled: cancelled,
  );

  @override
  Future<void> setRemote(String url) => _b.setRemote(url);

  @override
  Future<void> close() => _b.close();

  @override
  Future<Revision?> revisionOf(String target) => _b.revisionOf(target);

  @override
  Future<List<WorkingChange>> changes() => _b.changes();

  @override
  Future<Revision> prepareResult({
    required Set<String> paths,
    required List<Revision> parents,
    required String anchor,
    required String message,
  }) => _b.prepareResult(
    paths: paths,
    parents: parents,
    anchor: anchor,
    message: message,
  );

  @override
  Future<bool> advance(
    String target, {
    required Revision? expected,
    required Revision next,
  }) => _b.advance(target, expected: expected, next: next);

  @override
  Future<void> discardPrepared(Set<String> paths, Revision revision) =>
      _b.discardPrepared(paths, revision);

  @override
  Future<void> dropAnchor(String anchor) => _b.dropAnchor(anchor);

  @override
  Future<Revision?> mergeBase(Revision a, Revision b) => _b.mergeBase(a, b);

  @override
  Future<List<TreeChange>> diff(Revision from, Revision to) =>
      _b.diff(from, to);

  @override
  Future<Uint8List> content(String id) => _b.content(id);

  @override
  Future<List<TreeFile>> filesOf(Revision revision) => _b.filesOf(revision);
}
