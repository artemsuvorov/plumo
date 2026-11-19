import 'vault_path.dart';

/// A change the app made to a vault's files, reported after it succeeded.
/// Derived data (the index) follows the files through these; other
/// programs' changes are found by reconciliation instead (ADR-012).
sealed class VaultChange {
  const VaultChange();
}

/// A file was written: created or replaced.
final class FileWritten extends VaultChange {
  const FileWritten(this.path);

  final VaultPath path;

  @override
  String toString() => 'written $path';
}

final class FolderCreated extends VaultChange {
  const FolderCreated(this.path);

  final VaultPath path;

  @override
  String toString() => 'folder $path';
}

/// A file or a folder (with everything in it) moved from [from] to [to].
final class EntryMoved extends VaultChange {
  const EntryMoved(this.from, this.to);

  final VaultPath from;
  final VaultPath to;

  @override
  String toString() => 'moved $from -> $to';
}

/// A file or a folder (with everything in it) was deleted.
final class EntryDeleted extends VaultChange {
  const EntryDeleted(this.path);

  final VaultPath path;

  @override
  String toString() => 'deleted $path';
}
