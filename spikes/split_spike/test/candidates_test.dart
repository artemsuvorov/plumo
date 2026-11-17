import 'package:split_spike/candidates.dart';

import 'checks.dart';

void main() {
  runChecks(
    'A: multi_split_view',
    (SavedRatios s) => PackageLayout(saved: s),
    expectKeyboard: false,
  );
  runChecks(
    'B: custom split',
    (SavedRatios s) => CustomLayout(saved: s),
    expectKeyboard: true,
  );
}
