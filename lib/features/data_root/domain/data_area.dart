/// One subsystem's part of the app data root (ADR-016, section 1). The
/// data-root manager knows areas only through this contract; what an area
/// holds, and what valid means for it, stay with its subsystem.
library;

import 'package:path/path.dart' as p;

/// How an area may be treated when its data cannot be used.
enum AreaGroup {
  /// Never discarded automatically: registry, settings, workspace state,
  /// link-update journals and offers, and sync data.
  durable,

  /// Derived data that may be dropped and rebuilt, such as indexes.
  rebuildable,

  /// Diagnostics, droppable by age or size.
  logs,
}

/// What an area found in a root.
sealed class AreaValidation {
  const AreaValidation();
}

/// The area's data is there and usable, or there is none, which is valid.
final class AreaValid extends AreaValidation {
  const AreaValid();

  @override
  String toString() => 'AreaValid';
}

/// The data cannot be used but can be dropped and built again.
final class AreaRebuildable extends AreaValidation {
  const AreaRebuildable(this.reason);

  final String reason;

  @override
  String toString() => 'AreaRebuildable($reason)';
}

/// The data cannot be used and must not be dropped.
final class AreaInvalid extends AreaValidation {
  const AreaInvalid(this.reason);

  final String reason;

  @override
  String toString() => 'AreaInvalid($reason)';
}

/// The contract a subsystem implements for its area.
abstract interface class DataArea {
  /// A stable name, unique among the areas.
  String get name;

  AreaGroup get group;

  /// The paths the area owns, relative to the root, with `/` separators:
  /// files or folders. A move copies them; a discarded rebuildable area
  /// loses them.
  List<String> get paths;

  /// Makes the area a consistent snapshot before a move: stop new writes,
  /// flush pending ones, checkpoint and close databases, stop background
  /// work, and keep it all stopped. Safe to call more than once.
  Future<void> prepare();

  /// Checks the area's data in [root], reading only: it never creates,
  /// repairs, sets aside, or deletes anything there.
  Future<AreaValidation> validate(String root);
}

/// Where each area's data is, relative to a root.
final class AreaLayout {
  const AreaLayout({
    required this.registry,
    required this.settings,
    required this.workspace,
    required this.indexes,
    required this.linkJournals,
    required this.linkOffers,
    required this.sync,
  });

  /// A data root on Windows: one folder per area (owner, 2026-11-28).
  static const AreaLayout dataRoot = AreaLayout(
    registry: 'vaults/registry.json',
    settings: 'settings/settings.json',
    workspace: 'workspace',
    indexes: 'indexes',
    linkJournals: 'links/journals',
    linkOffers: 'links/offers',
    sync: 'sync',
  );

  /// Android's support directory, unchanged (ADR-016, section 2), and the
  /// Roaming folder of installations before ADR-016, which is moved with
  /// a fixed mapping onto [dataRoot].
  static const AreaLayout legacy = AreaLayout(
    registry: 'vault_registry.json',
    settings: 'settings.json',
    workspace: 'workspace',
    indexes: 'indexes',
    linkJournals: 'link_updates',
    linkOffers: 'link_offers',
    // New in M6: no existing Android path changes, and the Roaming
    // folder never held sync data, so it maps to itself.
    sync: 'sync',
  );

  final String registry;
  final String settings;
  final String workspace;
  final String indexes;
  final String linkJournals;
  final String linkOffers;

  /// Sync bindings and Git directories (M6; ADR-015, section 1).
  final String sync;

  /// Every area's path in this layout.
  List<String> get allPaths => <String>[
    registry,
    settings,
    workspace,
    indexes,
    linkJournals,
    linkOffers,
    sync,
  ];
}

/// Where [path], relative to a root in the [AreaLayout.legacy] layout,
/// goes in a root in the [AreaLayout.dataRoot] layout: each area's path
/// to its new one, with everything below it; anything that belongs to no
/// area keeps its path. The one-time move from the Roaming folder uses it
/// (owner, 2026-11-28).
String legacyToDataRoot(String path) {
  const AreaLayout from = AreaLayout.legacy;
  const AreaLayout to = AreaLayout.dataRoot;
  for (int i = 0; i < from.allPaths.length; i++) {
    final String old = from.allPaths[i];
    if (path == old) {
      return to.allPaths[i];
    }
    if (path.startsWith('$old/')) {
      return '${to.allPaths[i]}${path.substring(old.length)}';
    }
  }
  return path;
}

/// [relative], an area path with `/` separators, inside [root].
String resolveAreaPath(String root, String relative) =>
    p.joinAll(<String>[root, ...p.posix.split(relative)]);

/// Turns a subsystem's read-only check, its problems by file, into a
/// validation result of [group].
AreaValidation validationOf(Map<String, String> problems, AreaGroup group) {
  if (problems.isEmpty) {
    return const AreaValid();
  }
  final String reason = <String>[
    for (final MapEntry<String, String> e in problems.entries)
      '${e.key}: ${e.value}',
  ].join('; ');
  return group == AreaGroup.durable
      ? AreaInvalid(reason)
      : AreaRebuildable(reason);
}
