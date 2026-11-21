// M5 slice 2: the local operations every candidate backend must support,
// behind one interface so the same scenarios run against each of them.
//
// Spike code: not a design for Plumo's sync port.

import 'dart:typed_data';

/// What the backend reports for one path, as `git status --porcelain=v1`
/// would print it: `XY path`, or `XY old -> new` for a rename.
typedef StatusLine = String;

abstract interface class LocalGitBackend {
  /// Short name for test output, such as `git2dart`.
  String get name;

  /// Whether status lists ignored files (`!!`). A backend that does not is
  /// compared without them.
  bool get reportsIgnored;

  /// Creates an empty repository with its working tree at [root] and the
  /// branch `main`, then writes the local configuration every scenario uses
  /// (see [fixtureConfig]).
  void init(String root, {required bool ignoreCase});

  /// The configuration values the library itself wrote on init, before the
  /// fixture configuration was applied, for the record.
  Map<String, String?> get configWrittenByInit;

  /// `git add <path>` for a file that exists in the working tree.
  void stage(String path);

  /// `git rm --cached <path>`: removes the index entry, leaves the file.
  void stageRemoval(String path);

  /// `git commit -m <message>` with a fixed author and committer.
  void commit(String message);

  /// Status of HEAD, the index, and the working tree: every untracked file
  /// (no collapsed folders), ignored files when [reportsIgnored], and staged
  /// renames detected. Sorted.
  List<StatusLine> status();

  /// The bytes of the blob at [path] in HEAD's tree, or null.
  Uint8List? headBlob(String path);

  /// The bytes of the blob staged for [path] (stage 0), or null.
  Uint8List? indexBlob(String path);

  /// Every path in the index, as stored (letter case included), sorted.
  List<String> indexPaths();

  void close();
}

/// Local configuration written into every fixture repository, whichever
/// backend created it. `core.autocrlf` is pinned off because libraries can
/// read the user's global and system configuration, and Git for Windows
/// installs a system configuration with `core.autocrlf=true`; Plumo must
/// never convert line endings.
Map<String, String> fixtureConfig({required bool ignoreCase}) =>
    <String, String>{
      'core.autocrlf': 'false',
      'core.ignorecase': ignoreCase ? 'true' : 'false',
      'user.name': 'Plumo Spike',
      'user.email': 'spike@example.invalid',
    };

const String spikeName = 'Plumo Spike';
const String spikeEmail = 'spike@example.invalid';

/// Fixed commit time, so runs are reproducible.
const int spikeTime = 1763769600; // 2025-11-22T00:00:00Z

/// Sorts status lines by the path they describe (the new path for a rename).
List<StatusLine> sortedStatus(Iterable<StatusLine> lines) {
  String key(StatusLine line) {
    final String rest = line.substring(3);
    final int arrow = rest.indexOf(' -> ');
    return arrow < 0 ? rest : rest.substring(arrow + 4);
  }

  return lines.toList()..sort((StatusLine a, StatusLine b) {
    return key(a).compareTo(key(b));
  });
}
