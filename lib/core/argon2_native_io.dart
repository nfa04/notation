import 'dart:convert';
import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart';

/// libsodium, once per isolate; null where it cannot be loaded.
Future<SodiumSumo?>? _sodium;

Future<SodiumSumo?> _load() => _sodium ??= () async {
      try {
        return await SodiumSumoInit.init();
      } catch (_) {
        return null;
      }
    }();

/// Argon2id (version 1.3, 32 bytes) by libsodium, which gives the bytes the Dart code gives, several times faster. Null where the Dart
/// code has to do it: the library does not load or fails (memory), or the parameters are ones libsodium does not take (more than one
/// lane, a salt that is not 16 bytes).
Future<Uint8List?> argon2idNative(String passphrase, Uint8List salt, {required int memoryKiB, required int iterations, required int parallelism}) async {
  if (parallelism != 1 || salt.length != 16) return null;
  final sodium = await _load();
  if (sodium == null) return null;
  final password = utf8.encode(passphrase);
  try {
    final key = sodium.crypto.pwhash.call(
        outLen: 32, password: Int8List.sublistView(password), salt: salt, opsLimit: iterations, memLimit: memoryKiB * 1024, alg: CryptoPwhashAlgorithm.argon2id13);
    try {
      return key.extractBytes();
    } finally {
      key.dispose();
    }
  } catch (_) {
    return null;
  } finally {
    password.fillRange(0, password.length, 0);
  }
}
