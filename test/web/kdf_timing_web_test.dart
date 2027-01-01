@TestOn('browser')
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/lock_crypto.dart';

/// How long the key of a lock takes in a browser. Printed, not asserted: a shared runner's speed says little, and `flutter test`
/// compiles without optimisation (the CI step after the tests times an optimised build, see `tool/web_kdf_timing.dart`).
void main() {
  test('time of Argon2id in the browser', () async {
    final salt = Uint8List(16);
    for (final (memory, passes) in [(19456, 2), (47104, 2)]) {
      final watch = Stopwatch()..start();
      final key = await deriveKeyWithKdf('passcode', salt, LockKdf.argon2id(memoryKiB: memory, iterations: passes, parallelism: 1));
      // ignore: avoid_print
      print('Argon2id $memory KiB x $passes in the browser (debug build): ${watch.elapsedMilliseconds} ms');
      expect(key, hasLength(32));
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
