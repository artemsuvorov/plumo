import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/data_root/domain/data_root_records.dart';

final RootId _a = RootId('0123456789abcdef0123456789abcdef');
final RootId _b = RootId('fedcba9876543210fedcba9876543210');
final MoveId _move = MoveId('00112233445566778899aabbccddeeff');
final DateTime _t = DateTime.utc(2026, 11, 28, 9, 30, 15, 250);

/// A Windows path with a space, Cyrillic, and a supplementary character.
const String _custom =
    r'D:\Plumo Data\'
    '\u{417}\u{430}\u{43C}\u{1D49C}';
const String _standard = r'C:\Users\U\AppData\Local\Plumo\Data';

RootMove _moveIn(MoveState state) => RootMove(
  id: _move,
  state: state,
  source: RootLocation(path: _standard, rootId: _a),
  destination: RootLocation(path: _custom, rootId: _b),
  startedAt: _t,
);

/// The bootstrap consistent with [state]: it names the root in use.
Bootstrap _bootstrapIn(MoveState state) => Bootstrap(
  mode: state.usesDestination ? RootMode.custom : RootMode.standard,
  customPath: state.usesDestination ? _custom : null,
  rootId: state.usesDestination ? _b : _a,
  move: _moveIn(state),
);

Matcher _unreadable = throwsA(isA<DataRootRecordUnreadable>());

