import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/argon2_native_io.dart';
import 'package:notes/core/lock_crypto.dart';

/// A lock made by libsodium has to open with the Dart code (in a browser, and where the library does not load) and the other way round:
/// both are held to the same bytes.
void main() {
  final salt = Uint8List.fromList(List.generate(16, (i) => i));
  const vectors = [
    ('passcode', 64, 1, '84017c258feb60d0cc48b3ffc0e0e6cf9289be10ac0604bcd4d6ede2d887df42'),
    ('passcode', 19456, 2, '1f058e22079c521efcfed829236895f03f5960d754c0c9fa186fd8604d066247'),
    ('passcode', 47104, 2, 'c64539013707c4dad4a1ad83d262831d375c3e385250f3f3ba9d3eb9645fc4eb'),
    ('Schlüssel für Zoë 🔑', 64, 1, '332a25d0a8e17ce239dc402ffb71171ed067073d7be1b7012d5f06ef11d34354'),
    ('Schlüssel für Zoë 🔑', 19456, 2, '1f19c464511a7b13982a9bced58d01ba228693296cccf4f0293f8004a77c237c'),
    ('Schlüssel für Zoë 🔑', 47104, 2, 'db5b38fb3ef77e3c58ad8868c0b1bbc45f1dae01ab9754fa9bc76c3178c8f455'),
  ];

  String hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  for (final (secret, memory, passes, expected) in vectors) {
    test('Argon2id $memory KiB x $passes of "$secret": libsodium and the Dart code give the fixed bytes', () async {
      final kdf = LockKdf.argon2id(memoryKiB: memory, iterations: passes, parallelism: 1);
      final native = await argon2idNative(secret, salt, memoryKiB: memory, iterations: passes, parallelism: 1);
      expect(native, isNotNull, reason: 'libsodium was not loaded');
      expect(hex(native!), expected);
      expect(hex(await argon2idDart(secret, salt, kdf)), expected);
      expect(hex(await deriveKeyWithKdf(secret, salt, kdf)), expected);
    });
  }

  test('what libsodium does not take is left to the Dart code', () async {
    expect(await argon2idNative('passcode', salt, memoryKiB: 64, iterations: 1, parallelism: 2), isNull);
    expect(await argon2idNative('passcode', Uint8List(8), memoryKiB: 64, iterations: 1, parallelism: 1), isNull);
    expect(await deriveKeyWithKdf('passcode', Uint8List(8), const LockKdf.argon2id(memoryKiB: 64, iterations: 1, parallelism: 1)), hasLength(32));
  });
}
