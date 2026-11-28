/// Whether this installation may reach hosted remotes over the network
/// (M7, slice 1; ADR-014, section 8). Decided once at startup by the
/// composition root, from the platform and the Git backend that actually
/// loaded. Local remotes never depend on it.
library;

/// The answer for this process.
sealed class HostedTransport {
  const HostedTransport();

  bool get allowed;
}

final class HostedTransportAllowed extends HostedTransport {
  const HostedTransportAllowed();

  @override
  bool get allowed => true;

  @override
  String toString() => 'HostedTransportAllowed';
}

/// Hosted remotes are refused on this installation; local remotes still
/// sync. [reason] is shown to the user as it is.
final class HostedTransportRefused extends HostedTransport {
  const HostedTransportRefused(this.reason);

  final String reason;

  @override
  bool get allowed => false;

  @override
  String toString() => 'HostedTransportRefused($reason)';
}
