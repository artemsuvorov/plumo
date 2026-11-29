import 'dart:async';

import 'package:flutter/foundation.dart';

import '../domain/remote_access.dart';
import '../application/sync_safety.dart';
import '../application/sync_step.dart';
import '../application/vault_sync.dart';
import '../domain/remote_transport.dart';
import '../domain/sync_record.dart';

/// What the sync status shows: a short line, and what it means.
final class SyncStatusText {
  const SyncStatusText(
    this.headline, {
    this.detail,
    this.problem = false,
    this.pending = false,
  });

  final String headline;
  final String? detail;

  /// Shown as a problem the user should look at.
  final bool problem;

  /// Something is waiting to be synced, here or on the server: Sync is
  /// the next step, and is shown as such.
  final bool pending;
}

/// Why Cancel is unavailable once a push has started (owner, 2026-11-25).
const String pushNotCancellable =
    'Sending has started and cannot be cancelled. It finishes on its own.';

/// What "stays on this device only" means (owner, 2026-11-22).
const String localOnlyExplanation =
    'Only notes are synced for now. Attachments, other files, and notes '
    'whose names cannot be used on every device stay on this device.';

/// The words for the six failure kinds (M6, "Manual Sync and its
/// states"): offline, connection, authentication, TLS, refused push, disk;
/// and anything else.
String transportFailureText(TransportFailure f) => switch (f.kind) {
  TransportFailureKind.offline =>
    'You seem to be offline. Your notes are safe on this device; sync '
        'again when you are connected.',
  TransportFailureKind.connection =>
    'The connection to the sync server failed or timed out. Try again '
        'later.',
  TransportFailureKind.authentication =>
    'The sync server did not accept this device\'s sign-in.',
  TransportFailureKind.tls =>
    'The sync server\'s certificate could not be verified, so nothing was '
        'sent or received.',
  TransportFailureKind.notFound =>
    'The synced copy of this vault was not found on the server.',
  TransportFailureKind.disk =>
    'A file on this device could not be read or written.',
  TransportFailureKind.other => 'Sync failed: ${f.message}',
};

String _count(int n, String one) => '$n $one${n == 1 ? '' : 's'}';

/// What a finished step's report says, in a line.
String reportText(SyncReport r) {
  final List<String> parts = <String>[
    if (r.added.isNotEmpty) '${_count(r.added.length, 'file')} added',
    if (r.changed.isNotEmpty) '${_count(r.changed.length, 'file')} changed',
    if (r.deleted.isNotEmpty) '${_count(r.deleted.length, 'file')} deleted',
  ];
  return parts.isEmpty ? 'Nothing changed' : 'Synced: ${parts.join(', ')}';
}

String? _reportDetail(SyncReport r) {
  final List<String> lines = <String>[
    if (r.completedAfterInterruption) 'An interrupted sync was completed.',
    if (r.conflicts.isNotEmpty)
      '${_count(r.conflicts.length, 'conflict')} need a choice.',
    if (r.copiesBlocked.isNotEmpty)
      'The conflict copy could not be created for '
          '${_count(r.copiesBlocked.length, 'conflict')}.',
    for (final String offer in r.offers.values) 'Links: $offer',
  ];
  return lines.isEmpty ? null : lines.join('\n');
}

String _readinessText(Object? detail) => switch (detail) {
  BindingFolderMissing() =>
    'The vault\'s folder cannot be found on this device.',
  BindingNotTheVault() =>
    'This folder is not the synced vault: its sync identity is missing or '
        'different.',
  BindingDuplicated(:final List<Object> vaults) =>
    '${vaults.length} folders on this device carry this vault\'s sync '
        'identity, so none of them is synced until one is made an '
        'independent copy.',
  BindingSharesRemote() =>
    'Another vault on this device syncs with the same place, so neither '
        'syncs until one stops. Nothing was changed. Open the other vault, '
        'or remove one of the two from this device.',
  _ => 'Sync is not ready for this vault.',
};

