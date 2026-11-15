/// A normalized path relative to a vault root, such as `Notes/Idea.md`.
///
/// Segments are separated by `/`. A `VaultPath` can never point outside its
/// vault: `.`/`..` segments, absolute paths, and drive letters are rejected.
/// Names are also restricted to what both Windows and Android filesystems can
/// store, so a vault stays portable between the two.
///
/// Comparison is exact (case-sensitive, no Unicode normalization). Whether two
/// different paths name the same file is a filesystem question answered by
/// the storage adapter.
final class VaultPath {
  VaultPath._(this.segments);

  /// The vault root itself.
  static final VaultPath root = VaultPath._(const <String>[]);

  /// Maximum length of one name. Kept below the usual 255-character limit so
  /// temporary files next to a note still fit.
  static const int maxSegmentLength = 200;

  /// Parses a relative path. Accepts `/` or `\` as separators. An empty string
  /// is the vault root.
  ///
  /// Throws [InvalidVaultPathException] when the path is not allowed.
  factory VaultPath.parse(String input) {
    if (input.isEmpty) {
      return root;
    }
    final String normalized = input.replaceAll(r'\', '/');
    if (normalized.startsWith('/')) {
      throw InvalidVaultPathException(input, 'must be relative');
    }
    final List<String> segments = normalized.split('/');
    for (final String segment in segments) {
      final String? problem = segmentProblem(segment);
      if (problem != null) {
        throw InvalidVaultPathException(input, problem);
      }
    }
    return VaultPath._(List<String>.unmodifiable(segments));
  }

  /// The path's names from the root down. Empty for [root].
  final List<String> segments;

  bool get isRoot => segments.isEmpty;

  /// The last segment, or an empty string for [root].
  String get name => isRoot ? '' : segments.last;

  /// The containing directory. The parent of [root] is [root].
  VaultPath get parent => isRoot
      ? this
      : VaultPath._(
          List<String>.unmodifiable(segments.sublist(0, segments.length - 1)),
        );

  /// The file extension of [name] including the dot, lower-cased, or an empty
  /// string. `.md` for `Notes/Idea.MD`.
  String get extension {
    final int dot = name.lastIndexOf('.');
    return dot <= 0 ? '' : name.substring(dot).toLowerCase();
  }

  /// This path extended by one validated [segment].
  VaultPath child(String segment) {
    final String? problem = segmentProblem(segment);
    if (problem != null) {
      throw InvalidVaultPathException(segment, problem);
    }
    return VaultPath._(
      List<String>.unmodifiable(<String>[...segments, segment]),
    );
  }

  /// Whether this path is [other] or lies inside it.
  bool isWithin(VaultPath other) {
    if (other.segments.length > segments.length) {
      return false;
    }
    for (int i = 0; i < other.segments.length; i++) {
      if (segments[i] != other.segments[i]) {
        return false;
      }
    }
    return true;
  }

  /// Describes why [segment] is not a valid file or folder name, or returns
  /// null when it is valid.
  static String? segmentProblem(String segment) {
    if (segment.isEmpty) {
      return 'contains an empty name';
    }
    if (segment == '.' || segment == '..') {
      return 'must not contain "." or ".." names';
    }
    if (segment.length > maxSegmentLength) {
      return 'has a name longer than $maxSegmentLength characters';
    }
    for (final int unit in segment.codeUnits) {
      if (unit < 0x20 || unit == 0x7f) {
        return 'contains a control character';
      }
    }
    for (final String character in _forbiddenCharacters) {
      if (segment.contains(character)) {
        return 'contains the character "$character"';
      }
    }
    if (segment.endsWith('.') || segment.endsWith(' ')) {
      return 'has a name ending in a dot or space';
    }
    if (segment.startsWith(' ')) {
      return 'has a name starting with a space';
    }
    final String stem = segment.split('.').first.toUpperCase();
    if (_reservedWindowsNames.contains(stem)) {
      return 'uses the reserved name "$stem"';
    }
    return null;
  }

  static const List<String> _forbiddenCharacters = <String>[
    '<', '>', ':', '"', '/', r'\', '|', '?', '*', //
  ];

  static final Set<String> _reservedWindowsNames = <String>{
    'CON', 'PRN', 'AUX', 'NUL', //
    for (int i = 1; i <= 9; i++) ...<String>['COM$i', 'LPT$i'],
  };

  @override
  bool operator ==(Object other) =>
      other is VaultPath && _listEquals(other.segments, segments);

  @override
  int get hashCode => Object.hashAll(segments);

  /// The `/`-separated form, which [VaultPath.parse] accepts again.
  @override
  String toString() => segments.join('/');

  static bool _listEquals(List<String> a, List<String> b) {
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
}

/// A path or name that cannot be used inside a vault.
final class InvalidVaultPathException implements Exception {
  const InvalidVaultPathException(this.input, this.reason);

  final String input;
  final String reason;

  @override
  String toString() => 'Invalid vault path "$input": $reason.';
}
