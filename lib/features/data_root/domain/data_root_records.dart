/// The small records that find, identify, and move Plumo's app data root
/// (ADR-016): the bootstrap, the root's marker, and a move's migration
/// lease. Pure data with their JSON form and the rules that keep them
/// consistent; reading and writing files is `data_root_files.dart`'s.
///
/// Every record carries a format version. A record from a newer Plumo is
/// refused with [DataRootRecordFromNewerVersion] ("update Plumo first"),
/// never read as far as it goes; anything malformed is
/// [DataRootRecordUnreadable]. Neither is ever repaired here.
library;

import 'dart:math';

/// File names ADR-016 fixes, sections 3 and 4.
abstract final class DataRootFileNames {
  /// Beside the instance lock, outside every data root.
  static const String bootstrap = 'bootstrap.json';
  static const String instanceLock = 'instance.lock';

  /// In each data root.
  static const String marker = 'plumo-data.json';
  static const String rootLock = 'plumo.lock';
  static const String lease = 'migration.json';
}

// --- Problems ---------------------------------------------------------------

/// Why a record could not be taken as it is.
sealed class DataRootRecordException implements Exception {
  const DataRootRecordException();
}

/// The record is malformed: not JSON, missing or mistyped fields, or
/// fields that contradict each other.
final class DataRootRecordUnreadable extends DataRootRecordException {
  const DataRootRecordUnreadable(this.reason);

  /// For diagnostics, not for the user.
  final String reason;

  @override
  String toString() => 'DataRootRecordUnreadable($reason)';
}

/// The record was written by a newer Plumo, in format [version].
final class DataRootRecordFromNewerVersion extends DataRootRecordException {
  const DataRootRecordFromNewerVersion(this.version);

  final int version;

  @override
  String toString() => 'DataRootRecordFromNewerVersion($version)';
}

// --- Identifiers ------------------------------------------------------------

final RegExp _id = RegExp(r'^[0-9a-f]{32}$');

