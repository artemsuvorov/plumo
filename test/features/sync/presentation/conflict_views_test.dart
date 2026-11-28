import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plumo/features/sync/application/conflict_state.dart';
import 'package:plumo/features/sync/application/sync_step.dart';
import 'package:plumo/features/sync/domain/conflict_data.dart';
import 'package:plumo/features/sync/domain/conflict_resolution.dart';
import 'package:plumo/features/sync/presentation/conflict_views.dart';

import '../../../support/plumo_test_theme.dart';

Uint8List _b(String s) => Uint8List.fromList(utf8.encode(s));

const String _vault = '0f8e2c1a-6b9d-4e3f-a1c2-7d5e9b3a4c10';

/// The conflict views' contract (doc 16; ADR-018, sections 2, 7, and 8;
/// owner, 2026-11-28): labels by origin only where this device detected
/// the conflict, neutral elsewhere; no version preselected; every choice;
/// the resolved lists and restore.
void main() {
  final ConflictWrites both = conflictWritesOf(
    vaultId: _vault,
    kind: ConflictKind.bothModified,
    basePath: 'Plan.md',
    baseBytes: _b('base\n'),
    a: (op: SideOp.modified, path: 'Plan.md', bytes: _b('mine\n')),
    b: (op: SideOp.modified, path: 'Plan.md', bytes: _b('theirs\n')),
  );
  final ConflictWrites deleted = conflictWritesOf(
    vaultId: _vault,
    kind: ConflictKind.deleteVsEdit,
    basePath: 'Gone.md',
    baseBytes: _b('base\n'),
    a: (op: SideOp.deleted, path: null, bytes: null),
    b: (op: SideOp.modified, path: 'Gone.md', bytes: _b('edited\n')),
  );
  final String mineHash = contentHash(_b('mine\n'));
  final String theirsHash = contentHash(_b('theirs\n'));

  late List<(String, ResolutionPlan)> resolved;
  late List<(String, Uint8List)> restored;

  ConflictsController controller({
    Map<String, String> local = const <String, String>{},
    List<ResolutionEvent> events = const <ResolutionEvent>[],
    List<ConflictRecord>? records,
  }) {
    final Map<String, Uint8List> objects = <String, Uint8List>{
      ...both.objects,
      ...deleted.objects,
    };
    return ConflictsController(
      load: () async => ConflictState(
        records: records ?? <ConflictRecord>[both.record, deleted.record],
        resolved: const <String>{},
        events: events,
      ),
      localVersions: () async => local,
      readObject: (String hash) async => objects[hash],
      readFile: (String path) async => null,
      resolve: (String id, ResolutionPlan plan) async {
        resolved.add((id, plan));
        return const SyncDone();
      },
      restore: (String path, Uint8List bytes) async =>
          restored.add((path, bytes)),
      now: () => DateTime.utc(2026, 11, 28),
    );
  }

  setUp(() {
    resolved = <(String, ResolutionPlan)>[];
    restored = <(String, Uint8List)>[];
  });

  Future<void> pumpPage(WidgetTester tester, ConflictsController c) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: plumoTestTheme,
        home: Scaffold(body: ConflictsPage(controller: c)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openConflict(WidgetTester tester, ConflictRecord r) async {
    await tester.tap(find.byKey(ValueKey<String>('conflict ${r.conflictId}')));
    await tester.pumpAndSettle();
  }

  group('labels (owner, 2026-11-28)', () {
    test('by origin only with the detecting device\'s context', () {
      expect(
        versionLabelsOf(both.record, localVersion: mineHash),
        <String, VersionLabel>{
          mineHash: VersionLabel.thisDevice,
          theirsHash: VersionLabel.otherDevice,
        },
      );
    });

    test('neutral on a receiving device, ordered by hash', () {
      final Map<String, VersionLabel> labels = versionLabelsOf(both.record);
      final List<String> byHash = <String>[mineHash, theirsHash]..sort();
      expect(labels[byHash.first], VersionLabel.version1);
      expect(labels[byHash.last], VersionLabel.version2);
    });

    test('neutral when the context does not match the conflict', () {
      expect(
        versionLabelsOf(both.record, localVersion: 'f' * 64).values,
        <VersionLabel>[VersionLabel.version1, VersionLabel.version2],
      );
    });

    test('the detecting device whose side was the deletion', () {
      expect(
        versionLabelsOf(deleted.record, localVersion: '').values.single,
        VersionLabel.otherDevice,
      );
    });
  });

  testWidgets('the list says why each conflict needs a choice', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester, controller());

    expect(find.text('Plan.md'), findsOneWidget);
    expect(find.text('Changed on two devices'), findsOneWidget);
    expect(
      find.text('Deleted on one device, changed on the other'),
      findsOneWidget,
    );
  });

  testWidgets('a receiving device shows Version 1 and Version 2, with no '
      'version preselected', (WidgetTester tester) async {
    await pumpPage(tester, controller());
    await openConflict(tester, both.record);

    expect(find.text('Version 1'), findsOneWidget);
    expect(find.text('Version 2'), findsOneWidget);
    expect(find.textContaining("This device's"), findsNothing);
    // Every keep choice is equal: no filled (primary) button among them.
    expect(find.byType(FilledButton), findsNothing);
    expect(find.text('Keep version 1'), findsOneWidget);
    expect(find.text('Keep version 2'), findsOneWidget);
  });

  testWidgets('the detecting device labels by origin, and keeping a '
      'version resolves with its bytes', (WidgetTester tester) async {
    await pumpPage(
      tester,
      controller(local: <String, String>{both.record.conflictId: mineHash}),
    );
    await openConflict(tester, both.record);

    expect(find.text("This device's version"), findsOneWidget);
    expect(find.text("The other device's version"), findsOneWidget);
    await tester.tap(find.text("Keep the other device's version"));
    await tester.pumpAndSettle();

    final (String id, ResolutionPlan plan) = resolved.single;
    expect(id, both.record.conflictId);
    expect(plan.choice, ResolutionChoice.keepVersion);
    expect(plan.outcome['Plan.md'], _b('theirs\n'));
    expect(plan.outcome[both.record.copy!.path], isNull);
    expect(find.byType(ConflictResolutionView), findsNothing, reason: 'back');
  });

  testWidgets('a merged result starts empty and can start from a version', (
    WidgetTester tester,
  ) async {
    await pumpPage(tester, controller());
    await openConflict(tester, both.record);

    await tester.tap(find.text('Edit a merged result'));
    await tester.pumpAndSettle();
    final Finder field = find.byKey(const ValueKey<String>('merged text'));
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await tester.tap(find.text('Start from version 1'));
    await tester.enterText(field, 'mine and theirs\n');
    await tester.tap(find.text('Use this'));
    await tester.pumpAndSettle();

    expect(resolved.single.$2.choice, ResolutionChoice.merged);
    expect(resolved.single.$2.outcome['Plan.md'], _b('mine and theirs\n'));
  });

  testWidgets('keeping both names the other note', (WidgetTester tester) async {
    await pumpPage(tester, controller());
    await openConflict(tester, both.record);

    await tester.tap(find.text('Keep both as separate notes'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('copy name')),
      'Plan, other.md',
    );
    await tester.tap(find.text('Keep both').last);
    await tester.pumpAndSettle();

    final ResolutionPlan plan = resolved.single.$2;
    expect(plan.choice, ResolutionChoice.keepBoth);
    expect(
      plan.outcome.keys,
      containsAll(<String>[both.record.copy!.path!, 'Plan, other.md']),
    );
  });

  testWidgets('delete vs. edit: keep the edit, or accept the deletion after '
      'a confirmation', (WidgetTester tester) async {
    await pumpPage(tester, controller());
    await openConflict(tester, deleted.record);

    expect(find.text('Keep the edit'), findsOneWidget);
    await tester.tap(find.text('Accept the deletion'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(resolved, isEmpty);

    await tester.tap(find.text('Accept the deletion'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(resolved.single.$2.choice, ResolutionChoice.acceptDelete);
  });

  testWidgets('recently resolved: 90 days, an uncertain date flagged, and '
      'every removed version restorable', (WidgetTester tester) async {
    ResolutionEvent at(DateTime t, String path) => ResolutionEvent(
      conflictId: both.record.conflictId,
      choice: ResolutionChoice.keepVersion,
      kept: <FileRef>[(path: path, hash: mineHash)],
      removed: <FileRef>[(path: path, hash: theirsHash)],
      resolvedAt: t,
    );
    await pumpPage(
      tester,
      controller(
        records: const <ConflictRecord>[],
        events: <ResolutionEvent>[
          at(DateTime.utc(2026, 11, 20), 'Recent.md'),
          at(DateTime.utc(2026, 1, 1), 'Old.md'),
          at(DateTime.utc(2026, 12, 25), 'Future.md'),
        ],
      ),
    );

    expect(find.text('Recent.md'), findsOneWidget);
    expect(find.text('Old.md'), findsNothing);
    expect(find.textContaining('(date uncertain)'), findsOneWidget);
    await tester.tap(find.text('Show all'));
    await tester.pumpAndSettle();
    expect(find.text('Old.md'), findsOneWidget);

    await tester.tap(find.text('Recent.md'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restore as a new note'));
    await tester.pumpAndSettle();
    expect(restored.single.$1, 'Recent (restored).md');
    expect(restored.single.$2, _b('theirs\n'));
  });

  group('marks', () {
    final ConflictState state = ConflictState(
      records: <ConflictRecord>[both.record],
      resolved: const <String>{},
    );

    test('the note and its copy are marked; other notes are not', () {
      expect(conflictMarkOf(state, 'Plan.md'), ConflictMark.conflicted);
      expect(conflictMarkOf(state, both.record.copy!.path!), ConflictMark.copy);
      expect(conflictMarkOf(state, 'Other.md'), isNull);
    });

    test('once resolved, the note is ordinary; a copy left behind stays a '
        'copy', () {
      final ConflictState done = ConflictState(
        records: <ConflictRecord>[both.record],
        resolved: <String>{both.record.conflictId},
      );
      expect(conflictMarkOf(done, 'Plan.md'), isNull);
      expect(conflictMarkOf(done, both.record.copy!.path!), ConflictMark.copy);
    });

    testWidgets('the banner says the note stays editable and offers to '
        'resolve', (WidgetTester tester) async {
      int resolves = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: plumoTestTheme,
          home: Scaffold(
            body: ConflictBanner(
              record: both.record,
              mark: ConflictMark.conflicted,
              onResolve: () => resolves++,
            ),
          ),
        ),
      );

      expect(find.textContaining('You can keep editing'), findsOneWidget);
      await tester.tap(find.text('Resolve'));
      expect(resolves, 1);
    });
  });
}
