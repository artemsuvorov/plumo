import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/sync/domain/vault_identity.dart';

void main() {
  group('stable vault ID', () {
    test('is a random version 4 UUID', () {
      final StableVaultId a = StableVaultId.generate();
      final StableVaultId b = StableVaultId.generate();

      expect(StableVaultId.isValid(a.value), isTrue);
      expect(a.value[14], '4');
      expect('89ab'.contains(a.value[19]), isTrue);
      expect(a, isNot(b));
    });

    test('is a valid branch name segment, lower-case hex only', () {
      final StableVaultId id = StableVaultId.generate(Random(1));
      expect(id.value, matches(RegExp(r'^[0-9a-f-]{36}$')));
    });
  });

  group('.plumo/vault.json', () {
    const StableVaultId id = StableVaultId(
      '0f8e2c1a-6b9d-4e3f-a1c2-7d5e9b3a4c10',
    );

    test('round-trips, with fixed bytes for the same identity', () {
      final List<int> bytes = const VaultIdentity(id).encode();

      expect(
        utf8.decode(bytes),
        '{\n  "format": 1,\n  "vaultId": "${id.value}"\n}\n',
      );
      final IdentityRead read = decodeVaultIdentity(bytes);
      expect((read as IdentityFound).identity.vaultId, id);
    });

    test('keeps fields it does not know, also with a new ID', () {
      final IdentityRead read = decodeVaultIdentity(
        utf8.encode('{"format":1,"vaultId":"${id.value}","later":{"x":[1,2]}}'),
      );
      final VaultIdentity identity = (read as IdentityFound).identity;
      final StableVaultId other = StableVaultId.generate();

      final Map<String, Object?> written = jsonDecode(
        utf8.decode(identity.withNewId(other).encode()),
      ) as Map<String, Object?>;

      expect(written['vaultId'], other.value);
      expect(written['later'], <String, Object?>{
        'x': <int>[1, 2],
      });
    });

    test('a newer format or a damaged file is unreadable, never missing', () {
      for (final String text in <String>[
        '{"format":2,"vaultId":"${id.value}"}',
        '{"format":1,"vaultId":"not-an-id"}',
        '{"vaultId":"${id.value}"}',
        '[1]',
        '{"format":1,',
      ]) {
        expect(
          decodeVaultIdentity(utf8.encode(text)),
          isA<IdentityUnreadable>(),
          reason: text,
        );
      }
    });
  });
}
