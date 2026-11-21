import '../../markdown/domain/wiki_link_locator.dart';
import '../../notes/domain/entry_name.dart';
import '../../vaults/domain/name_key.dart';
import '../../vaults/domain/vault_path.dart';
import '../domain/link_resolution.dart';
import 'link_offer_store.dart';
import 'link_update_plan.dart';

/// A rename or move of a note or folder, as link updates need it (ADR-011,
/// section 8): what moved where, and the vault's notes just before, as
/// its folders listed them in the same exclusive step as the move. The
/// index is not used: it can be behind the files.
final class Relocation {
  Relocation({
    required this.from,
    required this.to,
    required Iterable<VaultPath> notesBefore,
  }) : notesBefore = List<VaultPath>.unmodifiable(notesBefore);

  /// The note or folder before and after.
  final VaultPath from;
  final VaultPath to;

  /// Every note of the vault just before the move.
  final List<VaultPath> notesBefore;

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

  /// Every note right after the move, derived from [notesBefore].
  List<VaultPath> get notesAfter => <VaultPath>[
    for (final VaultPath note in notesBefore) after(note),
  ];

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
/// led to a moved note alone before and does not lead to that note now.
/// Other links are left as they are.
///
/// [notesNow] are the vault's notes as they are when the update is
/// planned, which may be long after the move; by default, as right after
/// it. [later] follows a moved note through the renames and moves made
/// since, which are still pending, to where it is now. A moved note that
/// is gone gets no links.
NewTargetOf relocatedTargets(
  Relocation relocation, {
  List<VaultPath>? notesNow,
  VaultPath Function(VaultPath note)? later,
}) {
  // Built on first use, not here: in the app that is on the scanner's
  // isolate, so the UI isolate does not key every name of a large vault.
  final List<VaultPath> afterNotes = notesNow ?? relocation.notesAfter;
  NoteLinkResolver? beforeResolver;
  NoteLinkResolver? afterResolver;
  Map<VaultPath, VaultPath>? movedNotes;
  return (VaultPath note, LocatedWikiLink link) {
    final NoteLinkResolver before = beforeResolver ??= NoteLinkResolver(
      relocation.notesBefore,
    );
    final NoteLinkResolver after = afterResolver ??= NoteLinkResolver(
      afterNotes,
    );
    final Map<VaultPath, VaultPath> moved = movedNotes ??= relocation.moved;
    final String target = link.parts.target;
    final LinkResolution was = before.resolve(
      target,
      from: relocation.before(note),
    );
    if (was is! ResolvedLink) {
      return null;
    }
    final VaultPath? movedThen = moved[was.note];
    if (movedThen == null) {
      return null;
    }
    final VaultPath movedTo = later?.call(movedThen) ?? movedThen;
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
/// shortest path suffix that does, otherwise the full vault path, with a
/// leading `/` when only that makes it a path from the root (a note at the
/// root whose title is shared, ADR-011, section 2). Null when not even
/// that leads to [note] alone, as with two entries whose names differ only
/// in case; the link is then left as it is.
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
  final String rooted = '/${<String>[...folders, last].join('/')}';
  final LinkResolution resolved = resolver.resolve(rooted, from: from);
  if (resolved is ResolvedLink && resolved.note == note) {
    return rooted;
  }
  return null;
}

/// What a rename or move leaves for the user to decide about its links.
sealed class LinkUpdateOffer {
  const LinkUpdateOffer(this.pending);

  /// The rename or move, as kept across restarts.
  final PendingRelocation pending;

  Relocation get relocation => pending.relocation;
}

/// Some links no longer lead to the moved note: Update links or Leave
/// (ADR-011, section 8, step 2). Counted from the files as they were when
/// the offer was made or the vault opened; the update is planned again
/// from the current files when the user chooses it.
final class LinksToUpdate extends LinkUpdateOffer {
  const LinksToUpdate(
    super.pending, {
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
  const LinksNotChecked(super.pending, this.reason);

  final String reason;
}
