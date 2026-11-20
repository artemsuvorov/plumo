import '../../markdown/domain/wiki_link_locator.dart';
import '../../notes/domain/entry_name.dart';
import '../../vaults/domain/name_key.dart';
import '../../vaults/domain/vault_path.dart';
import '../domain/link_resolution.dart';
import 'link_update_plan.dart';

/// A rename or move of a note or folder, as link updates need it (ADR-011,
/// section 8): what moved where, and the vault as it was just before.
final class Relocation {
  Relocation({
    required this.from,
    required this.to,
    required Iterable<VaultPath> notesBefore,
    Iterable<VaultPath>? candidatesBefore,
  }) : notesBefore = List<VaultPath>.unmodifiable(notesBefore),
       candidatesBefore = candidatesBefore == null
           ? null
           : Set<VaultPath>.unmodifiable(candidatesBefore);

  /// The note or folder before and after.
  final VaultPath from;
  final VaultPath to;

  /// Every note of the vault just before the move.
  final List<VaultPath> notesBefore;

  /// The notes that may hold a link to a moved note, as the index knew
  /// them just before the move; null to look at every note.
  final Set<VaultPath>? candidatesBefore;

  /// [path] after the move: rebased when it was [from] or inside it.
  VaultPath after(VaultPath path) {
    if (!path.isWithin(from)) {
      return path;
    }
    VaultPath result = to;
    for (final String segment in path.segments.skip(from.segments.length)) {
      result = result.child(segment);
    }
    return result;
  }

  /// [path] before the move, for a path after it.
  VaultPath before(VaultPath path) {
    if (!path.isWithin(to)) {
      return path;
    }
    VaultPath result = from;
    for (final String segment in path.segments.skip(to.segments.length)) {
      result = result.child(segment);
    }
    return result;
  }

  /// The notes that moved: old path to new path.
  Map<VaultPath, VaultPath> get moved => <VaultPath, VaultPath>{
    for (final VaultPath note in notesBefore)
      if (note.isWithin(from)) note: after(note),
  };

  /// Every note after the move, derived from [notesBefore], so it does not
  /// depend on when the index hears about the move.
  List<VaultPath> get notesAfter => <VaultPath>[
    for (final VaultPath note in notesBefore) after(note),
  ];

  /// The notes to look at, by their paths after the move.
  List<VaultPath> get candidates {
    final Set<VaultPath> known = notesBefore.toSet();
    return <VaultPath>[
      for (final VaultPath note in candidatesBefore ?? notesBefore)
        if (known.contains(note)) after(note),
    ]..sort((VaultPath a, VaultPath b) => '$a'.compareTo('$b'));
  }

  /// Whether the name changed in place, rather than the folder.
  bool get isRename => from.parent == to.parent;

  /// The note's title or the folder's name, before and after.
  String get fromName => _nameOf(from);
  String get toName => _nameOf(to);

  static String _nameOf(VaultPath p) =>
      p.name.toLowerCase().endsWith(noteExtension) ? noteTitleOf(p) : p.name;

  /// Such as `Rename "Plan" to "Roadmap"` or `Move "Plan" to Work`.
  String get description => isRename
      ? 'Rename "$fromName" to "$toName"'
      : 'Move "$fromName" to '
            '${to.parent.isRoot ? 'the vault' : '${to.parent}'}';
}

/// The new target for each link that the move breaks (ADR-011, section
/// 8, steps 1 and 3), for [LinkUpdater.plan]: a link is affected when it
/// led to a moved note before and does not lead to that note now. Other
/// links are left as they are.
NewTargetOf relocatedTargets(Relocation relocation) {
  final NoteLinkResolver before = NoteLinkResolver(relocation.notesBefore);
  final NoteLinkResolver after = NoteLinkResolver(relocation.notesAfter);
  final Map<VaultPath, VaultPath> moved = relocation.moved;
  return (VaultPath note, LocatedWikiLink link) {
    final String target = link.parts.target;
    final LinkResolution was = before.resolve(
      target,
      from: relocation.before(note),
    );
    if (was is! ResolvedLink) {
      return null;
    }
    final VaultPath? movedTo = moved[was.note];
    if (movedTo == null) {
      return null;
    }
    final LinkResolution now = after.resolve(target, from: note);
    if (now is ResolvedLink && now.note == movedTo) {
      return null;
    }
    return newLinkTarget(
      movedTo,
      from: note,
      resolver: after,
      withExtension: nameKey(target.trim()).endsWith(noteExtension),
    );
  };
}

/// How a link in [from] names [note] after a move (ADR-011, section 8,
/// step 3): the bare title if it leads to [note] alone, otherwise the
/// shortest path suffix that does, otherwise the full vault path. Null
/// when not even that leads to [note] alone, as with two entries whose
/// names differ only in case; the link is then left as it is.
String? newLinkTarget(
  VaultPath note, {
  required VaultPath from,
  required NoteLinkResolver resolver,
  bool withExtension = false,
}) {
  final List<String> folders = note.parent.segments;
  final String last = withExtension ? note.name : noteTitleOf(note);
  for (int k = 0; k <= folders.length; k++) {
    final String target = <String>[
      ...folders.sublist(folders.length - k),
      last,
    ].join('/');
    final LinkResolution resolved = resolver.resolve(target, from: from);
    if (resolved is ResolvedLink && resolved.note == note) {
      return target;
    }
  }
  return null;
}

/// What a rename or move leaves for the user to decide about its links.
sealed class LinkUpdateOffer {
  const LinkUpdateOffer(this.relocation);

  final Relocation relocation;
}

/// Some links no longer lead to the moved note: Update links or Leave
/// (ADR-011, section 8, step 2). Counted when the move was made; the plan
/// is made again from the current files when the user chooses to update.
final class LinksToUpdate extends LinkUpdateOffer {
  const LinksToUpdate(
    super.relocation, {
    required this.links,
    required this.notes,
    required this.leftOut,
  });

  final int links;
  final int notes;

  /// Notes that hold affected links but cannot be updated.
  final int leftOut;
}

/// The links could not be checked; [reason] can be shown. Nothing was
/// changed, and links that no longer lead anywhere show so.
final class LinksNotChecked extends LinkUpdateOffer {
  const LinksNotChecked(super.relocation, this.reason);

  final String reason;
}
