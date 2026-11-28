import 'dart:typed_data';

import '../domain/merge/three_way_merge.dart';
import 'merge_front_matter.dart';

/// The merge an open note with unsaved edits goes through when sync wrote
/// its file (doc 16, "Editing during sync"): the same three-way merge and
/// front-matter rule as a sync step, with the file as the note last knew
/// it as the base. Null when the user must choose. It fits the notes
/// feature's `NoteMerge`, which the composition root passes along.
Uint8List? mergeUnsavedWithSync(
  Uint8List base,
  Uint8List mine,
  Uint8List disk,
) {
  final MergeResult result = threeWayMerge(
    MergeInput(path: '', base: base, local: mine, remote: disk),
    frontMatter: mergedFrontMatterAccepted,
  );
  return result is CleanMerge ? result.bytes : null;
}
