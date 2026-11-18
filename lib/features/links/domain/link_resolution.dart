import '../../notes/domain/entry_name.dart';
import '../../vaults/domain/name_key.dart';
import '../../vaults/domain/vault_path.dart';

/// Where a wiki link's target leads (ADR-011, section 4).
sealed class LinkResolution {
  const LinkResolution();
}

/// Exactly one note matches.
final class ResolvedLink extends LinkResolution {
  const ResolvedLink(this.note);

  final VaultPath note;
}

/// Several notes match. The user always chooses; the app never picks one.
final class AmbiguousLink extends LinkResolution {
  const AmbiguousLink(this.candidates);

  /// Ordered by path, so every device lists them alike.
  final List<VaultPath> candidates;
}

/// No note matches. [createAt] is where Create note puts the target, or
/// null when the target cannot be a note name, with [cannotCreate] saying
/// why.
final class UnresolvedLink extends LinkResolution {
  const UnresolvedLink({this.createAt, this.cannotCreate});

  final VaultPath? createAt;
  final String? cannotCreate;
}

/// The target can never name a note, such as a path with `..`.
final class InvalidLink extends LinkResolution {
  const InvalidLink(this.reason);

  final String reason;
}

/// Resolves wiki-link targets against the notes of a vault, as ADR-011
/// defines. Pure: it knows only the notes it was given, which are the
/// notes the tree shows (hidden entries left out).
final class NoteLinkResolver {
  NoteLinkResolver(Iterable<VaultPath> notes) {
    for (final VaultPath note in notes) {
      _notes.add((
        note,
        <String>[for (final String segment in note.segments) nameKey(segment)],
      ));
      (_byTitle[nameKey(noteTitleOf(note))] ??= <VaultPath>[]).add(note);
    }
  }

  final List<(VaultPath, List<String>)> _notes = <(VaultPath, List<String>)>[];
  final Map<String, List<VaultPath>> _byTitle = <String, List<VaultPath>>{};

  /// Resolves [target], as written in a link inside the note [from].
  LinkResolution resolve(String target, {required VaultPath from}) {
    final String t = target.trim();
    if (t.isEmpty) {
      return ResolvedLink(from);
    }
    if (t.contains(r'\')) {
      return const InvalidLink(r'A link to a note cannot contain "\".');
    }
    return t.contains('/') ? _resolvePath(t) : _resolveTitle(t, from);
  }

  LinkResolution _resolveTitle(String t, VaultPath from) {
    final List<VaultPath>? matches = _byTitle[nameKey(_withoutExtension(t))];
    if (matches != null) {
      return _outcome(matches);
    }
    return _unresolved(() => from.parent.child(noteFileNameFor(t)));
  }

  LinkResolution _resolvePath(String t) {
    final List<String> segments = (t.startsWith('/') ? t.substring(1) : t)
        .split('/')
        .map((String s) => s.trim())
        .toList();
    final String stem = _withoutExtension(segments.last).trim();
    if (stem.isEmpty ||
        segments.any((String s) => s.isEmpty || s == '.' || s == '..')) {
      return const InvalidLink(
        'A link path cannot have empty, "." or ".." parts.',
      );
    }
    final List<String> keys = <String>[
      for (final String s in segments.take(segments.length - 1)) nameKey(s),
      nameKey('$stem$noteExtension'),
    ];
    final List<VaultPath> exact = <VaultPath>[
      for (final (VaultPath note, List<String> noteKeys) in _notes)
        if (_equal(noteKeys, keys)) note,
    ];
    if (exact.isNotEmpty) {
      return _outcome(exact);
    }
    final List<VaultPath> suffix = <VaultPath>[
      for (final (VaultPath note, List<String> noteKeys) in _notes)
        if (noteKeys.length > keys.length &&
            _equal(noteKeys.sublist(noteKeys.length - keys.length), keys))
          note,
    ];
    if (suffix.isNotEmpty) {
      return _outcome(suffix);
    }
    return _unresolved(() {
      VaultPath path = VaultPath.root;
      for (final String folder in segments.take(segments.length - 1)) {
        path = path.child(folderNameFor(folder));
      }
      return path.child(noteFileNameFor(stem));
    });
  }

  static LinkResolution _outcome(List<VaultPath> matches) {
    if (matches.length == 1) {
      return ResolvedLink(matches.single);
    }
    final List<VaultPath> sorted = matches.toList()
      ..sort((VaultPath a, VaultPath b) => '$a'.compareTo('$b'));
    return AmbiguousLink(List<VaultPath>.unmodifiable(sorted));
  }

  static LinkResolution _unresolved(VaultPath Function() createAt) {
    try {
      return UnresolvedLink(createAt: createAt());
    } on InvalidEntryName catch (error) {
      return UnresolvedLink(cannotCreate: error.message);
    } on InvalidVaultPathException catch (error) {
      return UnresolvedLink(
        cannotCreate: 'This name cannot be used: ${error.reason}.',
      );
    }
  }

  static String _withoutExtension(String name) =>
      nameKey(name).endsWith(noteExtension)
      ? name.substring(0, name.length - noteExtension.length)
      : name;

  static bool _equal(List<String> a, List<String> b) {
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