void main() {
  group('identifiers', () {
    test('are 32 lowercase hex digits, random, and checked', () {
      final RootId one = RootId.generate();
      final RootId two = RootId.generate();
      expect(one.value, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(one, isNot(two));
      expect(RootId.generate(Random(1)), RootId.generate(Random(1)));
      expect(MoveId.generate().value, hasLength(32));
      for (final String bad in <String>[
        '',
        '0123',
        '0123456789ABCDEF0123456789ABCDEF',
        '0123456789abcdef0123456789abcdeg',
        ' 0123456789abcdef0123456789abcde',
      ]) {
        expect(() => RootId(bad), throwsArgumentError, reason: bad);
        expect(() => MoveId(bad), throwsArgumentError, reason: bad);
      }
    });
  });

  group('the bootstrap', () {
    test('round-trips a standard and a custom root', () {
      for (final Bootstrap bootstrap in <Bootstrap>[
        Bootstrap(mode: RootMode.standard, rootId: _a),
        Bootstrap(mode: RootMode.custom, customPath: _custom, rootId: _b),
      ]) {
        expect(Bootstrap.fromJson(bootstrap.toJson()), bootstrap);
      }
      expect(
        Bootstrap(mode: RootMode.standard, rootId: _a).toJson(),
        <String, Object?>{'version': 1, 'mode': 'default', 'rootId': _a.value},
      );
    });

    test('round-trips a move in every state, paths kept exactly', () {
      for (final MoveState state in MoveState.values) {
        final Bootstrap bootstrap = _bootstrapIn(state);
        final Bootstrap read = Bootstrap.fromJson(bootstrap.toJson());
        expect(read, bootstrap, reason: state.json);
        expect(read.move!.destination.path, _custom);
        expect(read.move!.startedAt, _t);
      }
    });

    test('names the root in use for the state of its move', () {
      for (final MoveState state in MoveState.values) {
        // The other root's ID contradicts the state.
        expect(
          () => Bootstrap(
            mode: RootMode.standard,
            rootId: state.usesDestination ? _a : _b,
            move: _moveIn(state),
          ),
          throwsArgumentError,
          reason: state.json,
        );
      }
      expect(MoveState.copying.usesDestination, isFalse);
      expect(MoveState.switched.usesDestination, isTrue);
      expect(MoveState.complete.usesDestination, isTrue);
      expect(MoveState.rollingBack.usesDestination, isFalse);
    });

    test('has a path exactly when its root is custom', () {
      expect(
        () => Bootstrap(mode: RootMode.custom, rootId: _a),
        throwsArgumentError,
      );
      expect(
        () =>
            Bootstrap(mode: RootMode.standard, customPath: _custom, rootId: _a),
        throwsArgumentError,
      );
      expect(
        () => Bootstrap(mode: RootMode.custom, customPath: '', rootId: _a),
        throwsArgumentError,
      );
    });

    test('a move needs a new root ID and another folder', () {
      expect(
        () => RootMove(
          id: _move,
          state: MoveState.copying,
          source: RootLocation(path: _standard, rootId: _a),
          destination: RootLocation(path: _custom, rootId: _a),
          startedAt: _t,
        ),
        throwsArgumentError,
      );
      expect(
        () => RootMove(
          id: _move,
          state: MoveState.copying,
          source: RootLocation(path: _custom, rootId: _a),
          destination: RootLocation(path: _custom, rootId: _b),
          startedAt: _t,
        ),
        throwsArgumentError,
      );
      expect(() => RootLocation(path: '', rootId: _a), throwsArgumentError);
    });

    test('a move goes on in its next state with everything else kept', () {
      final RootMove next = _moveIn(MoveState.copying)
          .withState(MoveState.switched);
      expect(next, _moveIn(MoveState.switched));
    });

    test('from a newer Plumo is refused, not read as far as it goes', () {
      final Map<String, Object?> json = Bootstrap(
        mode: RootMode.standard,
        rootId: _a,
      ).toJson()..['version'] = 2;
      expect(
        () => Bootstrap.fromJson(json),
        throwsA(
          isA<DataRootRecordFromNewerVersion>().having(
            (DataRootRecordFromNewerVersion e) => e.version,
            'version',
            2,
          ),
        ),
      );
    });

    test('is unreadable when malformed or contradictory', () {
      Map<String, Object?> valid() => _bootstrapIn(MoveState.copying).toJson();
      final List<(String, Object?)> cases = <(String, Object?)>[
        ('not an object', <Object?>[1, 2]),
        ('null', null),
        ('no version', valid()..remove('version')),
        ('version 0', valid()..['version'] = 0),
        ('version as text', valid()..['version'] = '1'),
        ('unknown mode', valid()..['mode'] = 'portable'),
        ('no root ID', valid()..remove('rootId')),
        ('a bad root ID', valid()..['rootId'] = 'not-an-id'),
        ('custom without a path', valid()..['mode'] = 'custom'),
        ('a path that is a number', valid()..['customPath'] = 7),
        (
          'an unknown move state',
          valid()
            ..['move'] = <String, Object?>{
              ...(valid()['move']! as Map<String, Object?>),
              'state': 'paused',
            },
        ),
        (
          'a local start time',
          valid()
            ..['move'] = <String, Object?>{
              ...(valid()['move']! as Map<String, Object?>),
              'startedAt': '2026-11-28T09:30:15',
            },
        ),
        (
          'a move that names the wrong root in use',
          valid()..['rootId'] = _b.value,
        ),
        ('a move that is not an object', valid()..['move'] = 'copying'),
      ];
      for (final (String why, Object? json) in cases) {
        expect(() => Bootstrap.fromJson(json), _unreadable, reason: why);
      }
    });

    test('ignores fields it does not know', () {
      final Map<String, Object?> json = Bootstrap(
        mode: RootMode.standard,
        rootId: _a,
      ).toJson()..['note'] = 'added by hand';
      expect(Bootstrap.fromJson(json).rootId, _a);
    });
  });

  group('the marker', () {
    test('round-trips an active and a retired root', () {
      final DataRootMarker active = DataRootMarker(rootId: _a, createdAt: _t);
      expect(DataRootMarker.fromJson(active.toJson()), active);
      final DataRootMarker retired = active.retiredFor(_b);
      expect(retired.state, MarkerState.retired);
      expect(retired.successor, _b);
      expect(retired.rootId, _a);
      expect(DataRootMarker.fromJson(retired.toJson()), retired);
    });

    test('names a successor exactly when retired', () {
      expect(
        () => DataRootMarker(
          rootId: _a,
          createdAt: _t,
          state: MarkerState.retired,
        ),
        throwsArgumentError,
      );
      expect(
        () => DataRootMarker(rootId: _a, createdAt: _t, successor: _b),
        throwsArgumentError,
      );
      final Map<String, Object?> json = DataRootMarker(
        rootId: _a,
        createdAt: _t,
      ).toJson()..['state'] = 'retired';
      expect(() => DataRootMarker.fromJson(json), _unreadable);
    });

    test('from a newer Plumo is refused; malformed is unreadable', () {
      final Map<String, Object?> json = DataRootMarker(
        rootId: _a,
        createdAt: _t,
      ).toJson();
      expect(
        () => DataRootMarker.fromJson(<String, Object?>{...json, 'version': 9}),
        throwsA(isA<DataRootRecordFromNewerVersion>()),
      );
      expect(
        () => DataRootMarker.fromJson(<String, Object?>{
          ...json,
          'createdAt': 'yesterday',
        }),
        _unreadable,
      );
      expect(
        () => DataRootMarker.fromJson(<String, Object?>{
          ...json,
          'state': 'ACTIVE',
        }),
        _unreadable,
      );
    });
  });

  group('the lease', () {
    test('round-trips both roles', () {
      for (final LeaseRole role in LeaseRole.values) {
        final MigrationLease lease = MigrationLease(
          moveId: _move,
          role: role,
          otherRootId: _b,
          startedAt: _t,
        );
        expect(MigrationLease.fromJson(lease.toJson()), lease);
      }
    });

    test('from a newer Plumo is refused; malformed is unreadable', () {
      final Map<String, Object?> json = MigrationLease(
        moveId: _move,
        role: LeaseRole.source,
        otherRootId: _b,
        startedAt: _t,
      ).toJson();
      expect(
        () => MigrationLease.fromJson(<String, Object?>{...json, 'version': 3}),
        throwsA(isA<DataRootRecordFromNewerVersion>()),
      );
      expect(
        () =>
            MigrationLease.fromJson(<String, Object?>{...json, 'role': 'both'}),
        _unreadable,
      );
      expect(
        () => MigrationLease.fromJson(<String, Object?>{
          ...json,
          'moveId': _a.value.toUpperCase(),
        }),
        _unreadable,
      );
    });
  });
}