String _randomId(Random? random) {
  final Random source = random ?? Random.secure();
  final StringBuffer buffer = StringBuffer();
  for (int i = 0; i < 16; i++) {
    buffer.write(source.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// A data root's identity: 128 random bits as 32 lowercase hex digits,
/// created with the root and never changed (ADR-016, section 4).
final class RootId {
  RootId(this.value) {
    if (!_id.hasMatch(value)) {
      throw ArgumentError.value(value, 'value', 'not a root ID');
    }
  }

  factory RootId.generate([Random? random]) => RootId(_randomId(random));

  final String value;

  @override
  bool operator ==(Object other) => other is RootId && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => value;
}

/// One root change's identity, shared by the bootstrap and both leases.
final class MoveId {
  MoveId(this.value) {
    if (!_id.hasMatch(value)) {
      throw ArgumentError.value(value, 'value', 'not a move ID');
    }
  }

  factory MoveId.generate([Random? random]) => MoveId(_randomId(random));

  final String value;

  @override
  bool operator ==(Object other) => other is MoveId && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => value;
}

// --- Bootstrap --------------------------------------------------------------

/// Where the bootstrap says the root is.
enum RootMode {
  /// `%LOCALAPPDATA%\Plumo\Data`, found again at every start.
  standard('default'),

  /// A folder the user chose, by its absolute path.
  custom('custom'),

  /// The Roaming folder of an installation before ADR-016, in its legacy
  /// layout. Recorded only while a move from it is copying or rolling
  /// back; before that move and after it is undone there is no bootstrap
  /// (ADR-016, section 8).
  legacy('legacy');

  const RootMode(this.json);

  final String json;
}

/// How far a root change has come (ADR-016, section 7). The bootstrap's
/// [Bootstrap.rootId] names the root in use at each state, which
/// [Bootstrap] checks.
enum MoveState {
  /// Copying and validating into the destination. The bootstrap still
  /// names the source.
  copying('copying'),

  /// Switched to the destination; it is in the read-only verification
  /// phase until every subsystem passes. The source is the rollback
  /// target.
  switched('switched'),

  /// Verified. The source is retired and waits to be deleted; this state
  /// is the pending cleanup.
  complete('complete'),

  /// Verification failed and the bootstrap names the source again; the
  /// destination's copy waits to be discarded.
  rollingBack('rollingBack');

  const MoveState(this.json);

  final String json;

  /// The root in use in this state: the source or the destination.
  bool get usesDestination => this == switched || this == complete;
}

/// A root a move involves: its path when the move started, and its ID.
final class RootLocation {
  RootLocation({required this.path, required this.rootId}) {
    if (path.isEmpty) {
      throw ArgumentError.value(path, 'path', 'empty');
    }
  }

  final String path;
  final RootId rootId;

  @override
  bool operator ==(Object other) =>
      other is RootLocation && other.path == path && other.rootId == rootId;

  @override
  int get hashCode => Object.hash(path, rootId);

  @override
  String toString() => '$rootId at $path';
}

/// A root change in progress, recorded in the bootstrap.
final class RootMove {
  RootMove({
    required this.id,
    required this.state,
    required this.source,
    required this.destination,
    required this.startedAt,
    this.legacySource = false,
  }) {
    if (source.rootId == destination.rootId) {
      throw ArgumentError('a move needs a new root ID for its destination');
    }
    if (source.path == destination.path) {
      throw ArgumentError('a move needs a different destination folder');
    }
  }

  final MoveId id;
  final MoveState state;
  final RootLocation source;
  final RootLocation destination;

  /// In UTC.
  final DateTime startedAt;

  /// Whether the source is the Roaming folder of an installation before
  /// ADR-016: it has no marker, its layout is the legacy one, and its ID
  /// exists only in this move's records.
  final bool legacySource;

  /// The same move, one state further.
  RootMove withState(MoveState next) => RootMove(
    id: id,
    state: next,
    source: source,
    destination: destination,
    startedAt: startedAt,
    legacySource: legacySource,
  );

  @override
  bool operator ==(Object other) =>
      other is RootMove &&
      other.id == id &&
      other.state == state &&
      other.source == source &&
      other.destination == destination &&
      other.startedAt == startedAt &&
      other.legacySource == legacySource;

  @override
  int get hashCode =>
      Object.hash(id, state, source, destination, startedAt, legacySource);
}

/// `bootstrap.json` (ADR-016, section 3): only what finds the root, and the
/// state of a root change. No vault list, settings, or credentials.
final class Bootstrap {
  Bootstrap({
    required this.mode,
    required this.rootId,
    this.customPath,
    this.move,
  }) {
    if ((mode == RootMode.custom) != (customPath != null)) {
      throw ArgumentError('a custom root, and only one, has a path');
    }
    if (customPath != null && customPath!.isEmpty) {
      throw ArgumentError.value(customPath, 'customPath', 'empty');
    }
    final RootMove? move = this.move;
    final bool legacyInUse =
        move != null && move.legacySource && !move.state.usesDestination;
    if ((mode == RootMode.legacy) != legacyInUse) {
      throw ArgumentError(
        'the legacy mode, and only it, records a move from the legacy '
        'folder that still uses it',
      );
    }
    if (move != null) {
      final RootId inUse = move.state.usesDestination
          ? move.destination.rootId
          : move.source.rootId;
      if (rootId != inUse) {
        throw ArgumentError(
          'in state ${move.state.json} the bootstrap names the '
          '${move.state.usesDestination ? 'destination' : 'source'}',
        );
      }
    }
  }

  static const int formatVersion = 1;

  final RootMode mode;

  /// The custom root's absolute path; null for [RootMode.standard].
  final String? customPath;

  /// The ID the root in use must carry in its marker.
  final RootId rootId;

  /// A root change that is not finished, or null.
  final RootMove? move;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': formatVersion,
    'mode': mode.json,
    if (customPath != null) 'customPath': customPath,
    'rootId': rootId.value,
    if (move != null) 'move': _moveToJson(move!),
  };

  /// Reads [json] as decoded from the file. Throws a
  /// [DataRootRecordException]; never returns a partial bootstrap.
  static Bootstrap fromJson(Object? json) => _decoding('bootstrap', () {
    final Map<String, Object?> root = _object(json, 'bootstrap');
    _checkVersion(root, formatVersion);
    final RootMode mode = _enum(RootMode.values, root, 'mode', (m) => m.json);
    final Object? move = root['move'];
    return Bootstrap(
      mode: mode,
      customPath: _optionalString(root, 'customPath'),
      rootId: RootId(_string(root, 'rootId')),
      move: move == null ? null : _moveFromJson(_object(move, 'move')),
    );
  });

  @override
  bool operator ==(Object other) =>
      other is Bootstrap &&
      other.mode == mode &&
      other.customPath == customPath &&
      other.rootId == rootId &&
      other.move == move;

  @override
  int get hashCode => Object.hash(mode, customPath, rootId, move);
}

Map<String, Object?> _moveToJson(RootMove move) => <String, Object?>{
  'id': move.id.value,
  'state': move.state.json,
  'source': _locationToJson(move.source),
  'destination': _locationToJson(move.destination),
  'startedAt': move.startedAt.toUtc().toIso8601String(),
  if (move.legacySource) 'sourceLayout': 'legacy',
};

RootMove _moveFromJson(Map<String, Object?> json) => RootMove(
  id: MoveId(_string(json, 'id')),
  state: _enum(MoveState.values, json, 'state', (s) => s.json),
  source: _locationFromJson(_object(json['source'], 'source')),
  destination: _locationFromJson(_object(json['destination'], 'destination')),
  startedAt: _time(json, 'startedAt'),
  legacySource: switch (json['sourceLayout']) {
    null => false,
    'legacy' => true,
    _ => throw const DataRootRecordUnreadable('unknown source layout'),
  },
);

Map<String, Object?> _locationToJson(RootLocation location) =>
    <String, Object?>{'path': location.path, 'rootId': location.rootId.value};

RootLocation _locationFromJson(Map<String, Object?> json) => RootLocation(
  path: _string(json, 'path'),
  rootId: RootId(_string(json, 'rootId')),
);

// --- Marker -----------------------------------------------------------------

/// What a root's marker says about it.
enum MarkerState {
  /// A root that may be used.
  active('active'),

  /// A move's former source, kept only until cleanup deletes it. Never
  /// used again; its successor is named.
  retired('retired');

  const MarkerState(this.json);

  final String json;
}

/// `plumo-data.json` (ADR-016, section 4): every root identifies itself.
final class DataRootMarker {
  DataRootMarker({
    required this.rootId,
    required this.createdAt,
    this.state = MarkerState.active,
    this.successor,
  }) {
    if ((state == MarkerState.retired) != (successor != null)) {
      throw ArgumentError('a retired root, and only one, names a successor');
    }
  }

  static const int formatVersion = 1;

  final RootId rootId;

  /// In UTC.
  final DateTime createdAt;
  final MarkerState state;

  /// The root that replaced a retired one.
  final RootId? successor;

  /// This root, retired in favor of [next].
  DataRootMarker retiredFor(RootId next) => DataRootMarker(
    rootId: rootId,
    createdAt: createdAt,
    state: MarkerState.retired,
    successor: next,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'version': formatVersion,
    'rootId': rootId.value,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'state': state.json,
    if (successor != null) 'successor': successor!.value,
  };

  static DataRootMarker fromJson(Object? json) => _decoding('marker', () {
    final Map<String, Object?> root = _object(json, 'marker');
    _checkVersion(root, formatVersion);
    final String? successor = _optionalString(root, 'successor');
    return DataRootMarker(
      rootId: RootId(_string(root, 'rootId')),
      createdAt: _time(root, 'createdAt'),
      state: _enum(MarkerState.values, root, 'state', (s) => s.json),
      successor: successor == null ? null : RootId(successor),
    );
  });

  @override
  bool operator ==(Object other) =>
      other is DataRootMarker &&
      other.rootId == rootId &&
      other.createdAt == createdAt &&
      other.state == state &&
      other.successor == successor;

  @override
  int get hashCode => Object.hash(rootId, createdAt, state, successor);
}

// --- Lease ------------------------------------------------------------------

/// Which side of a move a root is.
enum LeaseRole {
  source('source'),
  destination('destination');

  const LeaseRole(this.json);

  final String json;
}

/// `migration.json` (ADR-016, section 4): written into both roots when a
/// move starts and removed when it completes or is rolled back. A root
/// holding one is never opened normally, whoever finds it.
final class MigrationLease {
  MigrationLease({
    required this.moveId,
    required this.role,
    required this.otherRootId,
    required this.startedAt,
  });

  static const int formatVersion = 1;

  final MoveId moveId;
  final LeaseRole role;

  /// The ID of the move's other root.
  final RootId otherRootId;

  /// In UTC.
  final DateTime startedAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': formatVersion,
    'moveId': moveId.value,
    'role': role.json,
    'otherRootId': otherRootId.value,
    'startedAt': startedAt.toUtc().toIso8601String(),
  };

  static MigrationLease fromJson(Object? json) => _decoding('lease', () {
    final Map<String, Object?> root = _object(json, 'lease');
    _checkVersion(root, formatVersion);
    return MigrationLease(
      moveId: MoveId(_string(root, 'moveId')),
      role: _enum(LeaseRole.values, root, 'role', (r) => r.json),
      otherRootId: RootId(_string(root, 'otherRootId')),
      startedAt: _time(root, 'startedAt'),
    );
  });

  @override
  bool operator ==(Object other) =>
      other is MigrationLease &&
      other.moveId == moveId &&
      other.role == role &&
      other.otherRootId == otherRootId &&
      other.startedAt == startedAt;

  @override
  int get hashCode => Object.hash(moveId, role, otherRootId, startedAt);
}

// --- Decoding helpers -------------------------------------------------------

/// Runs [decode], turning every failure but a newer version into
/// [DataRootRecordUnreadable].
T _decoding<T>(String what, T Function() decode) {
  try {
    return decode();
  } on DataRootRecordException {
    rethrow;
  } on Object catch (error) {
    // TypeError, ArgumentError, FormatException from unexpected shapes.
    throw DataRootRecordUnreadable('invalid $what: $error');
  }
}

Map<String, Object?> _object(Object? json, String what) {
  if (json is! Map<String, Object?>) {
    throw DataRootRecordUnreadable('$what is not an object');
  }
  return json;
}

void _checkVersion(Map<String, Object?> json, int supported) {
  final Object? version = json['version'];
  if (version is! int || version < 1) {
    throw const DataRootRecordUnreadable('no valid format version');
  }
  if (version > supported) {
    throw DataRootRecordFromNewerVersion(version);
  }
}

String _string(Map<String, Object?> json, String key) {
  final Object? value = json[key];
  if (value is! String) {
    throw DataRootRecordUnreadable('"$key" is not a string');
  }
  return value;
}

String? _optionalString(Map<String, Object?> json, String key) =>
    json[key] == null ? null : _string(json, key);

E _enum<E>(
  List<E> values,
  Map<String, Object?> json,
  String key,
  String Function(E value) name,
) {
  final String text = _string(json, key);
  for (final E value in values) {
    if (name(value) == text) {
      return value;
    }
  }
  throw DataRootRecordUnreadable('"$key" is not one of the known values');
}

DateTime _time(Map<String, Object?> json, String key) {
  final DateTime? time = DateTime.tryParse(_string(json, key));
  if (time == null || !time.isUtc) {
    throw DataRootRecordUnreadable('"$key" is not a UTC time');
  }
  return time;
}
