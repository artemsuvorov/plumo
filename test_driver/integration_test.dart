import 'package:integration_test/integration_test_driver.dart';

/// Runs an integration test with `flutter drive`, which also allows a
/// profile build, for timings that are closer to a release than debug:
///
/// ```
/// flutter drive --profile --driver=test_driver/integration_test.dart \
///   --target=integration_test/index_test.dart -d windows
/// ```
Future<void> main() => integrationDriver();
