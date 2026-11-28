/// The merge engine (ADR-006; doc 16): base, local, and remote versions of
/// one note in, a merged result or a reason for the user out. Pure Dart:
/// no Git, no Flutter, no file system.
///
/// M6's rules (owner, 2026-11-28):
/// - a line-based diff3 on the exact bytes: a line ends after each LF and
///   keeps its terminator, a byte-order mark belongs to the first line, and
///   nothing is normalized;
/// - two change hunks conflict when they overlap, or touch with no
///   unchanged base line between them; hunks separated by one merge;
/// - front matter merges as text and is never re-serialized; a merged
///   result whose front matter the merge broke is not accepted.
library;

import 'dart:typed_data';

/// One note's three versions. [base] is null when there is no common
/// version (ADR-006: then nothing is merged automatically).
final class MergeInput {
  const MergeInput({
    required this.path,
    required this.base,
    required this.local,
    required this.remote,
  });

  /// Vault-relative, for messages only.
  final String path;
  final Uint8List? base;
  final Uint8List local;
  final Uint8List remote;
}

/// Why a note needs the user.
enum MergeConflictReason {
  /// No common base.
  noBase,

  /// Both changed the same lines, or lines that touch.
  overlappingChanges,

  /// The lines merged, but the result's front matter is broken.
  frontMatter,
}

sealed class MergeResult {
  const MergeResult();
}

final class CleanMerge extends MergeResult {
  const CleanMerge(this.bytes, this.rule);

  final Uint8List bytes;

  /// Which tier produced it, for the report: `identical`, `localOnly`,
  /// `remoteOnly`, or `threeWay`.
  final String rule;

  @override
  String toString() => 'CleanMerge($rule, ${bytes.length} bytes)';
}

/// A region of the base where the sides disagree, in lines of the base
/// (`baseStart` inclusive, `baseEnd` exclusive).
typedef ConflictRegion = ({int baseStart, int baseEnd});

final class NeedsResolution extends MergeResult {
  const NeedsResolution(this.reason, {this.regions = const <ConflictRegion>[]});

  final MergeConflictReason reason;
  final List<ConflictRegion> regions;

  @override
  String toString() => 'NeedsResolution(${reason.name}, $regions)';
}

/// Whether a merged note's front matter is acceptable: given the merged
/// bytes and each input's, it returns false only when the merge produced a
/// block that is malformed, or unclosed where an input had one, and that
/// is not exactly what one side wrote (doc 16, "Front matter").
typedef FrontMatterCheck = bool Function(
  Uint8List merged,
  Uint8List local,
  Uint8List remote,
);

bool _acceptAll(Uint8List merged, Uint8List local, Uint8List remote) => true;

/// Merges [input] by the tiers of doc 16: identical, one-sided, then the
/// three-way line merge. Symmetric: swapping local and remote gives the
/// same result.
MergeResult threeWayMerge(
  MergeInput input, {
  FrontMatterCheck frontMatter = _acceptAll,
}) {
  final Uint8List local = input.local;
  final Uint8List remote = input.remote;
  if (_sameBytes(local, remote)) {
    return CleanMerge(local, 'identical');
  }
  final Uint8List? base = input.base;
  if (base == null) {
    return const NeedsResolution(MergeConflictReason.noBase);
  }
  if (_sameBytes(base, local)) {
    return CleanMerge(remote, 'remoteOnly');
  }
  if (_sameBytes(base, remote)) {
    return CleanMerge(local, 'localOnly');
  }
  final List<String> b = splitLines(base);
  final List<String> l = splitLines(local);
  final List<String> r = splitLines(remote);
  final _Merged merged = _diff3(b, l, r);
  if (merged.conflicts.isNotEmpty) {
    return NeedsResolution(
      MergeConflictReason.overlappingChanges,
      regions: merged.conflicts,
    );
  }
  final Uint8List bytes = joinLines(merged.lines);
  if (!frontMatter(bytes, local, remote)) {
    return const NeedsResolution(MergeConflictReason.frontMatter);
  }
  return CleanMerge(bytes, 'threeWay');
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

/// [bytes] as lines, each ending after its LF (`\r\n` and lone `\r` stay
/// in the line), the last one without a terminator if the file has none.
/// Each line is held as one code unit per byte, so equality is byte
/// equality, and [joinLines] restores the bytes exactly.
List<String> splitLines(List<int> bytes) {
  final List<String> lines = <String>[];
  int start = 0;
  for (int i = 0; i < bytes.length; i++) {
    if (bytes[i] == 0x0A) {
      lines.add(String.fromCharCodes(bytes, start, i + 1));
      start = i + 1;
    }
  }
  if (start < bytes.length) {
    lines.add(String.fromCharCodes(bytes, start));
  }
  return lines;
}

Uint8List joinLines(List<String> lines) {
  final BytesBuilder out = BytesBuilder(copy: false);
  for (final String line in lines) {
    out.add(line.codeUnits);
  }
  return out.takeBytes();
}

/// One side's change: base lines [start, end) replaced by [lines].
final class _Hunk {
  const _Hunk(this.start, this.end, this.lines);
  final int start;
  final int end;
  final List<String> lines;
}

/// The hunks that turn [a] into [b], from a shortest edit script (Myers'
/// O(ND) algorithm), in base order.
List<_Hunk> _hunks(List<String> a, List<String> b) {
  final List<bool> keepA = List<bool>.filled(a.length, false);
  final List<bool> keepB = List<bool>.filled(b.length, false);
  _lcs(a, b, keepA, keepB);
  final List<_Hunk> hunks = <_Hunk>[];
  int i = 0;
  int j = 0;
  while (i < a.length || j < b.length) {
    if (i < a.length && j < b.length && keepA[i] && keepB[j]) {
      i++;
      j++;
      continue;
    }
    final int si = i;
    final int sj = j;
    while (i < a.length && !keepA[i]) {
      i++;
    }
    while (j < b.length && !keepB[j]) {
      j++;
    }
    hunks.add(_Hunk(si, i, b.sublist(sj, j)));
  }
  return hunks;
}

/// The most edit steps [_lcs] explores. Beyond it the two texts count as
/// entirely different: no line is kept, so any change on the other side
/// conflicts. Conservative, never wrong, and bounded in time and memory.
const int maxEditDistance = 4000;

/// Marks the lines of a longest common subsequence of [a] and [b], by
/// Myers' greedy algorithm with its trace, then a backtrack. The trace
/// keeps, for each step d, only the band of diagonals -d..d it can use.
void _lcs(List<String> a, List<String> b, List<bool> keepA, List<bool> keepB) {
  final int n = a.length;
  final int m = b.length;
  final int max = n + m;
  if (max == 0) {
    return;
  }
  final int limit = max < maxEditDistance ? max : maxEditDistance;
  final int offset = limit + 1;
  final List<int> v = List<int>.filled(2 * limit + 3, 0);
  final List<List<int>> trace = <List<int>>[];
  int found = -1;
  for (int d = 0; d <= limit; d++) {
    // v after step d - 1, for diagonals -d..d (index k + d).
    trace.add(v.sublist(offset - d, offset + d + 1));
    for (int k = -d; k <= d; k += 2) {
      int x;
      if (k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1])) {
        x = v[offset + k + 1];
      } else {
        x = v[offset + k - 1] + 1;
      }
      int y = x - k;
      while (x < n && y < m && a[x] == b[y]) {
        x++;
        y++;
      }
      v[offset + k] = x;
      if (x >= n && y >= m) {
        found = d;
        break;
      }
    }
    if (found >= 0) {
      break;
    }
  }
  if (found < 0) {
    return; // Too different: nothing kept.
  }
  int x = n;
  int y = m;
  for (int d = found; d > 0; d--) {
    final List<int> prev = trace[d];
    int at(int k) => prev[k + d];
    final int k = x - y;
    final int prevK = (k == -d || (k != d && at(k - 1) < at(k + 1)))
        ? k + 1
        : k - 1;
    final int prevX = at(prevK);
    final int prevY = prevX - prevK;
    while (x > prevX && y > prevY) {
      x--;
      y--;
      keepA[x] = true;
      keepB[y] = true;
    }
    x = prevX;
    y = prevY;
  }
  while (x > 0 && y > 0) {
    x--;
    y--;
    keepA[x] = true;
    keepB[y] = true;
  }
}

