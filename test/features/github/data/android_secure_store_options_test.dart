import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:plumo/features/github/data/android_secure_store.dart';

/// The patched plugin's options as Plumo uses them
/// (third_party/flutter_secure_storage/PLUMO.md): only the paths the
/// durable-commit patch covers can run.
void main() {
  final Map<String, String> options = AndroidSecureStore.options.toMap();

  test('the backup migration, outside the patch, can never run', () {
    expect(options['migrateWithBackup'], 'false');
    // No other code constructs the plugin with options of its own.
    final RegExp constructs = RegExp(
      r'FlutterSecureStorage\(|AndroidOptions\(',
    );
    expect(
      <String>[
        for (final FileSystemEntity f in Directory(
          'lib',
        ).listSync(recursive: true))
          if (f is File &&
              f.path.endsWith('.dart') &&
              constructs.hasMatch(f.readAsStringSync()))
            p.normalize(f.path),
      ],
      <String>[
        p.join(
          'lib',
          'features',
          'github',
          'data',
          'android_secure_store.dart',
        ),
      ],
    );
  });

  test('the patched paths: resetOnError on, no biometrics, the default '
      'ciphers, its own namespace', () {
    expect(options['resetOnError'], 'true');
    expect(options['enforceBiometrics'], 'false');
    expect(options['requireBiometricsPerOperation'], 'false');
    expect(
      options['keyCipherAlgorithm'],
      'RSA_ECB_OAEPwithSHA_256andMGF1Padding',
    );
    expect(options['storageCipherAlgorithm'], 'AES_GCM_NoPadding');
    expect(options['storageNamespace'], 'plumo_credentials');
  });

  test('the patch is in the vendored copy: no apply(), and the marker the '
      'adapter matches', () {
    final Directory java = Directory(
      p.join(
        'third_party',
        'flutter_secure_storage',
        'android',
        'src',
        'main',
        'java',
      ),
    );
    final List<String> applied = <String>[
      for (final FileSystemEntity f in java.listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.java') &&
            f.readAsStringSync().contains('.apply()'))
          f.path,
    ];
    expect(applied, isEmpty);
    final String commit = File(
      p.join(
        java.path,
        'com',
        'it_nomads',
        'fluttersecurestorage',
        'DurableCommit.java',
      ),
    ).readAsStringSync();
    expect(commit, contains('"${AndroidSecureStore.unconfirmedMarker}"'));
  });
}
