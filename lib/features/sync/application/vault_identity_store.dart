/// Reads and writes a vault's identity through Plumo's storage, and the
/// identity check that runs before any provider call (ADR-015, section 3).
library;

import 'dart:typed_data';

import '../../vaults/domain/vault_path.dart';
import '../../vaults/domain/vault_storage.dart';
import '../domain/vault_identity.dart';

final VaultPath _identityFile = VaultPath.parse(vaultIdentityPath);

/// Reads `.plumo/vault.json` from [storage]. Throws [VaultUnavailable]
/// when the vault folder itself cannot be reached.
Future<IdentityRead> readVaultIdentity(VaultStorage storage) async {
  final Uint8List bytes;
  try {
    bytes = await storage.readBytes(_identityFile);
  } on EntryNotFound {
    return const IdentityMissing();
  } on WrongEntryKind {
    return const IdentityUnreadable('.plumo/vault.json is not a file');
  } on UnsupportedEntry {
    return const IdentityUnreadable('.plumo/vault.json is a link');
  }
  return decodeVaultIdentity(bytes);
}

/// Writes [identity] to `.plumo/vault.json`, atomically, creating
/// `.plumo/` if needed. Only sync writes it (ADR-015, section 6).
Future<void> writeVaultIdentity(
  VaultStorage storage,
  VaultIdentity identity,
) async {
  final VaultPath folder = _identityFile.parent;
  if (await storage.stat(folder) == null) {
    await storage.createDirectory(folder);
  }
  await storage.writeBytes(_identityFile, identity.encode());
}

/// What the identity check found (ADR-015, section 3).
sealed class IdentityCheck {
  const IdentityCheck();
}

/// The folder is the synced vault: Git may be asked about it.
final class IdentityMatches extends IdentityCheck {
  const IdentityMatches();

  @override
  String toString() => 'IdentityMatches';
}

/// "Vault folder not found": sync is off for the vault, and nothing is
/// read as deleted.
final class VaultFolderMissing extends IdentityCheck {
  const VaultFolderMissing();

  @override
  String toString() => 'VaultFolderMissing';
}

/// "This folder is not the synced vault": it has no identity, another
/// vault's, or one that cannot be read.
final class NotTheSyncedVault extends IdentityCheck {
  const NotTheSyncedVault(this.found);

  /// What the folder holds instead: [IdentityMissing], [IdentityUnreadable],
  /// or [IdentityFound] with another ID.
  final IdentityRead found;

  @override
  String toString() => 'NotTheSyncedVault($found)';
}

/// Checks that [storage]'s folder exists and carries [expected]. Reads
/// only. Nothing is staged, committed, or pushed unless this is
/// [IdentityMatches].
Future<IdentityCheck> checkVaultIdentity(
  VaultStorage storage,
  StableVaultId expected,
) async {
  try {
    await storage.checkAccess();
    final IdentityRead read = await readVaultIdentity(storage);
    if (read is IdentityFound && read.identity.vaultId == expected) {
      return const IdentityMatches();
    }
    return NotTheSyncedVault(read);
  } on VaultUnavailable {
    return const VaultFolderMissing();
  }
}
