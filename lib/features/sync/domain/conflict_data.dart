/// Conflict data (ADR-018, sections 1–4): the deterministic, symmetric
/// conflict ID, the copy's name, the immutable identity record, where each
/// version is placed, and where the files live in `.plumo/conflicts/`.
/// Pure: every device derives the same bytes from the same inputs.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// The cases of ADR-018, section 1, that become conflicts.
enum ConflictKind {
  bothModified,
  addVsAdd,
  noBase,
  deleteVsEdit,
  renameVsEdit,
  renameVsRename,
}

/// What one side did to the note since the base.
enum SideOp { unchanged, added, modified, deleted, renamed }

/// A version: where it is and the SHA-256 of its exact bytes; either null
/// for a deleted side or a missing base.
typedef VersionRef = ({String? path, String? hash});

/// One side's operation and its result.
typedef ConflictSide = ({SideOp op, String? path, String? hash});

/// SHA-256 of the exact bytes, lower-case hex: no normalization of line
/// endings, byte-order marks, or Unicode (ADR-018, section 3).
String contentHash(List<int> bytes) => sha256.convert(bytes).toString();

String _json(Object? value) => jsonEncode(value);

String _sideJson(ConflictSide s) =>
    '[${_json(s.op.name)},${_json(s.path)},${_json(s.hash)}]';

/// The two sides in their canonical order: by serialized form, so local and
/// remote never appear (ADR-018, section 3).
List<ConflictSide> canonicalSides(ConflictSide a, ConflictSide b) =>
    _sideJson(a).compareTo(_sideJson(b)) <= 0
    ? <ConflictSide>[a, b]
    : <ConflictSide>[b, a];

/// The conflict ID: SHA-256 of a canonical descriptor with fixed key order,
/// no whitespace, UTF-8.
String conflictIdOf({
  required String vaultId,
  required VersionRef base,
  required ConflictSide a,
  required ConflictSide b,
}) {
  final List<ConflictSide> sides = canonicalSides(a, b);
  final String descriptor =
      '{"v":1,"vault":${_json(vaultId)},'
      '"base":[${_json(base.path)},${_json(base.hash)}],'
      '"sides":[${_sideJson(sides[0])},${_sideJson(sides[1])}]}';
  return contentHash(utf8.encode(descriptor));
}

/// The folder of conflict data in a vault.
const String conflictsFolder = '.plumo/conflicts';

String recordPathOf(String conflictId) => '$conflictsFolder/$conflictId.json';

String objectPathOf(String hash) => '$conflictsFolder/objects/$hash';

/// Whether [path] is an identity record's path, and its conflict ID.
String? conflictIdOfRecordPath(String path) {
  final RegExpMatch? m = RegExp(r'^\.plumo/conflicts/([0-9a-f]{64})\.json$')
      .firstMatch(path);
  return m?.group(1);
}

/// Most bytes a name may take (doc 05's portable rules).
const int maxNameBytes = 255;

/// `<stem> (conflict <first 12 hex>)<extension>` beside [path], in its
/// folder (ADR-018, section 3). The word is fixed and not localized. A name
/// over [maxNameBytes] has its stem cut at a code-point boundary, then
/// loses any trailing dot or space.
String copyPathOf(String path, String conflictId) {
  final int slash = path.lastIndexOf('/');
  final String folder = slash < 0 ? '' : path.substring(0, slash + 1);
  final String name = path.substring(slash + 1);
  final int dot = name.lastIndexOf('.');
  final String ext = dot > 0 ? name.substring(dot) : '';
  String stem = dot > 0 ? name.substring(0, dot) : name;
  final String suffix = ' (conflict ${conflictId.substring(0, 12)})$ext';
  final int room = maxNameBytes - utf8.encode(suffix).length;
  if (utf8.encode(stem).length > room) {
    final List<int> runes = stem.runes.toList();
    while (runes.isNotEmpty &&
        utf8.encode(String.fromCharCodes(runes)).length > room) {
      runes.removeLast();
    }
    stem = String.fromCharCodes(runes);
    while (stem.endsWith('.') || stem.endsWith(' ')) {
      stem = stem.substring(0, stem.length - 1);
    }
  }
  return '$folder$stem$suffix';
}

/// Whether [path]'s name has the form of a copy. The name alone never
/// makes a file a copy; its record does (ADR-018, section 5).
bool looksLikeCopy(String path) =>
    RegExp(r' \(conflict [0-9a-f]{12}\)(\.[^/]*)?$').hasMatch(path);

/// The immutable identity record (ADR-018, section 4).
final class ConflictRecord {
  const ConflictRecord({
    required this.conflictId,
    required this.kind,
    required this.base,
    required this.sides,
    required this.placed,
    required this.copy,
  });

  final String conflictId;
  final ConflictKind kind;

  /// Null without a common base.
  final VersionRef? base;

  /// In canonical order.
  final List<ConflictSide> sides;

  /// The version at the note's path while unresolved.
  final VersionRef placed;

  /// The other version's copy; null for delete vs. edit.
  final VersionRef? copy;

  static Map<String, Object?>? _ref(VersionRef? r) =>
      r == null ? null : <String, Object?>{'path': r.path, 'hash': r.hash};

