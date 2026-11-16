import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Adds the licenses of the bundled fonts to the app's licenses page.
void registerFontLicenses() {
  LicenseRegistry.addLicense(() async* {
    const List<(String, String)> fonts = <(String, String)>[
      ('Inter', 'assets/fonts/inter/LICENSE.txt'),
      ('JetBrains Mono', 'assets/fonts/jetbrains_mono/OFL.txt'),
    ];
    for (final (String name, String asset) in fonts) {
      yield LicenseEntryWithLineBreaks(<String>[
        name,
      ], await rootBundle.loadString(asset));
    }
  });
}
