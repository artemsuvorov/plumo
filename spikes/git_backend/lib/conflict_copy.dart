// M5 slice 5: a conflict-copy prototype for the conflict-copy ADR.
//
// For an unresolved conflict on a note, the other version is kept as a
// copy beside it, and a record in `.plumo/conflicts/<conflictId>.json`
// says that the copy is one (ADR-015, section 6). Everything written is
// derived from the conflict alone, never from the device, so two devices
// that resolve the same conflict independently write the same bytes at
// the same paths, and Git combines them as identical changes: one logical
// copy.
//
// Canonical choice: which version stays in the note and which goes into
// the copy cannot be "this device's version stays", or each device would
// write a different copy. The prototype keeps the version whose content ID
// sorts first. Whether that is acceptable to users (a device may see its
// own edit move into the copy) is an open question for the ADR.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'merge_inputs.dart';

final class ConflictCopy {
  const ConflictCopy({
    required this.conflictId,
    required this.original,
    required this.copy,
    required this.keptBlob,
    required this.copiedBlob,
  });

  final String conflictId;
  final String original;
  final String copy;
  final String keptBlob;
  final String copiedBlob;

  static String recordPath(String conflictId) =>
      '.plumo/conflicts/$conflictId.json';

  /// The record's bytes: canonical JSON, keys in a fixed order, no device
  /// or time, so every device writes the same file.
  List<int> get recordBytes => utf8.encode(
    '${jsonEncode(<String, Object>{'format': 1, 'conflictId': conflictId, 'original': original, 'copy': copy, 'kept': keptBlob, 'copied': copiedBlob})}\n',
  );
}

/// The copy's path for a conflict on [original]: beside it, its title plus
/// the first 12 characters of the conflict ID.
String copyPathFor(String original, String conflictId) {
  final String dir = p.posix.dirname(original);
  final String stem = p.posix.basenameWithoutExtension(original);
  final String name = '$stem (conflict ${conflictId.substring(0, 12)}).md';
  return dir == '.' ? name : '$dir/$name';
}

/// Resolves a both-modified conflict as "keep both": the canonical version
/// stays in the note, the other goes into the copy. Writes the record
/// first, then the copy, then the note (the order a receiving device
/// applies too), and returns what it wrote.
ConflictCopy writeConflictCopy({
  required String vaultRoot,
  required FileInput conflict,
  required HistoryReader reader,
}) {
  if (conflict.kind != MergeCase.bothModified || conflict.conflictId == null) {
    throw ArgumentError('prototype handles both-modified conflicts only');
  }
  final List<String> blobs = <String>[
    conflict.local.blob!,
    conflict.remote.blob!,
  ]..sort();
  final ConflictCopy c = ConflictCopy(
    conflictId: conflict.conflictId!,
    original: conflict.local.path!,
    copy: copyPathFor(conflict.local.path!, conflict.conflictId!),
    keptBlob: blobs.first,
    copiedBlob: blobs.last,
  );
  void put(String rel, List<int> bytes) {
    final File f = File(p.joinAll(<String>[vaultRoot, ...rel.split('/')]));
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(bytes, flush: true);
  }

  put(ConflictCopy.recordPath(c.conflictId), c.recordBytes);
  put(c.copy, reader.blob(c.copiedBlob));
  put(c.original, reader.blob(c.keptBlob));
  return c;
}

/// The conflict IDs recorded in a vault, read from its working tree.
Set<String> recordedConflictIds(String vaultRoot) {
  final Directory d = Directory(p.join(vaultRoot, '.plumo', 'conflicts'));
  if (!d.existsSync()) {
    return <String>{};
  }
  return <String>{
    for (final FileSystemEntity e in d.listSync())
      if (e is File && e.path.endsWith('.json'))
        (jsonDecode(e.readAsStringSync())
                as Map<String, Object?>)['conflictId']!
            as String,
  };
}

/// Reads a blob as text, for tests.
String textOf(Uint8List bytes) => utf8.decode(bytes);