const List<String> _months = <String>[
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// When [at] was, as the status says it, in local time and never relative
/// (so it is never out of date): "at 10:42", "yesterday at 10:42", or
/// "on 28 Nov at 10:42".
String describeWhen(DateTime at, DateTime now) {
  final DateTime t = at.toLocal();
  final DateTime n = now.toLocal();
  final String hm =
      '${t.hour.toString().padLeft(2, '0')}:'
      '${t.minute.toString().padLeft(2, '0')}';
  final DateTime day = DateTime(t.year, t.month, t.day);
  final DateTime today = DateTime(n.year, n.month, n.day);
  if (day == today) {
    return 'at $hm';
  }
  if (day == today.subtract(const Duration(days: 1))) {
    return 'yesterday at $hm';
  }
  final String date = '${t.day} ${_months[t.month - 1]}';
  return t.year == n.year ? 'on $date at $hm' : 'on $date ${t.year} at $hm';
}

/// What [a] shows, at [now] (by default the clock's).
SyncStatusText syncStatusText(SyncActivity a, {DateTime? now}) => switch (a) {
  SyncRunning(pushStarted: true) => const SyncStatusText(
    'Sending changes...',
    detail: pushNotCancellable,
  ),
  SyncRunning(cancelRequested: true) => const SyncStatusText('Cancelling...'),
  SyncRunning(checking: true) => const SyncStatusText(
    'Checking...',
    detail:
        'Comparing this device with the synced copy. Nothing is sent or '
        'changed.',
  ),
  SyncRunning() => const SyncStatusText('Syncing...'),
  final SyncIdle idle => _idleText(idle, now ?? DateTime.now()),
};

/// The headline while anything here is not on the remote yet (F3): never
/// "Up to date" over edits no sync has taken.
const String notSyncedYet = 'Changes not synced yet';

SyncStatusText _idleText(SyncIdle idle, DateTime now) {
  final SyncOutcome? last = idle.last;
  final bool unpublished = idle.notSynced;
  final DateTime? syncedAt = idle.times.syncedAt;
  final DateTime? checkedAt = idle.times.checkedAt;
  // Every line says when it was true (owner, 2026-11-29).
  final String lastSynced = syncedAt == null
      ? (idle.syncedBefore
            ? 'Synced earlier; that time was not kept.'
            : 'Not synced on this device yet.')
      : 'Last synced ${describeWhen(syncedAt, now)}.';
  final String synced = syncedAt == null
      ? 'Synced'
      : 'Synced ${describeWhen(syncedAt, now)}';
  final String checked = checkedAt == null
      ? ''
      : ' Checked ${describeWhen(checkedAt, now)}.';
  SyncStatusText withPending(SyncStatusText t) => unpublished
      ? SyncStatusText(
          notSyncedYet,
          detail: <String>[
            if (!t.problem) lastSynced,
            if (t.problem) t.headline,
            ?t.detail,
          ].join('\n'),
          problem: t.problem,
          pending: !t.problem,
        )
      : t;
  // Before this session's first step: what is known, and since when.
  final SyncStatusText earlier = unpublished
      ? SyncStatusText(notSyncedYet, detail: lastSynced, pending: true)
      : syncedAt == null && idle.syncedBefore
      // Synced by an earlier version, which kept no time: never "not
      // synced yet", and no time is made up.
      ? const SyncStatusText(
          'Synced earlier',
          detail: 'Check now to see whether anything changed since.',
        )
      : syncedAt == null
      ? const SyncStatusText('Not synced yet', pending: true)
      : SyncStatusText(
          'Last synced ${describeWhen(syncedAt, now)}',
          detail: 'Check now to see whether anything changed since.',
        );
  return switch (last) {
    null => earlier,
    SyncChecked(remoteMissing: true) => const SyncStatusText(
      'The synced copy was not found',
      detail:
          'The server no longer holds this vault. Your notes on this device '
          'are safe; nothing was changed.',
      problem: true,
    ),
    SyncChecked(incoming: true) => SyncStatusText(
      unpublished
          ? 'Changes here and on the server'
          : 'New changes are waiting',
      detail:
          '${unpublished ? 'Sync to combine them.' : 'Sync to get them.'}'
          '$checked',
      pending: true,
    ),
    SyncChecked() when unpublished => SyncStatusText(
      notSyncedYet,
      detail: '$lastSynced$checked',
      pending: true,
    ),
    SyncChecked() => SyncStatusText(
      checkedAt == null
          ? 'In sync'
          : 'In sync, checked ${describeWhen(checkedAt, now)}',
      detail: lastSynced,
    ),
    SyncDone(:final SyncReport? report, :final PushOutcome? push) =>
      withPending(switch (push) {
        PushRefused() => const SyncStatusText(
          'The server kept receiving newer changes',
          detail: 'Your changes are kept on this device. Sync again later.',
          problem: true,
        ),
        PushUncertain(:final TransportFailure failure) => SyncStatusText(
          'Not sure the changes arrived',
          detail:
              '${transportFailureText(failure)} The next sync checks '
              'first, and sends them only if they are missing.',
          problem: true,
        ),
        PushNotStarted(failure: final TransportFailure failure) =>
          SyncStatusText(
            'Changes could not be sent',
            detail: transportFailureText(failure),
            problem: true,
          ),
        _ => SyncStatusText(
          synced,
          detail: report == null
              ? 'Nothing changed on either side.'
              : <String>[reportText(report), ?_reportDetail(report)].join('\n'),
        ),
      }),
    RecoveryCompleted(:final SyncReport report) => SyncStatusText(
      reportText(report),
      detail: _reportDetail(report),
    ),
    NothingToRecover() => earlier,
    SyncTransportFailed(diagnosis: final RemoteDiagnosis diagnosis) =>
      withPending(
        SyncStatusText('Sync failed', detail: diagnosis.message, problem: true),
      ),
    SyncTransportFailed(:final TransportFailure failure) => withPending(
      SyncStatusText(
        'Sync failed',
        detail: transportFailureText(failure),
        problem: true,
      ),
    ),
    SyncReconnected(:final List<String> review) => _reviewText(review),
    SyncCancelled() => withPending(
      const SyncStatusText(
        'Sync was cancelled',
        detail: 'Nothing on this device was changed by it.',
      ),
    ),
    SyncNeedsConfirmation() => const SyncStatusText(
      'Sync is waiting for your confirmation',
      problem: true,
    ),
    SyncWaiting(:final String reason) => SyncStatusText(
      'Sync is waiting',
      detail: reason,
      problem: true,
    ),
    SyncBlocked(:final List<String> paths, reason: BlockReason.copyNameTaken) =>
      SyncStatusText(
        'A conflict copy could not be created',
        detail:
            'Another file already has its name: ${paths.join(', ')}. '
            'Rename or move that file, then choose Retry. Nothing was '
            'changed, and every version is kept.',
        problem: true,
      ),
    SyncBlocked(:final List<String> paths) => SyncStatusText(
      'Sync stopped: files were changed by another program',
      detail:
          '${paths.join(', ')}\nSync\'s own changes were undone and both '
          'versions are kept. Choose Retry to sync from the files as they '
          'are now.',
      problem: true,
    ),
    SyncInconsistent(:final String reason) => SyncStatusText(
      'Sync stopped: the sync history changed unexpectedly',
      detail: reason,
      problem: true,
    ),
    SyncRecoveryFailed(:final String reason) => SyncStatusText(
      'An interrupted sync could not be recovered automatically',
      detail: '$reason\nYour notes are left as they are.',
      problem: true,
    ),
    SyncNotStarted(:final SyncStopReason reason, :final Object? detail) =>
      switch (reason) {
        SyncStopReason.notReady => SyncStatusText(
          'Sync is not ready',
          detail: _readinessText(detail),
          problem: true,
        ),
        SyncStopReason.historyNotIntact ||
        SyncStopReason.noCommonHistory => const SyncStatusText(
          'Sync history on this device was reset',
          detail:
              'Reconnect sync to compare this vault with the synced copy. '
              'Nothing is deleted or overwritten without asking.',
          problem: true,
        ),
        SyncStopReason.noHistory => const SyncStatusText(
          'The synced copy has nothing yet',
          problem: true,
        ),
        SyncStopReason.reconnectReview => _reviewText(
          detail is List<String> ? detail : const <String>[],
        ),
        SyncStopReason.changedOnBothSides ||
        SyncStopReason.changedMeanwhile => const SyncStatusText(
          'Files changed while syncing',
          detail: 'Nothing was lost. Sync again.',
        ),
        SyncStopReason.remoteAccess => _accessText(detail),
      },
  };
}

SyncStatusText _accessText(Object? detail) {
  final RemoteAccessBlocked? blocked = detail is RemoteAccessBlocked
      ? detail
      : null;
  final String who = blocked?.providerName ?? 'the sync service';
  final String title = switch (blocked?.problem) {
    RemoteAccessProblem.notConfigured =>
      'Sync with $who is not available in this build',
    RemoteAccessProblem.hostedTransportOff =>
      'Sync with $who is off on this device',
    RemoteAccessProblem.notConnected => '$who is not connected on this device',
    RemoteAccessProblem.reconnectRequired => 'Reconnect $who to sync',
    RemoteAccessProblem.unavailable || null => '$who could not be reached',
  };
  return SyncStatusText(
    title,
    detail: <String>[
      if (blocked != null && blocked.message.isNotEmpty) blocked.message,
      'Your notes on this device are not affected.',
    ].join('\n'),
    problem: true,
  );
}

SyncStatusText _reviewText(List<String> review) => SyncStatusText(
  'Sync reconnected: ${_count(review.length, 'file')} to review',
  detail:
      'These files are on only one side, and without the lost history it '
      'is not known whether they were added on one side or deleted on the '
      'other. Keep or remove each, then sync. Nothing is sent until then.',
  problem: true,
);

/// The sync status of one vault for its views, and its actions.
class SyncStatusController extends ChangeNotifier {
  SyncStatusController(this.sync) {
    _subscription = sync.changes.listen((_) => notifyListeners());
  }

  final SyncControls sync;
  late final StreamSubscription<SyncActivity> _subscription;

  SyncActivity get activity => sync.activity;
  SyncStatusText get text => syncStatusText(activity);

  bool get running => activity is SyncRunning;

  /// Whether Cancel can take effect now; false once the push started.
  bool get canCancel => switch (activity) {
    final SyncRunning r => r.canCancel,
    SyncIdle() => false,
  };

  /// Whether the last step left a blocked record to retry.
  bool get canRetry => switch (activity) {
    SyncIdle(last: SyncBlocked()) => true,
    _ => false,
  };

  /// Whether the last step found the history reset: Reconnect sync.
  bool get canReconnect => switch (activity) {
    SyncIdle(
      last: SyncNotStarted(
        reason: SyncStopReason.historyNotIntact ||
            SyncStopReason.noCommonHistory,
      ),
    ) =>
      true,
    _ => false,
  };

  /// The files to keep or remove after reconnect, or null.
  List<String>? get review => switch (activity) {
    SyncIdle(last: SyncReconnected(:final List<String> review)) => review,
    SyncIdle(
      last: SyncNotStarted(
        reason: SyncStopReason.reconnectReview,
        detail: final List<String> review,
      ),
    ) =>
      review,
    _ => null,
  };

  Future<SyncOutcome> reconnect() => sync.reconnect();

  /// Ends the review: removes [remove], keeps the rest, then syncs.
  Future<SyncOutcome> finishReview(Set<String> remove) async {
    await sync.finishReconnect(remove);
    return sync.sync();
  }

  /// The deletion awaiting the user's yes, if the last step asked.
  SyncNeedsConfirmation? get confirmation => switch (activity) {
    SyncIdle(last: final SyncNeedsConfirmation c) => c,
    _ => null,
  };

  Future<SyncOutcome> syncNow({bool massDeletionConfirmed = false}) =>
      sync.sync(massDeletionConfirmed: massDeletionConfirmed);

  /// Check now: compares both sides; sends, merges, and changes nothing.
  Future<SyncOutcome> checkNow() => sync.check();

  bool cancel() => sync.cancel();

  Future<SyncOutcome> retry() async {
    await sync.retryBlocked();
    return sync.sync();
  }

  @override
  void dispose() {
    unawaited(_subscription.cancel());
    super.dispose();
  }
}