final class _Merged {
  _Merged(this.lines, this.conflicts);
  final List<String> lines;
  final List<ConflictRegion> conflicts;
}

/// The three-way merge of hunks. Hunks of either side that overlap or touch
/// (no unchanged base line between them) form one region; a region with
/// hunks from one side takes that side's lines, a region whose two sides
/// give the same lines takes them once, and any other region conflicts.
_Merged _diff3(List<String> base, List<String> local, List<String> remote) {
  final List<_Hunk> lh = _hunks(base, local);
  final List<_Hunk> rh = _hunks(base, remote);
  final List<(_Hunk, bool)> all =
      <(_Hunk, bool)>[
        for (final _Hunk h in lh) (h, true),
        for (final _Hunk h in rh) (h, false),
      ]..sort(((_Hunk, bool) x, (_Hunk, bool) y) {
        final int c = x.$1.start.compareTo(y.$1.start);
        return c != 0 ? c : x.$1.end.compareTo(y.$1.end);
      });

  final List<String> out = <String>[];
  final List<ConflictRegion> conflicts = <ConflictRegion>[];
  int at = 0; // Next base line not yet copied.
  int i = 0;
  while (i < all.length) {
    // A region: every hunk that overlaps or touches the ones before it.
    int start = all[i].$1.start;
    int end = all[i].$1.end;
    final List<_Hunk> mine = <_Hunk>[];
    final List<_Hunk> theirs = <_Hunk>[];
    while (i < all.length && all[i].$1.start <= end) {
      final (_Hunk h, bool isLocal) = all[i];
      if (h.start < start) {
        start = h.start;
      }
      if (h.end > end) {
        end = h.end;
      }
      (isLocal ? mine : theirs).add(h);
      i++;
    }
    out.addAll(base.sublist(at, start));
    if (theirs.isEmpty) {
      out.addAll(_apply(base, start, end, mine));
    } else if (mine.isEmpty) {
      out.addAll(_apply(base, start, end, theirs));
    } else {
      final List<String> l = _apply(base, start, end, mine);
      final List<String> r = _apply(base, start, end, theirs);
      if (_sameLines(l, r)) {
        out.addAll(l);
      } else {
        conflicts.add((baseStart: start, baseEnd: end));
      }
    }
    at = end;
  }
  out.addAll(base.sublist(at));
  return _Merged(out, conflicts);
}

/// Base lines [start, end) with one side's [hunks] (all inside) applied.
List<String> _apply(List<String> base, int start, int end, List<_Hunk> hunks) {
  final List<String> out = <String>[];
  int at = start;
  for (final _Hunk h in hunks) {
    out.addAll(base.sublist(at, h.start));
    out.addAll(h.lines);
    at = h.end;
  }
  out.addAll(base.sublist(at, end));
  return out;
}

bool _sameLines(List<String> a, List<String> b) {
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}
