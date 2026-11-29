/// The sync record: what makes one sync step, or one conflict resolution,
/// recoverable (doc 18). Device-local, in the sync area, never in a vault.
/// Provider-neutral: revisions are opaque IDs.
library;

import 'dart:convert';

/// The newest record format this Plumo reads and writes.
const int syncRecordFormat = 1;

enum RecordKind { sync, resolution }

/// The stored states (doc 18, "States"). The others are crash points that
/// recovery recognizes from the disk and the provider.
enum RecordState { prepared, applied, committed, blocked }

/// One vault path the step changes: the SHA-256 of its bytes before and of
/// its planned bytes, either null for "does not exist".
final class TouchedPath {
  const TouchedPath(this.path, {required this.original, required this.planned});

  /// Vault-relative, with `/` separators.
  final String path;
  final String? original;
  final String? planned;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'original': original,
    'planned': planned,
  };

  static TouchedPath fromJson(Map<String, Object?> m) => TouchedPath(
    m['path']! as String,
    original: m['original'] as String?,
    planned: m['planned'] as String?,
  );

  @override
  bool operator ==(Object other) =>
      other is TouchedPath &&
      other.path == path &&
      other.original == original &&
      other.planned == planned;

  @override
  int get hashCode => Object.hash(path, original, planned);

  @override
  String toString() => 'TouchedPath($path)';
}

final class SyncRecord {
  const SyncRecord({
    required this.kind,
    required this.stepId,
    required this.bindingId,
    required this.vaultId,
    required this.target,
    required this.start,
    required this.remote,
    required this.touched,
    required this.offersBefore,
    required this.state,
    this.result,
    this.blockedPaths = const <String>[],
    this.copiesBlocked = const <String>[],
    this.localVersions = const <String, String>{},
  });

  final RecordKind kind;

  /// Random, unique per step; names its anchor.
  final String stepId;
  final String bindingId;

  /// The stable vault ID; recovery refuses a folder that does not carry it.
  final String vaultId;
  final String target;

  /// The target's revision when the step began.
  final String start;

  /// For a sync, the fetched revision being integrated; null for a
  /// resolution.
  final String? remote;

  /// In the order the apply writes them.
  final List<TouchedPath> touched;

  /// The relocation offers pending at the start, ID to how each stood.
  final Map<String, String> offersBefore;

  final RecordState state;

  /// The result revision, once the record names it.
  final String? result;

  /// For a blocked record, the paths another program changed.
  final List<String> blockedPaths;

  /// Conflicts whose copy could not be created because its name was taken
  /// (ADR-018, section 3): only their objects are written.
  final List<String> copiesBlocked;

  /// For each conflict this step detects, the hash of this device's own
  /// version, from its merge input. Device-local, like the whole record:
  /// only for labelling the versions on the detecting device (owner,
  /// 2026-11-28); never in synchronized files, records, or objects.
  final Map<String, String> localVersions;

  /// The anchor that keeps [result] reachable until the step ends.
  String get anchor => 'sync/$stepId';

  SyncRecord withState(
    RecordState state, {
    String? result,
    List<String>? blockedPaths,
  }) => SyncRecord(
    kind: kind,
    stepId: stepId,
    bindingId: bindingId,
    vaultId: vaultId,
    target: target,
    start: start,
    remote: remote,
    touched: touched,
    offersBefore: offersBefore,
    state: state,
    result: result ?? this.result,
    blockedPaths: blockedPaths ?? this.blockedPaths,
    copiesBlocked: copiesBlocked,
    localVersions: localVersions,
  );

  List<int> encode() => utf8.encode(
    '${const JsonEncoder.withIndent('  ').convert(<String, Object?>{
      'format': syncRecordFormat,
      'kind': kind.name,
      'stepId': stepId,
      'bindingId': bindingId,
      'vaultId': vaultId,
      'target': target,
      'start': start,
      'remote': remote,
      'touched': <Object?>[for (final TouchedPath t in touched) t.toJson()],
      'offersBefore': offersBefore,
      'state': state.name,
      'result': result,
      'blockedPaths': blockedPaths,
      'copiesBlocked': copiesBlocked,
      'localVersions': localVersions,
    })}\n',
  );

  /// Throws [FormatException] on anything it cannot read exactly.
  static SyncRecord decode(List<int> bytes) {
    final Object? json = jsonDecode(utf8.decode(bytes));
    if (json is! Map<String, Object?>) {
      throw const FormatException('not a JSON object');
    }
    final int format = json['format']! as int;
    if (format > syncRecordFormat) {
      throw FormatException('written by a newer Plumo (format $format)');
    }
    return SyncRecord(
      kind: RecordKind.values.byName(json['kind']! as String),
      stepId: json['stepId']! as String,
      bindingId: json['bindingId']! as String,
      vaultId: json['vaultId']! as String,
      target: json['target']! as String,
      start: json['start']! as String,
      remote: json['remote'] as String?,
      touched: <TouchedPath>[
        for (final Object? t in json['touched']! as List<Object?>)
          TouchedPath.fromJson(t! as Map<String, Object?>),
      ],
      offersBefore: <String, String>{
        for (final MapEntry<String, Object?> e
            in (json['offersBefore']! as Map<String, Object?>).entries)
          e.key: e.value! as String,
      },
      state: RecordState.values.byName(json['state']! as String),
      result: json['result'] as String?,
      blockedPaths: <String>[
        for (final Object? p in json['blockedPaths']! as List<Object?>)
          p! as String,
      ],
      copiesBlocked: <String>[
        for (final Object? p
            in (json['copiesBlocked'] as List<Object?>?) ?? const <Object?>[])
          p! as String,
      ],
      localVersions: <String, String>{
        for (final MapEntry<String, Object?> e
            in ((json['localVersions'] as Map<String, Object?>?) ??
                    const <String, Object?>{})
                .entries)
          e.key: e.value! as String,
      },
    );
  }
}

