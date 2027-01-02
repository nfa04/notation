import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform, visibleForTesting;
import 'package:flutter/services.dart';

/// Keeps the picture that a phone takes of the app for its list of recent apps from showing an open locked note. Android 13 and later
/// takes none; iOS covers the window while the app is not in front. Screenshots the person takes themselves are not affected.
class ScreenPrivacy {
  @visibleForTesting
  static const channel = MethodChannel('notation/privacy');

  static bool _on = false;

  /// [on]: an open locked note is on the screen.
  static Future<void> set(bool on) async {
    if (on == _on) return;
    _on = on;
    if (kIsWeb || (defaultTargetPlatform != TargetPlatform.android && defaultTargetPlatform != TargetPlatform.iOS)) return;
    try {
      await channel.invokeMethod<void>('private', {'on': on});
    } on MissingPluginException {
      // (no such channel in this build)
    }
  }
}
