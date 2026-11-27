import 'dart:io';

import '../../data_root/domain/data_area.dart';
import 'json_workspace_layout_store.dart';

/// The saved workspace layouts' area of the data root (ADR-016, section 1).
final class WorkspaceLayoutArea implements DataArea {
  WorkspaceLayoutArea(this._store, {required this.path});

  final JsonWorkspaceLayoutStore _store;

  /// The layouts' folder, relative to the root.
  final String path;

  @override
  String get name => 'workspace';

  @override
  AreaGroup get group => AreaGroup.durable;

  @override
  List<String> get paths => <String>[path];

  @override
  Future<void> prepare() => _store.closeForMove();

  @override
  Future<AreaValidation> validate(String root) async => validationOf(
    await JsonWorkspaceLayoutStore.problemsIn(
      Directory(resolveAreaPath(root, path)),
    ),
    group,
  );
}
