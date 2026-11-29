/// Importing a vault that already exists remotely (F4, owner, 2026-11-29),
/// above all on an empty installation: find the vaults the provider's
/// locations hold, then create a new local vault, open it, and download
/// into it. The user names it, explicitly when the name is taken; nothing
/// is ever downloaded into an existing vault or folder.
library;

import '../../vaults/domain/vault.dart';
import '../domain/remote_directory.dart';
import '../domain/sync_binding.dart';
import '../domain/vault_identity.dart';
import 'sync_enabler.dart';
import 'sync_services.dart';
import 'sync_safety.dart';
import 'sync_setup.dart';

/// A vault a remote location holds.
final class FoundVault {
  const FoundVault({
    required this.location,
    required this.vaultId,
    this.localVault,
  });

  final RemoteLocation location;
  final StableVaultId vaultId;

  /// The vault on this device that already syncs with it, by the
  /// location's stable identity or the vault's: importing it again would
  /// make a second copy, so it is offered to open instead (owner,
  /// 2026-11-29).
  final VaultId? localVault;

  bool get syncedHere => localVault != null;

  /// What the imported vault is called unless the user says otherwise.
  String get suggestedName => location.name;
}

/// What finding read: the vaults, and the locations that could not be
/// read (each with why), so one bad repository never hides the rest.
final class FoundVaults {
  const FoundVaults(this.vaults, this.unreadable);

  final List<FoundVault> vaults;
  final Map<RemoteLocation, String> unreadable;
}

sealed class ImportResult {
  const ImportResult();
}

/// The vault was created, downloaded, and syncs.
final class ImportDone extends ImportResult {
  const ImportDone(this.vault, {required this.files});

  final Vault vault;
  final int? files;
}

/// A vault on this device already syncs with the remote vault: nothing
/// was created; the UI offers to open [vault].
final class ImportAlreadyHere extends ImportResult {
  const ImportAlreadyHere(this.vault);

  final VaultId vault;
}

/// A folder called [name] is already on this device but not in Plumo's
/// list, such as a vault removed from Plumo, whose files stay (owner,
/// 2026-11-30). Nothing was created, downloaded, or changed. With
/// [isThisVault], its sync identity is the remote vault's: the UI offers to
/// reopen it. Otherwise [why] says why it cannot be verified, and the UI
/// offers to open it as it is, choose another name, or cancel.
final class ImportFolderHere extends ImportResult {
  const ImportFolderHere(
    this.name, {
    required this.isThisVault,
    this.why,
    required this.suggestion,
  });

  final String name;
  final bool isThisVault;
  final String? why;

  /// A name no vault or folder here has.
  final String suggestion;
}

/// The existing folder is back in Plumo's list as [vault], synced again
/// without anything downloaded or overwritten, or ready for the user to
/// confirm in its sync bar ([message]).
final class ImportReopened extends ImportResult {
  const ImportReopened(this.vault, {this.message});

  final Vault vault;
  final String? message;
}

/// [name] is already a vault on this device: nothing was created. The UI
/// asks for another name, offering [suggestion].
final class ImportNameTaken extends ImportResult {
  const ImportNameTaken(this.name, this.suggestion);

  final String name;
  final String suggestion;
}

/// Nothing was created: [message] says why (a name the vault folder cannot
/// take, or the provider refused before the vault was made).
final class ImportRefused extends ImportResult {
  const ImportRefused(this.message, {this.reconnect = false});

  final String message;
  final bool reconnect;
}

/// The vault was created but not, or not certainly, filled: [vault] stays,
/// and [message] says what to do.
final class ImportIncomplete extends ImportResult {
  const ImportIncomplete(this.vault, this.message);

  final Vault vault;
  final String message;
}

/// A free name from [wanted]: itself, or "wanted 2", "wanted 3", and so
/// on, never one of [taken], compared ignoring case as Windows does.
String freeVaultName(String wanted, Iterable<String> taken) {
  final Set<String> used = <String>{
    for (final String t in taken) t.trim().toLowerCase(),
  };
  final String base = wanted.trim().isEmpty ? 'Vault' : wanted.trim();
  if (!used.contains(base.toLowerCase())) {
    return base;
  }
  for (int n = 2; ; n++) {
    final String candidate = '$base $n';
    if (!used.contains(candidate.toLowerCase())) {
      return candidate;
    }
  }
}

final class VaultImport {
  VaultImport({
    required this.setup,
    required this.bindings,
    required this.vaultNames,
    required this.create,
    required this.open,
    required this.folderIdentity,
    required this.register,
    this.unlistedFolders = _none,
  });

  static Future<List<String>> _none() async => const <String>[];

  /// The names of vault folders here that are not in Plumo's list, where a
  /// removed vault's folder is looked for by its identity.
  final Future<List<String>> Function() unlistedFolders;

  final SyncSetup setup;
  final SyncBindingStore bindings;

  /// The names of the vaults registered on this device.
  final Future<List<String>> Function() vaultNames;

  /// Creates a new, empty vault called [name]; throws
  /// [VaultImportRejected] with the user's message when it cannot.
  final Future<Vault> Function(String name) create;

