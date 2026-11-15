import 'package:integration_test/integration_test.dart';

import '../test/checks.dart';

/// Timing only, for `flutter drive --profile`.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  largeNoteChecks();
}