  /// Fixed key order, no whitespace, LF, a final newline: two devices write
  /// the same bytes, and Git merges the two additions as identical.
  Uint8List encode() => Uint8List.fromList(
    utf8.encode(
      '${jsonEncode(<String, Object?>{
        'format': 1,
        'conflictId': conflictId,
        'kind': kind.name,
        'base': _ref(base),
        'sides': <Object?>[
          for (final ConflictSide s in sides) <String, Object?>{'op': s.op.name, 'path': s.path, 'hash': s.hash},
        ],
        'placed': _ref(placed),
        'copy': _ref(copy),
      })}\n',
    ),
  );

  /// Reads a record; throws [FormatException] on anything else. A higher
  /// format still marks its files (ADR-018, section 4).
  static ConflictRecord decode(List<int> bytes) {
    final Object? json = jsonDecode(utf8.decode(bytes));
    if (json is! Map<String, Object?>) {
      throw const FormatException('not a conflict record');
    }
    VersionRef? ref(Object? o) => o == null
        ? null
        : (
            path: (o as Map<String, Object?>)['path'] as String?,
            hash: o['hash'] as String?,
          );
    return ConflictRecord(
      conflictId: json['conflictId']! as String,
      kind: ConflictKind.values.byName(json['kind']! as String),
      base: ref(json['base']),
      sides: <ConflictSide>[
        for (final Map<String, Object?> s
            in (json['sides']! as List<Object?>).cast<Map<String, Object?>>())
          (
            op: SideOp.values.byName(s['op']! as String),
            path: s['path'] as String?,
            hash: s['hash'] as String?,
          ),
      ],
      placed: ref(json['placed'])!,
      copy: ref(json['copy']),
    );
  }
}

/// One version of a conflicted note, with its bytes.
typedef Version = ({SideOp op, String? path, Uint8List? bytes});

/// Everything a detected conflict writes: objects, the record, the copy,
/// and the placed version, in that order (ADR-018, section 6).
final class ConflictWrites {
  const ConflictWrites({
    required this.record,
    required this.objects,
    required this.copyBytes,
    required this.placedBytes,
    required this.deletions,
  });

  final ConflictRecord record;

  /// Hash to bytes: the base and both versions (ADR-018, section 4).
  final Map<String, Uint8List> objects;

  /// The copy's bytes; null for delete vs. edit.
  final Uint8List? copyBytes;
  final Uint8List placedBytes;

  /// Paths that must not exist while unresolved: a rename destination
  /// whose version went into a copy, or a renamed-away base path.
  final Set<String> deletions;
}

/// The files of a conflict, placed by ADR-018, sections 1 and 2. Every
/// device computes the same from the same inputs: placement goes by
/// content hash, by path for rename vs. rename, or by operation, never by
/// device.
ConflictWrites conflictWritesOf({
  required String vaultId,
  required ConflictKind kind,
  required String? basePath,
  required Uint8List? baseBytes,
  required Version a,
  required Version b,
}) {
  ConflictSide side(Version v) => (
    op: v.op,
    path: v.path,
    hash: v.bytes == null ? null : contentHash(v.bytes!),
  );
  final VersionRef base = (
    path: basePath,
    hash: baseBytes == null ? null : contentHash(baseBytes),
  );
  final ConflictSide sa = side(a);
  final ConflictSide sb = side(b);
  final String id = conflictIdOf(vaultId: vaultId, base: base, a: sa, b: sb);
  final Map<String, Uint8List> objects = <String, Uint8List>{
    if (base.hash case final String h) h: ?baseBytes,
    if (a.bytes != null) sa.hash!: a.bytes!,
    if (b.bytes != null) sb.hash!: b.bytes!,
  };

  Version placed;
  Version? copied;
  String? copyPath;
  final Set<String> deletions = <String>{};
  switch (kind) {
    case ConflictKind.bothModified ||
        ConflictKind.addVsAdd ||
        ConflictKind.noBase:
      // The lower content hash is placed; the other is the copy.
      final bool aFirst = sa.hash!.compareTo(sb.hash!) <= 0;
      placed = aFirst ? a : b;
      copied = aFirst ? b : a;
      copyPath = copyPathOf(placed.path!, id);
    case ConflictKind.deleteVsEdit:
      // The edited version stays at its own path; the deletion is recorded.
      placed = a.bytes == null ? b : a;
      copied = null;
      if (basePath != null && placed.path != basePath) {
        deletions.add(basePath);
      }
    case ConflictKind.renameVsEdit:
      // The edit at the base path; the renamed version as a copy named
      // after its destination, which itself does not exist meanwhile.
      final bool aRenamed = a.op == SideOp.renamed;
      final Version renamed = aRenamed ? a : b;
      placed = aRenamed ? b : a;
      copied = renamed;
      copyPath = copyPathOf(renamed.path!, id);
      deletions.add(renamed.path!);
    case ConflictKind.renameVsRename:
      // The destination that sorts first, by UTF-8 bytes, keeps its version.
      final bool aFirst = _utf8Compare(a.path!, b.path!) <= 0;
      placed = aFirst ? a : b;
      copied = aFirst ? b : a;
      copyPath = copyPathOf(copied.path!, id);
      deletions
        ..add(copied.path!)
        ..addAll(<String?>[basePath].nonNulls);
  }
  deletions.remove(placed.path);
  final ConflictRecord record = ConflictRecord(
    conflictId: id,
    kind: kind,
    base: baseBytes == null && basePath == null ? null : base,
    sides: canonicalSides(sa, sb),
    placed: (path: placed.path, hash: contentHash(placed.bytes!)),
    copy: copied == null
        ? null
        : (path: copyPath, hash: contentHash(copied.bytes!)),
  );
  return ConflictWrites(
    record: record,
    objects: objects,
    copyBytes: copied?.bytes,
    placedBytes: placed.bytes!,
    deletions: deletions,
  );
}

int _utf8Compare(String a, String b) {
  final List<int> x = utf8.encode(a);
  final List<int> y = utf8.encode(b);
  for (int i = 0; i < x.length && i < y.length; i++) {
    if (x[i] != y[i]) {
      return x[i].compareTo(y[i]);
    }
  }
  return x.length.compareTo(y.length);
}
