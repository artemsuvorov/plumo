/// The generic data-root manager (ADR-016, sections 1 and 7): it knows the
/// registered areas only through [DataArea]. It prepares them in order,
/// validates a root area by area, decides whether a move may go on, and
/// drops rebuildable areas that failed. Nothing here knows a subsystem's
/// files, and nothing is specific to Git or any sync provider.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/data_area.dart';

/// What preparing the areas gave.
sealed class PrepareResult {
  const PrepareResult();
}

/// Every area is a consistent snapshot.
final class PrepareDone extends PrepareResult {
  const PrepareDone();

  @override
  String toString() => 'PrepareDone';
}

/// [area] could not be prepared, so no move may go on. The areas before
/// it are prepared and stay so; the ones after it were not touched.
final class PrepareFailed extends PrepareResult {
  const PrepareFailed(this.area, this.error);

  final String area;
  final Object error;

  @override
  String toString() => 'PrepareFailed($area: $error)';
}

/// Every area's validation of one root, in registration order.
final class RootValidation {
  const RootValidation(this.results);

  final Map<String, AreaValidation> results;

  /// The areas whose data is invalid. Any one of them stops a move.
  List<String> get blocking => <String>[
    for (final MapEntry<String, AreaValidation> e in results.entries)
      if (e.value is AreaInvalid) e.key,
  ];

  /// The areas to drop and rebuild before the root is used.
  List<String> get toRebuild => <String>[
    for (final MapEntry<String, AreaValidation> e in results.entries)
      if (e.value is AreaRebuildable) e.key,
  ];

  /// Whether a move may switch to the validated root.
  bool get allowsSwitch => blocking.isEmpty;

  @override
  String toString() => 'RootValidation($results)';
}

final class DataRootManager {
  /// Over [areas], prepared and validated in this order. Names must be
  /// unique, and no area's path may contain another's.
  DataRootManager(List<DataArea> areas) : areas = List.unmodifiable(areas) {
    final Set<String> names = <String>{};
    final List<(String, String)> owned = <(String, String)>[];
    for (final DataArea area in areas) {
      if (!names.add(area.name)) {
        throw ArgumentError('two areas are called ${area.name}');
      }
      for (final String path in area.paths) {
        if (path.isEmpty || p.posix.isAbsolute(path) || path.contains(r'\')) {
          throw ArgumentError('${area.name}: "$path" is not a relative path');
        }
        for (final (String other, String otherPath) in owned) {
          if (otherPath == path ||
              p.posix.isWithin(otherPath, path) ||
              p.posix.isWithin(path, otherPath)) {
            throw ArgumentError('${area.name} and $other share "$path"');
          }
        }
        owned.add((area.name, path));
      }
    }
  }

  final List<DataArea> areas;
  final Set<String> _prepared = <String>{};

  /// Whether every area is prepared.
  bool get prepared => _prepared.length == areas.length;

  /// Prepares the areas in order, stopping at the first that fails. A
  /// later call goes on from the areas not yet prepared; once all are,
  /// it does nothing more.
  Future<PrepareResult> prepare() async {
    for (final DataArea area in areas) {
      if (_prepared.contains(area.name)) {
        continue;
      }
      try {
        await area.prepare();
      } on Object catch (error) {
        return PrepareFailed(area.name, error);
      }
      _prepared.add(area.name);
    }
    return const PrepareDone();
  }

  /// Validates every area in [root], reading only. An area whose check
  /// throws is invalid if durable, and rebuildable otherwise; a
  /// rebuildable or log area is never reported invalid.
  Future<RootValidation> validate(String root) async {
    final Map<String, AreaValidation> results = <String, AreaValidation>{};
    for (final DataArea area in areas) {
      AreaValidation result;
      try {
        result = await area.validate(root);
      } on Object catch (error) {
        result = AreaInvalid('the check failed: $error');
      }
      if (result is AreaInvalid && area.group != AreaGroup.durable) {
        result = AreaRebuildable(result.reason);
      }
      results[area.name] = result;
    }
    return RootValidation(results);
  }

  /// Deletes, in [root], the data of the areas [validation] marked for
  /// rebuilding, and returns their names. A durable area is never
  /// deleted, whatever [validation] says.
  Future<List<String>> discardRebuildable(
    String root,
    RootValidation validation,
  ) async {
    final List<String> discarded = <String>[];
    for (final DataArea area in areas) {
      if (area.group == AreaGroup.durable ||
          validation.results[area.name] is! AreaRebuildable) {
        continue;
      }
      for (final String path in area.paths) {
        final String target = p.joinAll(<String>[root, ...p.posix.split(path)]);
        switch (await FileSystemEntity.type(target, followLinks: false)) {
          case FileSystemEntityType.notFound:
            break;
          case FileSystemEntityType.directory:
            await Directory(target).delete(recursive: true);
          default:
            await File(target).delete();
        }
      }
      discarded.add(area.name);
    }
    return discarded;
  }
}
