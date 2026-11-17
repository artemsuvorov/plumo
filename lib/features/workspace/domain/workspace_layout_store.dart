import '../../vaults/domain/vault.dart';
import 'workspace_snapshot.dart';

/// What loading a vault's saved layout found.
final class LayoutLoad {
  const LayoutLoad(this.snapshot, {this.problem});

  /// Null when there is no usable saved layout.
  final WorkspaceSnapshot? snapshot;

  /// Set when a saved layout could not be used; says what happened to it.
  final String? problem;
}

/// Where each vault's workspace layout is kept. App metadata: in app
/// support storage, never inside a vault.
abstract interface class WorkspaceLayoutStore {
  /// Never throws for a missing, damaged, or unknown file: those give no
  /// snapshot and, for the last two, a [LayoutLoad.problem].
  Future<LayoutLoad> load(VaultId vault);

  /// Throws [LayoutNotSaved] when the layout cannot be written.
  Future<void> save(VaultId vault, WorkspaceSnapshot snapshot);
}

final class LayoutNotSaved implements Exception {
  const LayoutNotSaved(this.message);

  final String message;

  @override
  String toString() => 'LayoutNotSaved: $message';
}

/// Keeps layouts in memory only; for tests and when no store is given.
final class InMemoryWorkspaceLayoutStore implements WorkspaceLayoutStore {
  final Map<String, WorkspaceSnapshot> saved = <String, WorkspaceSnapshot>{};

  @override
  Future<LayoutLoad> load(VaultId vault) async =>
      LayoutLoad(saved[vault.value]);

  @override
  Future<void> save(VaultId vault, WorkspaceSnapshot snapshot) async =>
      saved[vault.value] = snapshot;
}
