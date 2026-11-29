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
import 'sync_setup.dart';

/// A vault a remote location holds.
final class FoundVault {
  const FoundVault({
    required this.location,
    required this.vaultId,
    required this.syncedHere,
  });

  final RemoteLocation location;
  final StableVaultId vaultId;

  /// A vault on this device already syncs with it: importing it again
  /// would make a second copy, so it is shown, not offered.
  final bool syncedHere;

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
  });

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

  RemoteDirectory get _directory => setup.directory;

  /// The vaults in every location the account reaches. Failures to list
  /// are [RemoteDirectoryFailure]s; a location that cannot be read is
  /// reported in [FoundVaults.unreadable].
  Future<FoundVaults> find() async {
    final Set<String> here = <String>{
      for (final SyncBinding b in (await bindings.load()).bindings)
        b.vaultId.value,
    };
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
              syncedHere: here.contains(vaultId.value),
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
    final String wanted = name.trim();
    final List<String> names = await vaultNames();
    if (names.any(
      (String n) => n.trim().toLowerCase() == wanted.toLowerCase(),
    )) {
      return ImportNameTaken(wanted, freeVaultName(wanted, names));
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
