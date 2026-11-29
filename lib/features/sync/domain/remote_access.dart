/// How sync reaches a binding's remote (M7; ADR-017, section 8). The sync
/// step asks before every transfer; it knows nothing about accounts,
/// tokens, or a provider. A remote on this device needs nothing; a hosted
/// remote needs its account connected on this device and the hosted
/// transport allowed (ADR-014, section 8).
library;

import 'remote_scope.dart';
import 'remote_transport.dart';
import 'sync_binding.dart';

/// Why a hosted remote cannot be reached now. Local data is never changed
/// by any of these.
enum RemoteAccessProblem {
  /// The build has no provider configuration.
  notConfigured,

  /// Hosted remotes are refused on this installation (ADR-014, section 8).
  hostedTransportOff,

  /// The account is not connected on this device.
  notConnected,

  /// The account must be connected again (the device flow).
  reconnectRequired,

  /// The provider or secure storage cannot be reached now.
  unavailable,
}

sealed class RemoteAccessState {
  const RemoteAccessState();
}

final class RemoteAccessReady extends RemoteAccessState {
  const RemoteAccessReady(this.credentials);

  final CredentialProvider credentials;
}

final class RemoteAccessBlocked extends RemoteAccessState {
  const RemoteAccessBlocked(
    this.problem,
    this.message, {
    this.providerName = 'the sync service',
  });

  final RemoteAccessProblem problem;

  /// For the user, as it is.
  final String message;

  /// Who blocks, for the user, such as "GitHub" (F5): sync names none.
  final String providerName;

  @override
  String toString() => 'RemoteAccessBlocked(${problem.name}: $message)';
}

/// Why a remote refused a transfer, found out from the provider (ADR-017,
/// section 8, "Diagnosing missing access"): Git's own refusals say only
/// "authentication" or "not found".
final class RemoteDiagnosis {
  const RemoteDiagnosis(this.message, {this.movedTo, this.movedName});

  /// For the user, as it is.
  final String message;

  /// The repository's new clone URL, when it was renamed or transferred;
  /// the binding follows it only after the user agreed.
  final String? movedTo;

  /// Its new display name, with [movedTo].
  final String? movedName;

  @override
  String toString() => 'RemoteDiagnosis($message)';
}

abstract interface class RemoteAccess {
  /// Whether sync attaches to [binding] at all. A hosted binding is
  /// attached even when it cannot be reached now, so that its status says
  /// why.
  bool reaches(SyncBinding binding);

  /// The credentials for [binding]'s next transfer. [force] after the
  /// remote refused the last ones.
  Future<RemoteAccessState> prepare(SyncBinding binding, {bool force = false});

  /// Why the remote refused [failure], when the provider can tell; null
  /// otherwise. Reads only.
  Future<RemoteDiagnosis?> diagnose(
    SyncBinding binding,
    TransportFailure failure,
  );
}

/// M6's rule: only remotes on this device, which need no credentials.
final class LocalRemoteAccess implements RemoteAccess {
  const LocalRemoteAccess();

  @override
  bool reaches(SyncBinding binding) {
    final String? url = binding.remoteUrl;
    return binding.hosted == null && url != null && isRemoteOnThisDevice(url);
  }

  @override
  Future<RemoteAccessState> prepare(
    SyncBinding binding, {
    bool force = false,
  }) async => const RemoteAccessReady(NoCredentials());

  @override
  Future<RemoteDiagnosis?> diagnose(
    SyncBinding binding,
    TransportFailure failure,
  ) async => null;
}
