@TestOn('windows')
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/features/github/data/windows_credential_manager.dart';
import 'package:plumo/features/github/domain/credential_store.dart';

/// The real Windows Credential Manager (M7, slice 4; owner, 2026-11-29),
/// under names of this test run only, removed afterwards.
void main() {
  final WindowsCredentialManager store = WindowsCredentialManager();
  final String prefix = 'PlumoTest/${Random.secure().nextInt(1 << 32)}';
  final List<String> made = <String>[];

  String name(String n) {
    final String full = '$prefix/$n';
    made.add(full);
    return full;
  }

  tearDownAll(() async {
    // Best effort: a cleanup failure is not this test's subject.
    for (final String n in made) {
      try {
        await store.delete(n);
      } on SecureStoreFailure {
        // Left under this run's own prefix.
      }
    }
  });

  test('write, read, replace, and delete one entry', () async {
    final String n = name('entry');
    expect(await store.read(n), isNull);
    await store.write(n, '{"v":1,"secret":"one"}');
    expect(await store.read(n), '{"v":1,"secret":"one"}');
    await store.write(n, 'two, with ünïcode');
    expect(await store.read(n), 'two, with ünïcode');
    await store.delete(n);
    expect(await store.read(n), isNull);
    await store.delete(n); // Nothing to delete: no failure.
  });

  test('persisted on this machine only, never roaming', () async {
    final String n = name('persist');
    await store.write(n, 'x');
    expect(store.persistenceOf(n), 2); // CRED_PERSIST_LOCAL_MACHINE
  });

  test('the blob limit is checked before writing, and a larger value is '
      'refused without a trace', () async {
    final String n = name('large');
    await store.write(n, 'a' * maxCredentialBlobBytes);
    expect((await store.read(n))!.length, maxCredentialBlobBytes);
    await expectLater(
      store.write(n, 'b' * (maxCredentialBlobBytes + 1)),
      throwsA(isA<SecureStoreFailure>()),
    );
    // The earlier value is still whole: nothing was split or truncated.
    expect(await store.read(n), 'a' * maxCredentialBlobBytes);
  });

  test('a failure message never holds the value', () async {
    final String n = name('secret');
    try {
      await store.write(n, 'ghr_${'s' * maxCredentialBlobBytes}');
      fail('not refused');
    } on SecureStoreFailure catch (e) {
      expect(e.message, isNot(contains('ghr_')));
    }
  });
}
