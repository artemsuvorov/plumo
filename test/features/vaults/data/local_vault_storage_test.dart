import 'dart:io';

import '../../../support/vault_storage_contract.dart';

void main() {
  vaultStorageContract(
    () => LocalVaultStorageFixture.create(Directory.systemTemp),
  );
}
