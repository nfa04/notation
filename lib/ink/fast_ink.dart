import 'dart:async';

import 'package:flutter/services.dart';

/// The way to the native front-buffered ink layer of Android (`FastInk.kt`): while a line of the plain pen is being written, the
/// native side draws it straight onto the screen from the pen events it sees, and Flutter does not paint it. Nothing here is ever
/// part of a saved line; the line is made by the editor exactly as without it.
///
/// Native sees the pen events itself (it only watches them, Flutter gets every one), so positions are not sent: a line begins with
/// how it looks (colour, width in screen pixels, how pressure changes the width), and ends once Flutter has painted the finished line.
class FastInk {
  /// The channel; tests put a fake one here.
  static MethodChannel channel = const MethodChannel('notation/fastink');

  static bool? _available;
  static Future<bool>? _asking;

  /// Whether the native layer works on this device (Android 10 or newer, with OpenGL): null while that is not known yet. It is asked
  /// once, the first time [check] is called.
  static bool? get available => _available;

  /// Asks the native side (once) and keeps the answer. Any failure counts as "not available".
  static Future<bool> check() {
    final known = _available;
    if (known != null) return Future.value(known);
    return _asking ??= () async {
      try {
        _available = (await channel.invokeMethod<bool>('available')) ?? false;
      } catch (_) {
        _available = false;
      }
      return _available!;
    }();
  }

  /// Forgets the answer (for tests).
  static void reset() {
    _available = null;
    _asking = null;
  }

  /// A line begins: [color], the [width] it has in the page, [scale] (screen units per page unit) and [pixelRatio] (pixels per
  /// screen unit) turn the width into pixels; [sensitivity], [curve] and [tilt] are the pen's pressure settings (see `StylusSettings`
  /// and `pressureFactor`; a [sensitivity] of 0 gives one width all along). Completes with whether native draws the line: when it does
  /// not (or the call fails) the caller shows the line itself.
  static Future<bool> begin({required Color color, required double width, required double scale, required double pixelRatio, required double sensitivity, required double curve, required double tilt}) async {
    try {
      final ok = await channel.invokeMethod<bool>('begin', {
        'color': color.toARGB32(),
        'width': width,
        'scale': scale,
        'pixelRatio': pixelRatio,
        'sensitivity': sensitivity,
        'curve': curve,
        'tilt': tilt,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// The line is over and Flutter has painted it (or it was dropped): native takes its drawing away.
  static Future<void> end() async {
    try {
      await channel.invokeMethod<void>('end');
    } catch (_) {}
  }
}
