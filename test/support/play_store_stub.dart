import 'package:flutter_test/flutter_test.dart';
import 'package:silarah/features/home/widgets/play_update_banner.dart';

/// Give welcome-screen tests a Play response without a real Android host.
void stubCurrentPlayVersion(WidgetTester tester) {
  final platform = tester.binding.defaultBinaryMessenger;
  platform.setMockMethodCallHandler(PlayUpdates.channel, (call) async {
    expect(call.method, 'availablePlayUpdate');
    return 0;
  });
  addTearDown(
      () => platform.setMockMethodCallHandler(PlayUpdates.channel, null));
}