/// What a completed step did (doc 18, "The report"). Saved atomically
/// before the record is removed, so a crash after the advance gives the
/// same report.
final class SyncReport {
  const SyncReport({
    required this.stepId,
    required this.added,
    required this.changed,
    required this.deleted,
    required this.offers,
    this.conflicts = const <String>[],
    this.copiesBlocked = const <String>[],
    this.localVersions = const <String, String>{},
    this.completedAfterInterruption = false,
  });

  final String stepId;
  final List<String> added;
  final List<String> changed;
  final List<String> deleted;

  /// Every offer pending before the step: `pending: …`, `no longer
  /// offered, no broken links left`, or `new: …`.
  final Map<String, String> offers;

  /// The conflicts the step recorded, by ID (ADR-018).
  final List<String> conflicts;

  /// Conflicts whose copy could not be created: "the conflict copy could
  /// not be created" (ADR-018, section 3).
  final List<String> copiesBlocked;

  /// The detecting device's own version of each conflict the step
  /// recorded, by hash: what labels "this device's version" (owner,
  /// 2026-11-28). The next report replaces it, and the labels are then
  /// neutral.
  final Map<String, String> localVersions;

  /// The step was finished by recovery after an interruption: the UI says
  /// so (doc 16, "Interrupted sync").
  final bool completedAfterInterruption;

  List<int> encode() => utf8.encode(
    '${const JsonEncoder.withIndent('  ').convert(<String, Object?>{'format': syncRecordFormat, 'stepId': stepId, 'added': added, 'changed': changed, 'deleted': deleted, 'offers': offers, 'conflicts': conflicts, 'copiesBlocked': copiesBlocked, 'localVersions': localVersions, 'completedAfterInterruption': completedAfterInterruption})}\n',
  );

  static SyncReport decode(List<int> bytes) {
    final Map<String, Object?> m =
        jsonDecode(utf8.decode(bytes))! as Map<String, Object?>;
    List<String> list(String key) => <String>[
      for (final Object? v in m[key]! as List<Object?>) v! as String,
    ];
    return SyncReport(
      stepId: m['stepId']! as String,
      added: list('added'),
      changed: list('changed'),
      deleted: list('deleted'),
      offers: <String, String>{
        for (final MapEntry<String, Object?> e
            in (m['offers']! as Map<String, Object?>).entries)
          e.key: e.value! as String,
      },
      conflicts: m['conflicts'] == null ? const <String>[] : list('conflicts'),
      copiesBlocked: m['copiesBlocked'] == null
          ? const <String>[]
          : list('copiesBlocked'),
      localVersions: <String, String>{
        for (final MapEntry<String, Object?> e
            in ((m['localVersions'] as Map<String, Object?>?) ??
                    const <String, Object?>{})
                .entries)
          e.key: e.value! as String,
      },
      completedAfterInterruption: m['completedAfterInterruption']! as bool,
    );
  }

  @override
  String toString() =>
      'SyncReport(+${added.length} ~${changed.length} -${deleted.length})';
}

/// What reading a binding's record found.
sealed class RecordRead {
  const RecordRead();
}

final class NoRecord extends RecordRead {
  const NoRecord();
}

final class RecordFound extends RecordRead {
  const RecordFound(this.record);
  final SyncRecord record;
}

/// Damaged, newer, or naming a version whose bytes do not match: reported,
/// kept for diagnosis, never rolled forward from (doc 18, recovery rule 2).
final class RecordUnreadable extends RecordRead {
  const RecordUnreadable(this.reason);
  final String reason;
}

/// Where a binding's record, its versions, and its last report live.
/// When this device last finished a sync and last checked, kept across
/// restarts so the status can say it truthfully (owner, 2026-11-29). UTC.
final class SyncTimes {
  const SyncTimes({this.syncedAt, this.checkedAt});

  /// The last step that ended with both sides holding the same revision.
  final DateTime? syncedAt;

  /// The last time both sides were compared: by Check now or by a sync.
  final DateTime? checkedAt;

  static const SyncTimes none = SyncTimes();

  List<int> encode() => utf8.encode(
    '${jsonEncode(<String, Object?>{'format': 1, 'syncedAt': syncedAt?.toUtc().toIso8601String(), 'checkedAt': checkedAt?.toUtc().toIso8601String()})}\n',
  );

  /// Unreadable times are no times: they are a hint for the status, never
  /// what sync decides by.
  static SyncTimes decode(List<int> bytes) {
    try {
      final Map<String, Object?> m =
          jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      DateTime? at(String key) => switch (m[key]) {
        final String s => DateTime.tryParse(s)?.toUtc(),
        _ => null,
      };
      return SyncTimes(syncedAt: at('syncedAt'), checkedAt: at('checkedAt'));
    } on Object {
      return none;
    }
  }
}

abstract interface class SyncRecordStore {
  Future<RecordRead> load(String bindingId);

  /// Writes [versions] (SHA-256 to bytes) first, each flushed, then the
  /// record that names them, atomically.
  Future<void> save(SyncRecord record, {Map<String, List<int>> versions});

  /// The bytes of a version the record names, checked against its hash.
  Future<List<int>> version(String bindingId, String sha256);

  Future<void> saveReport(String bindingId, SyncReport report);

  Future<SyncReport?> lastReport(String bindingId);

  Future<void> saveTimes(String bindingId, SyncTimes times);

  Future<SyncTimes> times(String bindingId);

  /// Removes the record and its versions; the report stays.
  Future<void> delete(String bindingId);
}
