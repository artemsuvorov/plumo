import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The native libraries bundled through git2dart_binaries (ADR-014,
/// section 8), each with its license file at the pinned release:
/// libgit2 1.9.7, OpenSSL 3.0.15, and libssh2 1.11.1. Flutter lists the
/// pub packages' own licenses by itself, but not these.
const List<(String, String)> nativeLibraryLicenses = <(String, String)>[
  ('libgit2', 'assets/licenses/libgit2/COPYING'),
  ('OpenSSL', 'assets/licenses/openssl/LICENSE.txt'),
  ('libssh2', 'assets/licenses/libssh2/COPYING'),
];

/// Adds the licenses of the bundled native libraries to the app's
/// licenses page.
void registerNativeLibraryLicenses() {
  LicenseRegistry.addLicense(() async* {
    for (final (String name, String asset) in nativeLibraryLicenses) {
      yield LicenseEntryWithLineBreaks(<String>[
        name,
      ], await rootBundle.loadString(asset));
    }
  });
}
