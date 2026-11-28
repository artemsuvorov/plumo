import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plumo/app/native_library_licenses.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the licenses page lists every bundled native library', () async {
    registerNativeLibraryLicenses();

    final Map<String, String> texts = <String, String>{
      await for (final LicenseEntry e in LicenseRegistry.licenses)
        for (final String package in e.packages)
          package: e.paragraphs.map((LicenseParagraph p) => p.text).join(),
    };

    expect(texts['libgit2'], contains('LINKING EXCEPTION'));
    expect(texts['OpenSSL'], contains('Apache License'));
    expect(texts['libssh2'], contains('Redistribution and use'));
  });
}