  /// Opens [vault], so that its sync is attached; throws
  /// [VaultImportRejected] when it cannot.
  final Future<void> Function(VaultId vault) open;

  /// For a vault folder called [name] that exists on this device but is
  /// not in Plumo's list: what its `.plumo/vault.json` says. Null when
  /// there is no such folder.
  final Future<IdentityRead?> Function(String name) folderIdentity;

  /// Puts the existing folder called [name] back in Plumo's list, as it
  /// is; throws [VaultImportRejected] when it cannot.
  final Future<Vault> Function(String name) register;

  SyncServices get _sync => setup.sync;

  Future<VaultId?> _alreadyHere(FoundVault found) async {
    final List<VaultId> registered = await _sync.registeredVaults();
    return (await vaultsBoundToRemote(
          bindings,
          remoteKeyOf(found.location.hosted, found.location.url),
          registered: registered,
        )).firstOrNull ??
        (await bindings.load()).bindings
            .where(
              (SyncBinding b) =>
                  b.vaultId == found.vaultId && registered.contains(b.vault),
            )
            .map((SyncBinding b) => b.vault)
            .firstOrNull;
  }

  RemoteDirectory get _directory => setup.directory;

  /// The vaults in every location the account reaches. Failures to list
  /// are [RemoteDirectoryFailure]s; a location that cannot be read is
  /// reported in [FoundVaults.unreadable].
  /// Whether a vault removed from Plumo keeps a binding to [found]'s
  /// remote, or to its vault.
  Future<bool> _removedHere(FoundVault found) async {
    final Set<VaultId> registered = (await _sync.registeredVaults()).toSet();
    final String? key = remoteKeyOf(found.location.hosted, found.location.url);
    return (await bindings.load()).bindings.any(
      (SyncBinding b) =>
          !registered.contains(b.vault) &&
          (b.remoteKey == key || b.vaultId == found.vaultId),
    );
  }

  /// A name no vault and no folder here has.
  Future<String> _freeName(String wanted, List<String> names) async {
    final List<String> taken = <String>[...names];
    String candidate = freeVaultName(wanted, taken);
    while (await folderIdentity(candidate) != null) {
      taken.add(candidate);
      candidate = freeVaultName(wanted, taken);
    }
    return candidate;
  }

