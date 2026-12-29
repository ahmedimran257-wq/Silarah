import 'package:integration_test/integration_test.dart';

import '../test/support/profile_surfaces_checks.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  registerProfileChecks(onDevice: true);
}
