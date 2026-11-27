import 'dart:io';

import '../../data_root/domain/data_area.dart';
import 'vault_indexes.dart';

/// The search indexes' area of the data root (ADR-016, section 1; ADR-012):
/// derived from the notes, so it is rebuilt, never a reason to stop.
final class IndexArea implements DataArea {
  IndexArea(this._indexes, {required this.path});

  final VaultIndexes _indexes;

  /// The indexes' folder, relative to the root.
  final String path;

  @override
  String get name => 'indexes';

  @override
  AreaGroup get group => AreaGroup.rebuildable;

  @override
  List<String> get paths => <String>[path];

  /// Closes every index after checkpointing its database, and starts no
  /// indexing, reconciliation, or sweep afterwards.
  @override
  Future<void> prepare() => _indexes.closeForMove();

  @override
  Future<AreaValidation> validate(String root) async => validationOf(
    await VaultIndexes.problemsIn(Directory(resolveAreaPath(root, path))),
    group,
  );
}
