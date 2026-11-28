/// A vault's stable, synchronized identity: `.plumo/vault.json` (ADR-015,
/// sections 3, 3a, and 6). Written only once sync is enabled. Unknown
/// fields are preserved, so a later Plumo can add some.
library;

import 'dart:convert';
import 'dart:math';

/// Where the identity lives, relative to the vault root.
const String vaultIdentityPath = '.plumo/vault.json';

/// The newest identity format this Plumo reads and writes.
const int vaultIdentityFormat = 1;

/// A stable vault ID: a random UUID, never the device-local registry ID
/// (ADR-018, section 3).
extension type const StableVaultId(String value) {
  /// A new random ID (UUID version 4, from a secure random source).
  static StableVaultId generate([Random? random]) {
    final Random r = random ?? Random.secure();
    final List<int> b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    String hex(int from, int to) => <String>[
      for (int i = from; i < to; i++) b[i].toRadixString(16).padLeft(2, '0'),
    ].join();
    return StableVaultId(
      '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}',
    );
  }

  static final RegExp _pattern = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );

  /// Whether [value] has the form [generate] produces.
  static bool isValid(String value) => _pattern.hasMatch(value);
}

/// The contents of `.plumo/vault.json`.
final class VaultIdentity {
  const VaultIdentity(this.vaultId, {this.extra = const <String, Object?>{}});

  final StableVaultId vaultId;

  /// Fields this Plumo does not know, kept as they were.
  final Map<String, Object?> extra;

  /// This identity with another ID and every other field kept: a copy of a
  /// vault made independent (ADR-015, section 3a).
  VaultIdentity withNewId(StableVaultId id) => VaultIdentity(id, extra: extra);

  /// LF, a final newline, and fixed key order for the known fields, so that
  /// every device writes the same bytes for the same identity.
  List<int> encode() {
    final Map<String, Object?> json = <String, Object?>{
      'format': vaultIdentityFormat,
      'vaultId': vaultId.value,
      for (final MapEntry<String, Object?> e in extra.entries)
        if (e.key != 'format' && e.key != 'vaultId') e.key: e.value,
    };
    return utf8.encode('${const JsonEncoder.withIndent('  ').convert(json)}\n');
  }

  @override
  bool operator ==(Object other) =>
      other is VaultIdentity && other.vaultId == vaultId;

  @override
  int get hashCode => vaultId.hashCode;

  @override
  String toString() => 'VaultIdentity(${vaultId.value})';
}

/// What reading `.plumo/vault.json` found.
sealed class IdentityRead {
  const IdentityRead();
}

final class IdentityFound extends IdentityRead {
  const IdentityFound(this.identity);
  final VaultIdentity identity;

  @override
  String toString() => 'IdentityFound($identity)';
}

/// No identity file: sync was never enabled for this folder.
final class IdentityMissing extends IdentityRead {
  const IdentityMissing();

  @override
  String toString() => 'IdentityMissing';
}

/// The file is there but cannot be used: damaged, or written by a newer
/// Plumo. Never treated as missing, which could make a second identity.
final class IdentityUnreadable extends IdentityRead {
  const IdentityUnreadable(this.reason);
  final String reason;

  @override
  String toString() => 'IdentityUnreadable($reason)';
}

/// Reads an identity from the bytes of `.plumo/vault.json`.
IdentityRead decodeVaultIdentity(List<int> bytes) {
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(bytes));
  } on FormatException catch (e) {
    return IdentityUnreadable('not JSON: ${e.message}');
  }
  if (json is! Map<String, Object?>) {
    return const IdentityUnreadable('not a JSON object');
  }
  final Object? format = json['format'];
  final Object? id = json['vaultId'];
  if (format is! int) {
    return const IdentityUnreadable('no format version');
  }
  if (format > vaultIdentityFormat) {
    return IdentityUnreadable('written by a newer Plumo (format $format)');
  }
  if (id is! String || !StableVaultId.isValid(id)) {
    return const IdentityUnreadable('no valid vault ID');
  }
  return IdentityFound(
    VaultIdentity(
      StableVaultId(id),
      extra: <String, Object?>{
        for (final MapEntry<String, Object?> e in json.entries)
          if (e.key != 'format' && e.key != 'vaultId') e.key: e.value,
      },
    ),
  );
}
