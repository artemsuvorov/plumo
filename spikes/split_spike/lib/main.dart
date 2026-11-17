import 'package:flutter/widgets.dart';

import 'candidates.dart';

/// Shows candidate B, or candidate A with `--dart-define=CANDIDATE=A`.
void main() {
  final SavedRatios saved = SavedRatios(0.3, 0.5);
  runApp(
    Directionality(
      textDirection: TextDirection.ltr,
      child: const String.fromEnvironment('CANDIDATE') == 'A'
          ? PackageLayout(saved: saved)
          : CustomLayout(saved: saved),
    ),
  );
}
