import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/vaults/domain/vault.dart';

void main() {
  test('generated ids are 32 lower-case hex characters', () {
    final VaultId id = VaultId.generate();
    expect(id.value, matches(RegExp(r'^[0-9a-f]{32}$')));
  });

  test('generated ids differ', () {
    final Set<VaultId> ids = <VaultId>{
      for (int i = 0; i < 100; i++) VaultId.generate(),
    };
    expect(ids, hasLength(100));
  });

  test('a seeded random gives a reproducible id', () {
    expect(VaultId.generate(Random(1)), VaultId.generate(Random(1)));
  });
}
