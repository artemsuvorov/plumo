/// What ties one vault on this device to its sync history (ADR-015,
/// sections 1, 4, and 6). Device-local: it lives in the sync area of the
/// data root, never in the vault, and is never synchronized.
library;

import '../../vaults/domain/vault.dart';
import 'vault_identity.dart';

/// A push that started and ended without a confirmed outcome (owner,
/// 2026-11-28). It is recorded before anything else happens, and the next
/// attempt fetches first: the remote at [intended] is success, at
/// [expected] a retry, anything else a new sync step.
final class UncertainPush {
  const UncertainPush({required this.expected, required this.intended});

  /// The remote's revision of the target before the push; null when the
  /// remote had none.
  final String? expected;

  /// The revision the push sent.
  final String intended;

  @override
  bool operator ==(Object other) =>
      other is UncertainPush &&
      other.expected == expected &&
      other.intended == intended;

  @override
  int get hashCode => Object.hash(expected, intended);

  @override
  String toString() => 'UncertainPush($expected -> $intended)';
}

/// A binding's remote at a hosting provider: which account reaches it,
/// and the provider's immutable repository ID (owner, 2026-11-29). Never a
/// secret.
final class HostedRemote {
  const HostedRemote({
    required this.provider,
    required this.accountId,
    required this.repositoryId,
    required this.displayName,
  });

  /// `github`.
  final String provider;

  /// The account's immutable numeric ID at the provider.
  final int accountId;

  /// The repository's immutable numeric ID at the provider.
  final int repositoryId;

  /// Such as `octocat/notes`; display only, and may be out of date.
  final String displayName;

  @override
  bool operator ==(Object other) =>
      other is HostedRemote &&
      other.provider == provider &&
      other.accountId == accountId &&
      other.repositoryId == repositoryId &&
      other.displayName == displayName;

  @override
  int get hashCode =>
      Object.hash(provider, accountId, repositoryId, displayName);

  @override
  String toString() =>
      'HostedRemote($provider, account $accountId, repo $repositoryId)';
}

/// The stable identity of a remote location (owner, 2026-11-29): the
/// provider and its immutable repository ID, never a name or a URL, which
/// change with a rename or a transfer. A remote on this device, which has
/// no provider, is known by its path. Null when there is no remote.
String? remoteKeyOf(HostedRemote? hosted, String? url) {
  if (hosted != null) {
    return '${hosted.provider}/${hosted.repositoryId}';
  }
  return url == null ? null : 'local:$url';
}

final class SyncBinding {
  const SyncBinding({
    required this.bindingId,
    required this.vault,
    required this.vaultId,
    this.remoteUrl,
    this.firstRevision,
    this.lastPushed,
    this.uncertainPush,
    this.historySetAside,
    this.reconnectReview,
    this.hosted,
  });

  /// Names the binding's files in the sync area, such as its Git directory.
  final String bindingId;

  /// The vault in this device's registry. The registry holds its folder,
  /// so relinking or moving a vault changes the registry, not this.
  final VaultId vault;

  /// The vault's stable identity, from `.plumo/vault.json`.
  final StableVaultId vaultId;

  /// Where the vault's history is published; null before a remote is set.
  /// Never carries credentials (ADR-017, section 8).
  final String? remoteUrl;

  /// The first revision of this device's history: the first upload's
  /// revision, or the revision a first download brought. Later revisions
  /// descend from it; one that does not means the history was reset
  /// (ADR-015, section 4).
  final String? firstRevision;

  /// The last revision the remote confirmed (ADR-015, section 4).
  final String? lastPushed;

  /// A push whose outcome is not known yet.
  final UncertainPush? uncertainPush;

  /// The name, in the sync area, a corrupt history was set aside under,
  /// never deleted (ADR-015, section 4). Until recovery gives the binding a
  /// new history, it has none.
  final String? historySetAside;

  /// After Reconnect sync without history (ADR-015, section 4): the files
  /// found on one side only, which the user keeps or removes before
  /// anything is published. Null when no review is pending.
  final List<String>? reconnectReview;

  /// For a remote at a hosting provider (M7): the account and repository
  /// it means. Null for a remote on this device.
  final HostedRemote? hosted;

  /// The vault's sync target: its branch, named from the stable ID only
  /// (ADR-015, section 5).
  String get target => 'vaults/${vaultId.value}';

  /// Its remote's stable identity ([remoteKeyOf]). Two vaults on one device
  /// never sync with the same remote (owner, 2026-11-29); two devices do.
  String? get remoteKey => remoteKeyOf(hosted, remoteUrl);

  SyncBinding copyWith({
    String? remoteUrl,
    String? firstRevision,
    String? lastPushed,
    UncertainPush? uncertainPush,
    bool clearUncertainPush = false,
    VaultId? vault,
    String? historySetAside,
    List<String>? reconnectReview,
    bool clearReconnectReview = false,
    HostedRemote? hosted,
  }) => SyncBinding(
    bindingId: bindingId,
    vault: vault ?? this.vault,
    vaultId: vaultId,
    remoteUrl: remoteUrl ?? this.remoteUrl,
    firstRevision: firstRevision ?? this.firstRevision,
    lastPushed: lastPushed ?? this.lastPushed,
    uncertainPush: clearUncertainPush
        ? null
        : uncertainPush ?? this.uncertainPush,
    historySetAside: historySetAside ?? this.historySetAside,
    reconnectReview: clearReconnectReview
        ? null
        : reconnectReview ?? this.reconnectReview,
    hosted: hosted ?? this.hosted,
  );

  @override
  bool operator ==(Object other) =>
      other is SyncBinding &&
      other.bindingId == bindingId &&
      other.vault == vault &&
      other.vaultId == vaultId &&
      other.remoteUrl == remoteUrl &&
      other.firstRevision == firstRevision &&
      other.lastPushed == lastPushed &&
      other.uncertainPush == uncertainPush &&
      other.historySetAside == historySetAside &&
      other.hosted == hosted &&
      _sameList(other.reconnectReview, reconnectReview);

  static bool _sameList(List<String>? a, List<String>? b) =>
      a == null || b == null
      ? a == b
      : a.length == b.length &&
            <int>[for (int i = 0; i < a.length; i++) i]
                .every((int i) => a[i] == b[i]);

  @override
  int get hashCode => Object.hash(
    bindingId,
    vault,
    vaultId,
    remoteUrl,
    firstRevision,
    lastPushed,
    uncertainPush,
    historySetAside,
    reconnectReview?.join('\u0000'),
  );

  @override
  String toString() => 'SyncBinding($bindingId, ${vaultId.value})';
}

/// The bindings on this device, and those that could not be read.
final class BindingsRead {
  const BindingsRead(this.bindings, this.problems);

  final List<SyncBinding> bindings;

  /// File name to reason, for bindings that cannot be used. They are kept,
  /// never dropped or rewritten.
  final Map<String, String> problems;
}

/// Where this device keeps its bindings.
abstract interface class SyncBindingStore {
  Future<BindingsRead> load();

  /// Writes [binding], replacing its earlier version atomically.
  Future<void> save(SyncBinding binding);
}
