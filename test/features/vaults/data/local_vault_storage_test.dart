import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../../support/vault_storage_contract.dart';

void main() {
  vaultStorageContract(
    () => LocalVaultStorageFixture.create(Directory.systemTemp),
  );

  // The index isolate reads through blocking calls; the same rules hold.
  group('blocking', () {
    vaultStorageContract(
      () =>
          LocalVaultStorageFixture.create(Directory.systemTemp, blocking: true),
    );
  });
}
