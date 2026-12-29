import 'package:integration_test/integration_test.dart';

import '../test/support/signup_step_checks.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  registerSignupChecks(onDevice: true);
}
