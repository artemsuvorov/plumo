import 'package:integration_test/integration_test.dart';
import 'package:split_spike/candidates.dart';

import '../test/checks.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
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
