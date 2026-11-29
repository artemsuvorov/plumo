import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/application/vault_sync.dart';
import 'package:plumo/features/sync/domain/mass_deletion.dart';
import 'package:plumo/features/sync/domain/remote_transport.dart';
import 'package:plumo/features/sync/domain/sync_record.dart';
import 'package:plumo/features/sync/presentation/sync_bar.dart';
import 'package:plumo/features/sync/presentation/sync_status.dart';

import '../../../support/plumo_test_theme.dart';

import 'package:plumo/features/vaults/domain/vault.dart';
import 'package:plumo/features/sync/presentation/sync_panel.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';
import 'package:plumo/features/sync/domain/sync_binding.dart';
import 'package:plumo/features/sync/application/sync_safety.dart';

final class _FakeSync implements SyncControls {
  final StreamController<SyncActivity> _changes =
      StreamController<SyncActivity>.broadcast(sync: true);
  SyncActivity _activity = const SyncIdle();
  final List<bool> syncs = <bool>[];
  int cancels = 0;
  int retries = 0;
  SyncOutcome next = const SyncDone();

  void set(SyncActivity a) {
    _activity = a;
    _changes.add(a);
  }

  @override
  SyncActivity get activity => _activity;

  @override
  Stream<SyncActivity> get changes => _changes.stream;

  @override
  Future<SyncOutcome> sync({bool massDeletionConfirmed = false}) async {
    syncs.add(massDeletionConfirmed);
    final SyncOutcome outcome = massDeletionConfirmed ? const SyncDone() : next;
    set(SyncIdle(last: outcome));
    return outcome;
  }

  int checks = 0;

  @override
  Future<SyncOutcome> check() async {
    checks++;
    const SyncOutcome outcome = SyncChecked(
      localChanges: false,
      unpublished: false,
      incoming: true,
    );
    set(const SyncIdle(last: outcome));
    return outcome;
  }

  @override
  bool cancel() {
    cancels++;
    return true;
  }

  @override
  Future<void> retryBlocked() async => retries++;

  int reconnects = 0;
  final List<Set<String>> finished = <Set<String>>[];

  @override
  Future<SyncOutcome> reconnect() async {
    reconnects++;
    const SyncOutcome outcome = SyncReconnected(null, <String>[
      'Only here.md',
      'Only there.md',
    ]);
    set(const SyncIdle(last: outcome));
    return outcome;
  }

  @override
  Future<void> finishReconnect(Set<String> remove) async =>
      finished.add(remove);
}

SyncReport _report({
  List<String> added = const <String>[],
  List<String> conflicts = const <String>[],
  bool afterInterruption = false,
}) => SyncReport(
  stepId: 's',
  added: added,
  changed: const <String>[],
  deleted: const <String>[],
  offers: const <String, String>{},
  conflicts: conflicts,
  completedAfterInterruption: afterInterruption,
);

