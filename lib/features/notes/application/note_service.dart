import '../../vaults/application/serialized_vault_storage.dart';
import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/entry_name.dart';

/// A note or folder action the user asked for that cannot be done as
/// requested. [message] can be shown as it is.
final class NoteActionRejected implements Exception {
  const NoteActionRejected(this.message);

  final String message;

  @override
  String toString() => 'NoteActionRejected: $message';
}

/// The lifecycle of notes and folders in one vault.
///
/// There is one service per vault. Every operation that checks before it
/// changes something runs as one exclusive step of the vault's write queue
/// (see [SerializedVaultStorage.barrier]).
///
/// Methods throw [NoteActionRejected] for rule violations and
/// [StorageFailure] for storage problems.
class NoteService {
  NoteService(this._storage);

  final SerializedVaultStorage _storage;

  /// Read access to the vault's files, for listing.
  VaultStorage get storage => _storage;

  /// Creates an empty note titled [title] in [folder] and returns its path.
  Future<VaultPath> createNote(VaultPath folder, String title) async {
    final String name = _validated(() => noteFileNameFor(title));
    return _storage.barrier((VaultStorage inner) async {
      await _ensureNameFree(inner, folder, name);
      final VaultPath note = folder.child(name);
      await inner.writeBytes(note, const <int>[], overwrite: false);
      return note;
    });
  }

  /// Creates an empty folder named [name] in [parent] and returns its path.
  Future<VaultPath> createFolder(VaultPath parent, String name) async {
    final String folderName = _validated(() => folderNameFor(name));
    return _storage.barrier((VaultStorage inner) async {
      await _ensureNameFree(inner, parent, folderName);
      final VaultPath folder = parent.child(folderName);
      await inner.createDirectory(folder);
      return folder;
    });
  }

  static String _validated(String Function() name) {
    try {
      return name();
    } on InvalidEntryName catch (error) {
      throw NoteActionRejected(error.message);
    }
  }

  /// Rejects [name] when [folder] already has an entry with that name in any
  /// letter case, other than [except]. Applied on every platform, so a vault
  /// never holds two names that Windows could not tell apart.
  static Future<void> _ensureNameFree(
    VaultStorage storage,
    VaultPath folder,
    String name, {
    VaultPath? except,
  }) async {
    for (final VaultEntry entry in await storage.list(folder)) {
      if (entry.path != except && sameNameIgnoringCase(entry.path.name, name)) {
        throw NoteActionRejected(
          '"${entry.path.name}" already exists in this folder.',
        );
      }
    }
  }
}
