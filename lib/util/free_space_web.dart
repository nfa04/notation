import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Whether the browser says that [bytes] more fit into what it keeps for this site. A browser that does not say counts as yes: what is
/// written here for is carried out completely or not at all.
Future<bool> hasRoomBeside(String path, int bytes) async {
  try {
    final estimate = await web.window.navigator.storage.estimate().toDart;
    return estimate.quota - estimate.usage >= bytes;
  } catch (_) {
    return true;
  }
}