/// The sync status and its actions (M6, slice 11): every outcome in words,
/// the six failure kinds told apart, and Cancel unavailable, with the
/// reason, once sending has started (owner, 2026-11-25).
void main() {
  group('the words', () {
    test('the six failure kinds are told apart', () {
      final Set<String> texts = <String>{
        for (final TransportFailureKind k in <TransportFailureKind>[
          TransportFailureKind.offline,
          TransportFailureKind.connection,
          TransportFailureKind.authentication,
          TransportFailureKind.tls,
          TransportFailureKind.disk,
        ])
          syncStatusText(
            SyncIdle(last: SyncTransportFailed(TransportFailure(k, 'x'))),
          ).detail!,
        syncStatusText(
          const SyncIdle(last: SyncDone(push: PushRefused('moved'))),
        ).headline,
      };
      expect(texts, hasLength(6));
    });

    test('a push that started cannot be cancelled, and says so', () {
      final SyncStatusText t = syncStatusText(
        const SyncRunning(pushStarted: true),
      );
      expect(t.detail, pushNotCancellable);
      expect(const SyncRunning(pushStarted: true).canCancel, isFalse);
      expect(const SyncRunning().canCancel, isTrue);
    });

    // Truthful, timestamped statuses (owner, 2026-11-29): never "Up to
    // date", always when it was true.
    group('times', () {
      final DateTime now = DateTime(2026, 11, 29, 15, 30);
      final SyncTimes times = SyncTimes(
        syncedAt: DateTime(2026, 11, 29, 10, 42).toUtc(),
        checkedAt: DateTime(2026, 11, 29, 15, 5).toUtc(),
      );

      test('when is said in local time, never relative', () {
        expect(describeWhen(DateTime(2026, 11, 29, 9, 5), now), 'at 09:05');
        expect(
          describeWhen(DateTime(2026, 11, 28, 23, 59), now),
          'yesterday at 23:59',
        );
        expect(
          describeWhen(DateTime(2026, 3, 2, 8, 0), now),
          'on 2 Mar at 08:00',
        );
        expect(
          describeWhen(DateTime(2025, 3, 2, 8, 0), now),
          'on 2 Mar 2025 at 08:00',
        );
      });

      test('a sync says when it synced', () {
        expect(
          syncStatusText(
            SyncIdle(last: const SyncDone(), times: times),
            now: now,
          ).headline,
          'Synced at 10:42',
        );
      });

      test('a check in sync says when it checked', () {
        final SyncStatusText t = syncStatusText(
          SyncIdle(
            last: const SyncChecked(
              localChanges: false,
              unpublished: false,
              incoming: false,
            ),
            times: times,
          ),
          now: now,
        );
        expect(t.headline, 'In sync, checked at 15:05');
        expect(t.detail, 'Last synced at 10:42.');
      });

      test('edits here say since when nothing was synced', () {
        final SyncStatusText t = syncStatusText(
          SyncIdle(last: const SyncDone(), localChanges: true, times: times),
          now: now,
        );
        expect(t.headline, notSyncedYet);
        expect(t.detail, contains('Last synced at 10:42.'));
      });

      test('after a restart, only what is known, and since when', () {
        expect(
          syncStatusText(SyncIdle(times: times), now: now).headline,
          'Last synced at 10:42',
        );
        expect(
          syncStatusText(const SyncIdle(), now: now).headline,
          'Not synced yet',
        );
        // Synced by a version that kept no time: no time is made up.
        expect(
          syncStatusText(const SyncIdle(syncedBefore: true), now: now).headline,
          'Synced earlier',
        );
        expect(
          syncStatusText(
            SyncIdle(
              last: const SyncChecked(
                localChanges: false,
                unpublished: false,
                incoming: false,
              ),
              times: SyncTimes(checkedAt: times.checkedAt),
              syncedBefore: true,
            ),
            now: now,
          ).detail,
          'Synced earlier; that time was not kept.',
        );
      });

      test('changes on both sides are named', () {
        expect(
          syncStatusText(
            SyncIdle(
              last: const SyncChecked(
                localChanges: true,
                unpublished: false,
                incoming: true,
              ),
              localChanges: true,
              times: times,
            ),
            now: now,
          ).headline,
          'Changes here and on the server',
        );
      });
    });

    test('changes not synced yet, whatever the last outcome', () {
      expect(
        syncStatusText(const SyncIdle(last: SyncCancelled(), unpublished: true))
            .headline,
        'Changes not synced yet',
      );
    });

    test('an interrupted sync that was completed is reported', () {
      final SyncStatusText t = syncStatusText(
        SyncIdle(
          last: RecoveryCompleted(
            _report(added: <String>['A.md'], afterInterruption: true),
          ),
        ),
      );
      expect(t.headline, 'Synced: 1 file added');
      expect(t.detail, contains('An interrupted sync was completed.'));
    });

    test('a taken copy name says which file to rename', () {
      final SyncStatusText t = syncStatusText(
        const SyncIdle(
          last: SyncBlocked(<String>[
            'Plan (conflict 0123456789ab).md',
          ], reason: BlockReason.copyNameTaken),
        ),
      );
      expect(t.problem, isTrue);
      expect(t.detail, contains('Plan (conflict 0123456789ab).md'));
      expect(t.detail, contains('Retry'));
    });

    test('an uncertain push is checked first, never resent blindly', () {
      expect(
        syncStatusText(
          const SyncIdle(
            last: SyncDone(
              push: PushUncertain(
                TransportFailure(TransportFailureKind.connection, 'reset'),
              ),
            ),
          ),
        ).detail,
        contains('checks first'),
      );
    });
  });

  group('the bar', () {
    late _FakeSync fake;
    late SyncStatusController status;

    setUp(() {
      fake = _FakeSync();
      status = SyncStatusController(fake);
    });

    tearDown(() => status.dispose());

    Future<void> pump(WidgetTester tester, {int conflicts = 0}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: plumoTestTheme,
          home: Scaffold(
            body: SyncBar(
              status: status,
              conflicts: conflicts,
              onOpenConflicts: () {},
            ),
          ),
        ),
      );
    }

    testWidgets('Sync runs a step', (WidgetTester tester) async {
      await pump(tester);
      await tester.tap(find.text('Sync now'));
      await tester.pumpAndSettle();

      expect(fake.syncs, <bool>[false]);
      expect(find.text('Synced'), findsOneWidget);
    });

    testWidgets('when it was true is always shown; Sync now stands out only '
        'when something waits', (WidgetTester tester) async {
      await pump(tester);
      fake.set(
        SyncIdle(
          last: const SyncDone(),
          times: SyncTimes(syncedAt: DateTime.now().toUtc()),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('sync detail')), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Sync now'), findsNothing);
      fake.set(const SyncIdle(last: SyncDone(), localChanges: true));
      await tester.pump();
      expect(find.text(notSyncedYet), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Sync now'), findsOneWidget);
    });

    testWidgets('Check now compares only, and says what is waiting', (
      WidgetTester tester,
    ) async {
      await pump(tester);
      await tester.tap(find.text('Check now'));
      await tester.pumpAndSettle();
      expect(fake.checks, 1);
      expect(fake.syncs, isEmpty, reason: 'a check never syncs');
      expect(find.text('New changes are waiting'), findsOneWidget);
    });

    testWidgets('while fetching, Cancel works', (WidgetTester tester) async {
      await pump(tester);
      fake.set(const SyncRunning());
      await tester.pump();

      expect(find.text('Sync now'), findsNothing);
      await tester.tap(find.text('Cancel'));
      expect(fake.cancels, 1);
    });

    testWidgets('once sending started, Cancel is shown unavailable with '
        'the reason', (WidgetTester tester) async {
      await pump(tester);
      fake.set(const SyncRunning(pushStarted: true));
      await tester.pump();

      final TextButton cancel = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Cancel'),
      );
      expect(cancel.onPressed, isNull);
      final Tooltip why = tester.widget<Tooltip>(
        find.ancestor(
          of: find.widgetWithText(TextButton, 'Cancel'),
          matching: find.byType(Tooltip),
        ),
      );
      expect(why.message, pushNotCancellable);
      expect(find.text('Sending changes...'), findsOneWidget);
    });

    testWidgets('a blocked step offers Retry', (WidgetTester tester) async {
      fake.next = const SyncBlocked(<String>[
        'x.md',
      ], reason: BlockReason.copyNameTaken);
      await pump(tester);
      await tester.tap(find.text('Sync now'));
      await tester.pumpAndSettle();

      expect(find.textContaining('could not be created'), findsWidgets);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(fake.retries, 1);
      expect(fake.syncs, <bool>[false, false]);
    });

    testWidgets('a mass deletion asks first; keeping is the default', (
      WidgetTester tester,
    ) async {
      fake.next = const SyncNeedsConfirmation(
        MassDeletion(deleted: <String>['a.md', 'b.md'], tracked: 3),
      );
      await pump(tester);
      await tester.tap(find.text('Sync now'));
      await tester.pumpAndSettle();
      expect(find.textContaining('delete 2 of 3 notes'), findsOneWidget);

      await tester.tap(find.text('Keep the notes'));
      await tester.pumpAndSettle();
      expect(fake.syncs, <bool>[false]);

      await tester.tap(find.text('Sync now'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete them'));
      await tester.pumpAndSettle();
      expect(fake.syncs, <bool>[false, false, true]);
    });

    testWidgets('a reset history offers Reconnect, then a review where '
        'every file is kept unless removed', (WidgetTester tester) async {
      fake.next = const SyncNotStarted(SyncStopReason.historyNotIntact);
      await pump(tester);
      await tester.tap(find.text('Sync now'));
      await tester.pumpAndSettle();
      expect(find.text('Sync history on this device was reset'), findsOne);

      await tester.tap(find.text('Reconnect sync'));
      await tester.pumpAndSettle();
      expect(fake.reconnects, 1);
      expect(find.textContaining('2 files to review'), findsOneWidget);

      await tester.tap(find.text('Review files'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('keep Only there.md')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('Remove 1 file?'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Remove'));
      await tester.pumpAndSettle();

      expect(fake.finished.single, <String>{'Only there.md'});
      expect(fake.syncs.last, isFalse, reason: 'then it syncs');
    });

    testWidgets('conflicts that need a choice are shown', (
      WidgetTester tester,
    ) async {
      await pump(tester, conflicts: 2);
      expect(find.text('2 conflicts need a choice'), findsOneWidget);
    });
  });

  testWidgets('Relink shows what it changes, and a mass deletion plainly', (
    WidgetTester tester,
  ) async {
    final RelinkPreview preview = RelinkPreview(
      binding: SyncBinding(
        bindingId: StableVaultId.generate().value,
        vault: const VaultId('00000000000000000000000000000001'),
        vaultId: StableVaultId.generate(),
      ),
      candidate: const VaultId('00000000000000000000000000000002'),
      added: const <String>['a.md'],
      changed: const <String>[],
      missing: const <String>['b.md', 'c.md'],
      massDeletion: const MassDeletion(
        deleted: <String>['b.md', 'c.md'],
        tracked: 3,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: Scaffold(body: RelinkDialog(preview: preview)),
      ),
    );

    expect(find.textContaining('1 note added'), findsOneWidget);
    expect(find.textContaining('2 notes missing'), findsOneWidget);
    expect(find.text('Relink and delete them'), findsOneWidget);
  });

  test('a report with conflicts says they need a choice', () {
    expect(
      syncStatusText(
        SyncIdle(
          last: SyncDone(report: _report(conflicts: <String>['c'])),
        ),
      ).detail,
      contains('1 conflict need a choice'),
    );
  });
}