  /// Reopens the folder called [name], which holds [found]'s vault, as it
  /// is (owner, 2026-11-30): back in Plumo's list, then its earlier sync is
  /// relinked to it, or, without one, Reconnect compares it with the
  /// remote, keeping both versions of anything that differs. Nothing is
  /// downloaded into it or overwritten.
  Future<ImportResult> reopen(FoundVault found, String name) async {
    if (await _alreadyHere(found) case final VaultId already) {
      return ImportAlreadyHere(already);
    }
    final IdentityRead? there = await folderIdentity(name);
    if (there is! IdentityFound || there.identity.vaultId != found.vaultId) {
      return const ImportRefused(
        'That folder no longer holds this vault. Nothing was changed.',
      );
    }
    final Vault vault;
    try {
      vault = await register(name);
      await open(vault.id);
    } on VaultImportRejected catch (e) {
      return ImportRefused(e.message);
    }
    // Its earlier sync, kept when the vault was removed from Plumo.
    if (await _sync.relinkOffer(vault.id) case final preview?) {
      if (preview.massDeletion != null) {
        return ImportReopened(
          vault,
          message:
              '"${vault.name}" is back. Most of its notes are missing '
              'compared with its last sync: confirm Relink in its sync bar '
              'to sync it again.',
        );
      }
      await _sync.relink(preview);
      return ImportReopened(vault);
    }
    try {
      final SetupPlan plan = await setup.plan(vault.id, found.location);
      if (plan is! SetupReconnect) {
        return ImportReopened(
          vault,
          message:
              '"${vault.name}" is back, not synced yet: '
              '${plan is SetupRefused ? plan.reason : 'set up sync from its '
                        'sync bar.'}',
        );
      }
      return switch (await setup.run(vault, plan)) {
        SetupDone() => ImportReopened(vault),
        SetupNotPublished(:final String message) ||
        SetupFailed(:final String message) => ImportReopened(
          vault,
          message: '"${vault.name}" is back, not synced yet: $message',
        ),
      };
    } on RemoteDirectoryFailure catch (e) {
      return ImportReopened(
        vault,
        message: '"${vault.name}" is back, not synced yet: ${e.message}',
      );
    }
  }

  /// Puts the existing folder called [name] back in Plumo's list as it
  /// is, without sync: for a folder that could not be verified.
  Future<ImportResult> openExisting(String name) async {
    try {
      final Vault vault = await register(name);
      await open(vault.id);
      return ImportReopened(
        vault,
        message:
            '"${vault.name}" is open as it is. It is not synced; nothing was '
            'downloaded or changed.',
      );
    } on VaultImportRejected catch (e) {
      return ImportRefused(e.message);
    }
  }

  Future<FoundVaults> find() async {
    final Set<VaultId> registered = (await _sync.registeredVaults()).toSet();
    final List<SyncBinding> here = <SyncBinding>[
      for (final SyncBinding b in (await bindings.load()).bindings)
        if (registered.contains(b.vault)) b,
    ];
    VaultId? localOf(RemoteLocation l, StableVaultId id) {
      final String? key = remoteKeyOf(l.hosted, l.url);
      return here
          .where((SyncBinding b) => b.remoteKey == key || b.vaultId == id)
          .map((SyncBinding b) => b.vault)
          .firstOrNull;
    }

    final List<FoundVault> vaults = <FoundVault>[];
    final Map<RemoteLocation, String> unreadable = <RemoteLocation, String>{};
    for (final RemoteLocation l in await _directory.locations()) {
      try {
        if (await _directory.contentsOf(l) case RemoteHoldsVault(
          :final StableVaultId vaultId,
        )) {
          vaults.add(
            FoundVault(
              location: l,
              vaultId: vaultId,
              localVault: localOf(l, vaultId),
            ),
          );
        }
      } on RemoteDirectoryFailure catch (e) {
        unreadable[l] = e.message;
      }
    }
    return FoundVaults(vaults, unreadable);
  }

  /// Imports [found] as a new vault called [name].
  Future<ImportResult> run(
    FoundVault found,
    String name, {
    EnableProgress? onProgress,
  }) async {
    // Checked again now: another import or setup may have bound it.
    if (await _alreadyHere(found) case final VaultId already) {
      return ImportAlreadyHere(already);
    }
    // A vault removed from Plumo kept its binding: it is reopened, never
    // replaced by a new vault on the same remote (owner, 2026-11-30).
    if (await _removedHere(found)) {
      for (final String folder in await unlistedFolders()) {
        if (await folderIdentity(folder)
            case IdentityFound(:final VaultIdentity identity)
            when identity.vaultId == found.vaultId) {
          return ImportFolderHere(
            folder,
            isThisVault: true,
            suggestion: folder,
          );
        }
      }
      return const ImportRefused(
        'This vault was on this device before and still has its sync data '
        'here, but its folder is not where Plumo keeps vaults. Open that '
        'folder to bring it back; no other vault may sync with it.',
      );
    }
    final String wanted = name.trim();
    final List<String> names = await vaultNames();
    if (names.any(
      (String n) => n.trim().toLowerCase() == wanted.toLowerCase(),
    )) {
      return ImportNameTaken(wanted, freeVaultName(wanted, names));
    }
    // A folder of that name, not in the list: never downloaded into,
    // never overwritten; looked at first (owner, 2026-11-30).
    if (await folderIdentity(wanted) case final IdentityRead there) {
      final String suggestion = await _freeName(wanted, names);
      return switch (there) {
        IdentityFound(:final VaultIdentity identity)
            when identity.vaultId == found.vaultId =>
          ImportFolderHere(wanted, isThisVault: true, suggestion: suggestion),
        IdentityFound() => ImportFolderHere(
          wanted,
          isThisVault: false,
          why: 'It holds another vault.',
          suggestion: suggestion,
        ),
        IdentityMissing() => ImportFolderHere(
          wanted,
          isThisVault: false,
          why:
              'It has no sync identity, so Plumo cannot tell whether it '
              'is this vault.',
          suggestion: suggestion,
        ),
        IdentityUnreadable() => ImportFolderHere(
          wanted,
          isThisVault: false,
          why: 'Its sync identity cannot be read.',
          suggestion: suggestion,
        ),
      };
    }
    final Vault vault;
    try {
      vault = await create(wanted);
    } on VaultImportRejected catch (e) {
      return ImportRefused(e.message);
    }
    String incomplete(String why) =>
        'The vault "${vault.name}" was created, but $why';
    try {
      await open(vault.id);
      final SetupPlan plan = await setup.plan(vault.id, found.location);
      if (plan is! SetupDownload || plan.vaultId != found.vaultId) {
        return ImportIncomplete(
          vault,
          incomplete(switch (plan) {
            SetupRefused(:final String reason) =>
              'nothing was downloaded: '
                  '$reason',
            _ =>
              '${found.location.displayName} no longer holds the vault '
                  'it held. Nothing was downloaded.',
          }),
        );
      }
      return switch (await setup.run(vault, plan, onProgress: onProgress)) {
        SetupDone(:final int? files) => ImportDone(vault, files: files),
        SetupNotPublished(:final String message) => ImportIncomplete(
          vault,
          message,
        ),
        SetupFailed(:final String message) => ImportIncomplete(
          vault,
          incomplete(
            'the download did not finish: $message Open it and set up '
            'sync again; an empty vault can be downloaded into.',
          ),
        ),
      };
    } on RemoteDirectoryFailure catch (e) {
      return ImportIncomplete(
        vault,
        incomplete('nothing was downloaded: ${e.message}'),
      );
    } on VaultImportRejected catch (e) {
      return ImportIncomplete(
        vault,
        incomplete('it could not be opened: ${e.message}'),
      );
    }
  }
}

/// [create] could not make the vault; [message] is for the user.
final class VaultImportRejected implements Exception {
  const VaultImportRejected(this.message);

  final String message;
}
