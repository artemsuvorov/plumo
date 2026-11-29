/// The accounts this device knows for sync (ADR-017, section 6): non-secret
/// references only, kept in the sync area so that a binding finds its
/// credential. The credential itself is only in platform secure storage.
library;

final class SyncAccount {
  const SyncAccount({
    required this.provider,
    required this.id,
    required this.login,
    required this.connected,
    this.reconnectReason,
  });

  /// `github`.
  final String provider;

  /// The immutable numeric ID at the provider (owner, 2026-11-29).
  final int id;

  /// Display only; may be out of date.
  final String login;

  /// False after "Disconnect on this device", and on a device whose data
  /// root came from another device: no credential is expected here.
  final bool connected;

  /// Why the account must be connected again, when a credential was
  /// expected and is not usable; null otherwise.
  final String? reconnectReason;

  SyncAccount copyWith({
    String? login,
    bool? connected,
    String? reconnectReason,
    bool clearReconnect = false,
  }) => SyncAccount(
    provider: provider,
    id: id,
    login: login ?? this.login,
    connected: connected ?? this.connected,
    reconnectReason: clearReconnect
        ? null
        : reconnectReason ?? this.reconnectReason,
  );

  @override
  bool operator ==(Object other) =>
      other is SyncAccount &&
      other.provider == provider &&
      other.id == id &&
      other.login == login &&
      other.connected == connected &&
      other.reconnectReason == reconnectReason;

  @override
  int get hashCode =>
      Object.hash(provider, id, login, connected, reconnectReason);

  @override
  String toString() =>
      'SyncAccount($provider $id $login, connected: $connected'
      '${reconnectReason == null ? '' : ', reconnect: $reconnectReason'})';
}

abstract interface class SyncAccountStore {
  /// Every account; empty when none was ever connected. Throws
  /// [FormatException] when the file cannot be read.
  Future<List<SyncAccount>> load();

  /// Replaces the list atomically.
  Future<void> save(List<SyncAccount> accounts);
}
