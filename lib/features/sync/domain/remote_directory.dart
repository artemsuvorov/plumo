/// Finding where vaults can be synced, provider-neutral (F5, owner,
/// 2026-11-29). Authentication, remote discovery, and synchronization are
/// separate steps: a provider adapter (GitHub, in M7) signs in, lists and
/// creates remote locations, reads what they hold, and prepares access to
/// them; sync decides from that what setting up or importing does
/// (`SyncSetup`), and then synchronizes. Nothing here names a provider.
library;

import 'remote_access.dart';
import 'sync_binding.dart';
import 'vault_identity.dart';

/// One place a vault can be synced with, as a provider offers it: only
/// locations sync could use are offered (for GitHub, private repositories
/// Plumo's installation reaches).
final class RemoteLocation {
  const RemoteLocation({
    required this.hosted,
    required this.url,
    required this.name,
  });

  /// The provider's stable reference, kept on the binding.
  final HostedRemote hosted;

  /// Where sync's transport reaches it.
  final String url;

  /// Its short name, such as a repository's: what an imported vault is
  /// called by default.
  final String name;

  /// Its full name, for the user, such as `octocat/notes`.
  String get displayName => hosted.displayName;

  @override
  bool operator ==(Object other) =>
      other is RemoteLocation && other.hosted == hosted && other.url == url;

  @override
  int get hashCode => Object.hash(hosted, url);

  @override
  String toString() => 'RemoteLocation($displayName)';
}

/// What a location holds, read without changing anything.
sealed class RemoteContents {
  const RemoteContents();
}

/// No vault yet: a vault can be uploaded to it.
final class RemoteHoldsNothing extends RemoteContents {
  const RemoteHoldsNothing();
}

/// Exactly one vault, whose identity was read and matches its target.
final class RemoteHoldsVault extends RemoteContents {
  const RemoteHoldsVault(this.vaultId);

  final StableVaultId vaultId;
}

/// Not usable for sync, for [reason], which the user reads: more than one
/// vault, an identity that cannot be read, or a location the provider will
/// not sync with.
final class RemoteUnusable extends RemoteContents {
  const RemoteUnusable(this.reason);

  final String reason;
}

/// A provider could not answer: [message] is for the user. With
/// [reconnect], the account must be connected again first.
final class RemoteDirectoryFailure implements Exception {
  const RemoteDirectoryFailure(this.message, {this.reconnect = false});

  final String message;
  final bool reconnect;

  @override
  String toString() => 'RemoteDirectoryFailure($message)';
}

/// The discovery port a sync provider implements. Every method reads only;
/// failures are [RemoteDirectoryFailure].
abstract interface class RemoteDirectory {
  /// The provider's name for the user, such as "GitHub".
  String get providerName;

  /// Every location the connected account reaches, for choosing one or
  /// importing what they hold.
  Future<List<RemoteLocation>> locations();

  /// What [location] holds now.
  Future<RemoteContents> contentsOf(RemoteLocation location);

  /// Access for the first transfer with [location], before any binding
  /// exists: ready with credentials, or blocked with why.
  Future<RemoteAccessState> prepareFor(RemoteLocation location);
}
