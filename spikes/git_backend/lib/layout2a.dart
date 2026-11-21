// M5 slice 3 (follow-up): backend-independent pieces of layout 2a (ADR-015):
// the synchronized vault identity, the local sync binding, and the checks
// that run before Git is allowed to look at a vault.
//
// Spike code: formats and names here are prototypes, not Plumo's.

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Synchronized, versioned vault metadata: `.plumo/vault.json` at the vault
/// root, committed with the notes. Travels with the vault to every device.
final class VaultIdentity {
  const VaultIdentity(this.vaultId, {this.formatVersion = 1});

  final String vaultId;
  final int formatVersion;

  static const String relativePath = '.plumo/vault.json';

  static VaultIdentity? read(String vaultRoot) {
    final File f = File(p.join(vaultRoot, '.plumo', 'vault.json'));
    if (!f.existsSync()) {
      return null;
    }
    try {
      final Map<String, Object?> json =
          jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
      return VaultIdentity(
        json['vaultId']! as String,
        formatVersion: json['format']! as int,
      );
    } on Object {
      return null;
    }
  }

  void write(String vaultRoot) {
    final File f = File(p.join(vaultRoot, '.plumo', 'vault.json'));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync('{"format": $formatVersion, "vaultId": "$vaultId"}\n');
  }

  /// The remote branch of this vault: derived from the stable ID only,
  /// never from the vault's name, which can change and can contain
  /// characters a branch name cannot.
  String get branch => 'vaults/$vaultId';
}

/// Local app state in app support: which Git directory serves which vault
/// folder on this device. Never synchronized.
final class SyncBinding {
  const SyncBinding({
    required this.bindingId,
    required this.vaultId,
    required this.gitDir,
    required this.workTree,
    this.lastPushed,
  });

  final String bindingId;
  final String vaultId;
  final String gitDir;
  final String workTree;

  /// The commit last confirmed on the remote, so a reset or replaced Git
  /// directory can be told apart from ordinary history.
  final String? lastPushed;

  SyncBinding relinkedTo(String folder) => SyncBinding(
    bindingId: bindingId,
    vaultId: vaultId,
    gitDir: gitDir,
    workTree: folder,
    lastPushed: lastPushed,
  );
}

sealed class WorkTreeCheck {
  const WorkTreeCheck();
}

final class WorkTreeOk extends WorkTreeCheck {
  const WorkTreeOk();
}

/// The folder is gone: moved, renamed, or on a drive that is not there.
final class WorkTreeMissing extends WorkTreeCheck {
  const WorkTreeMissing();
}

/// The folder exists but holds no readable identity.
final class WorkTreeWithoutIdentity extends WorkTreeCheck {
  const WorkTreeWithoutIdentity();
}

/// The folder is another vault.
final class WorkTreeOfOtherVault extends WorkTreeCheck {
  const WorkTreeOfOtherVault(this.foundVaultId);
  final String foundVaultId;
}

/// Runs before Git looks at [folder] for [binding]. Anything but
/// [WorkTreeOk] stops the sync with an explanation; none of these is ever
/// read as "the notes were deleted".
WorkTreeCheck checkWorkTree(SyncBinding binding, String folder) {
  if (!Directory(folder).existsSync()) {
    return const WorkTreeMissing();
  }
  final VaultIdentity? identity = VaultIdentity.read(folder);
  if (identity == null) {
    return const WorkTreeWithoutIdentity();
  }
  if (identity.vaultId != binding.vaultId) {
    return WorkTreeOfOtherVault(identity.vaultId);
  }
  return const WorkTreeOk();
}

/// Relink vault: attach [binding] to a folder the user picked. Refused
/// unless the folder carries the same vault identity; the binding is only
/// changed after that check.
SyncBinding relink(SyncBinding binding, String folder) {
  final WorkTreeCheck check = checkWorkTree(binding, folder);
  if (check is! WorkTreeOk) {
    throw StateError('relink refused: ${check.runtimeType}');
  }
  return binding.relinkedTo(folder);
}

/// Whether a set of changes about to be committed needs the user's
/// explicit confirmation, with a preview and the count of affected notes:
/// it deletes more than half of the [trackedNotes] HEAD has, whatever the
/// vault's size and whatever the cause (owner, 2026-11-22).
bool needsDeletionConfirmation(List<String> statusLines, int trackedNotes) {
  final int deleted = statusLines
      .where((String l) => l.startsWith('D') || l.startsWith(' D'))
      .length;
  return trackedNotes > 0 && deleted * 2 > trackedNotes;
}

/// Folders on this device that carry the same vault ID. Moving keeps the
/// ID (one folder, relinked); a copy carries it too, so two folders with
/// one ID are a copy that has not been told apart yet. Plumo syncs neither
/// silently: the user relinks one or makes the other an independent vault.
Map<String, List<String>> duplicateIdentities(Iterable<String> folders) {
  final Map<String, List<String>> byId = <String, List<String>>{};
  for (final String folder in folders) {
    final VaultIdentity? id = VaultIdentity.read(folder);
    if (id != null) {
      (byId[id.vaultId] ??= <String>[]).add(folder);
    }
  }
  byId.removeWhere((String _, List<String> f) => f.length < 2);
  return byId;
}

/// "Make an independent copy": the copy gets a new vault ID and no sync
/// binding; it starts syncing, if the user wants, as a new vault with its
/// own branch. No note is changed.
VaultIdentity makeIndependentCopy(String copyFolder, String newVaultId) {
  final VaultIdentity fresh = VaultIdentity(newVaultId);
  fresh.write(copyFolder);
  return fresh;
}

/// Conflict copies (prototype rule for the conflict-copy ADR): a copy is
/// recognized by its record in `.plumo/conflicts/`, never by its name
/// alone. While a sync is applying files, a file whose name carries a
/// conflict ID but whose record has not arrived yet is held back, so it is
/// never shown as an ordinary note.
enum CopyClass { ordinary, conflictCopy, heldBack }

final RegExp conflictIdInName = RegExp(r'\(conflict ([0-9a-f]{12})\)\.md$');

CopyClass classifyCopy({
  required String path,
  required Set<String> recordedIds,
  required bool applyInProgress,
}) {
  final Match? m = conflictIdInName.firstMatch(path);
  if (m == null) {
    return CopyClass.ordinary;
  }
  if (recordedIds.contains(m.group(1))) {
    return CopyClass.conflictCopy;
  }
  return applyInProgress ? CopyClass.heldBack : CopyClass.ordinary;
}
