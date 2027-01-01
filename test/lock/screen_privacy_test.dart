// The native side is told when an open locked note comes on the screen and goes from it.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/lock/screen_privacy.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('each change is told once', () async {
    final told = <Object?>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(ScreenPrivacy.channel, (call) async {
      told.add((call.arguments as Map)['on']);
      return null;
    });
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(ScreenPrivacy.channel, null));
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await ScreenPrivacy.set(false);
    await ScreenPrivacy.set(true);
    await ScreenPrivacy.set(true);
    await ScreenPrivacy.set(false);

    expect(told, [true, false]);
  });
}
