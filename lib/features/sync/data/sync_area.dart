import 'dart:io';

import '../../data_root/domain/data_area.dart';
import '../domain/sync_binding.dart';
import 'git/git_directory_check.dart';
import 'json_sync_bindings.dart';

/// The sync subsystem's area of the data root (ADR-016, section 1;
/// ADR-015, section 1): bindings and their Git directories. Durable: the Git
/// directory is the only copy of unpushed history, never a cache.
final class SyncArea implements DataArea {
  SyncArea(this._bindings, {required this.path, this.stopWork});

  final JsonSyncBindings _bindings;

  /// The sync area's folder, relative to the root.
  final String path;

  /// Stops sync's background work and closes its repositories; null while
  /// nothing runs it (M6 slice 3).
  final Future<void> Function()? stopWork;

  @override
  String get name => 'sync';

  @override
  AreaGroup get group => AreaGroup.durable;

  @override
  List<String> get paths => <String>[path];

  @override
  Future<void> prepare() async {
    await stopWork?.call();
    await _bindings.closeForMove();
  }

  /// No sync data is valid. Every binding must read, and its Git directory
  /// must open on its target with its recorded revisions. A missing Git
  /// directory is invalid here, never "no sync data", which would start a
  /// re-initialization (ADR-016, "ADR-015" in Consequences).
  @override
  Future<AreaValidation> validate(String root) async {
    final JsonSyncBindings there = JsonSyncBindings(
      Directory(resolveAreaPath(root, path)),
    );
    final BindingsRead read = await there.load();
    final Map<String, String> problems = <String, String>{
      ...read.problems,
      ...await gitDirectoryProblems(<GitDirectoryExpectation>[
        for (final SyncBinding b in read.bindings)
          // A history set aside is not there to check; recovery replaces it.
          if (b.historySetAside == null)
            (
              name: b.bindingId,
              gitDir: there.gitDirOf(b.bindingId),
              target: b.target,
              revisions: <String>[?b.firstRevision, ?b.lastPushed],
            ),
      ]),
    };
    return validationOf(problems, group);
  }
}
