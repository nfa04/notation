// Prints how long the key of a lock takes as optimised JavaScript (what a browser runs, unlike `flutter test`), for the CI log:
//
//   dart compile js -O2 -o build/kdf.js tool/web_kdf_timing.dart
//   (echo 'var self=globalThis; self.window=self; self.isSecureContext=true;'; cat build/kdf.js) > build/kdf_node.js && node build/kdf_node.js
//
// ignore_for_file: avoid_print
import 'package:cryptography/cryptography.dart';

Future<void> main() async {
  for (final (memory, passes) in [(19456, 2), (47104, 2)]) {
    final watch = Stopwatch()..start();
    final key = await Argon2id(memory: memory, parallelism: 1, iterations: passes, hashLength: 32)
        .deriveKey(secretKey: SecretKey('passcode'.codeUnits), nonce: List.filled(16, 0));
    await key.extractBytes();
    print('Argon2id $memory KiB x $passes as optimised JavaScript: ${watch.elapsedMilliseconds} ms');
  }
}
