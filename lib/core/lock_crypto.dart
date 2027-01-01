import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:notation_content/util/apart.dart';
import 'argon2_native_io.dart' if (dart.library.js_interop) 'argon2_native_web.dart';
import 'native_crypto.dart';
import 'pbkdf2_native_io.dart' if (dart.library.js_interop) 'pbkdf2_native_web.dart';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Immutable key derivation configuration for a locked note (PBKDF2-HMAC-SHA256 or Argon2id).
class LockKdf {
  final bool isArgon2id;
  final int memoryKiB;
  final int iterations;
  final int parallelism;

  const LockKdf.pbkdf2(this.iterations)
      : isArgon2id = false,
        memoryKiB = 0,
        parallelism = 0;

  const LockKdf.argon2id({
    required this.memoryKiB,
    required this.iterations,
    required this.parallelism,
  }) : isArgon2id = true;

  /// Argon2id with the OWASP baseline (19 MiB, 2 passes, 1 lane): the locks of 0.3.x, and those made in a browser.
  static const standardArgon2id = LockKdf.argon2id(memoryKiB: 19456, iterations: 2, parallelism: 1);

  /// Argon2id of locks made and opened by an app that is not in a browser (46 MiB, 2 passes, 1 lane).
  static const strongArgon2id = LockKdf.argon2id(memoryKiB: 47104, iterations: 2, parallelism: 1);

  /// What a new lock gets, and a weaker one is raised to when its secret is entered. Fixed, not measured per device: a lock has to
  /// open on every device it reaches. A browser does the work in Dart alone and so stays at the baseline; it raises nothing, and
  /// opens the stronger locks of the other devices.
  static LockKdf forNewLocks({required bool web}) => web ? standardArgon2id : strongArgon2id;

  /// Encodes this KDF configuration for database storage and sync.
  String encode() => isArgon2id ? 'argon2id:$memoryKiB:$iterations:$parallelism' : 'pbkdf2';

  /// Parses [raw] with [fallbackIterations] for PBKDF2, returning null if invalid or out of bounds.
  static LockKdf? tryParse(String? raw, int fallbackIterations) {
    if (raw == null || raw == 'pbkdf2') {
      if (fallbackIterations < 1 || fallbackIterations > 100000000) return null;
      return LockKdf.pbkdf2(fallbackIterations);
    }
    if (raw.startsWith('argon2id:')) {
      final parts = raw.split(':');
      if (parts.length != 4) return null;
      final m = int.tryParse(parts[1]);
      final t = int.tryParse(parts[2]);
      final p = int.tryParse(parts[3]);
      if (m == null || t == null || p == null) return null;
      if (m < 64 || m > 262144 || t < 1 || t > 20 || p < 1 || p > 8) return null;
      return LockKdf.argon2id(memoryKiB: m, iterations: t, parallelism: p);
    }
    return null;
  }

  /// Parses [raw] with [fallbackIterations], falling back to PBKDF2 if [raw] is invalid.
  static LockKdf parse(String? raw, int fallbackIterations) =>
      tryParse(raw, fallbackIterations) ?? LockKdf.pbkdf2(fallbackIterations < 1 ? 1 : fallbackIterations);

  /// Whether this KDF is strictly weaker than [target] and should be upgraded on unlock.
  bool isWeakerThan(LockKdf target) {
    if (!isArgon2id) {
      return target.isArgon2id || iterations < target.iterations;
    }
    if (!target.isArgon2id) return false;
    return memoryKiB < target.memoryKiB || iterations < target.iterations;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LockKdf &&
          isArgon2id == other.isArgon2id &&
          memoryKiB == other.memoryKiB &&
          iterations == other.iterations &&
          parallelism == other.parallelism;

  @override
  int get hashCode => Object.hash(isArgon2id, memoryKiB, iterations, parallelism);

  @override
  String toString() => encode();
}

/// Runs [f] away from the screen: on another isolate, unless the system does it (the plugin only works on this isolate, and does its
/// work on a thread of the system); [onMain] says whether that is so for this work.
Future<T> _away<T>(Future<T> Function() f, {required bool onMain}) => onMain ? f() : runApart(f);

Uint8List randomBytes(int n) {
  final r = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

Future<Uint8List> _derive(String secret, Uint8List salt, int iterations, int bits) async {
  final fast = pbkdf2Native(secret, salt, iterations, bits ~/ 8);
  if (fast != null) return fast;
  final kdf = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: iterations, bits: bits);
  final key = await kdf.deriveKeyFromPassword(password: secret, nonce: salt);
  return Uint8List.fromList(await key.extractBytes());
}

/// The key a passphrase makes with [salt] (32 bytes), worked out away from the screen.
Future<Uint8List> deriveKey(String passphrase, Uint8List salt, int iterations) =>
    _away(() => _derive(passphrase, salt, iterations, 256), onMain: platformPbkdf2On);

/// Top-level helper taking only primitive/Uint8List values so `runApart` captures no objects.
Future<Uint8List> _deriveArgon2idApart(
  String passphrase,
  Uint8List salt,
  int memoryKiB,
  int iterations,
  int parallelism,
) =>
    runApart(() async =>
        await argon2idNative(passphrase, salt, memoryKiB: memoryKiB, iterations: iterations, parallelism: parallelism) ??
        await argon2idDart(passphrase, salt, LockKdf.argon2id(memoryKiB: memoryKiB, iterations: iterations, parallelism: parallelism)));

/// Argon2id in Dart, on the calling isolate: what runs where libsodium does not. The tests hold both to the same bytes.
@visibleForTesting
Future<Uint8List> argon2idDart(String passphrase, Uint8List salt, LockKdf kdf) async {
  final key = await Argon2id(memory: kdf.memoryKiB, parallelism: kdf.parallelism, iterations: kdf.iterations, hashLength: 32)
      .deriveKey(secretKey: SecretKey(utf8.encode(passphrase)), nonce: salt);
  return Uint8List.fromList(await key.extractBytes());
}

/// Derives a 32-byte key from [passphrase] and [salt] using [kdf], worked out away from the screen.
Future<Uint8List> deriveKeyWithKdf(String passphrase, Uint8List salt, LockKdf kdf) {
  if (!kdf.isArgon2id) return deriveKey(passphrase, salt, kdf.iterations);
  return _deriveArgon2idApart(passphrase, salt, kdf.memoryKiB, kdf.iterations, kdf.parallelism);
}

/// What a passcode is checked against: not the key of an encrypted note, a hash made with another salt.
Future<Uint8List> passcodeVerifier(String passcode, Uint8List salt, int iterations) =>
    _away(() => _derive('verify:$passcode', salt, iterations, 256), onMain: platformPbkdf2On);

/// [clear] encrypted under [key] (AES-256-GCM) with optional associated data [aad]; the answer is the new nonce and the cipher text with its authentication tag.
Future<({Uint8List nonce, Uint8List data})> encrypt(Uint8List key, Uint8List clear, {List<int> aad = const []}) => _away(() async {
      final box = await AesGcm.with256bits().encrypt(clear, secretKey: SecretKey(key), aad: aad);
      return (nonce: Uint8List.fromList(box.nonce), data: Uint8List.fromList(box.concatenation(nonce: false)));
    }, onMain: platformCryptoOn && clear.length <= platformCryptoMostBytes);

/// What [encrypt] made, read again with matching associated data [aad]; null if the key or [aad] is wrong or the data was changed.
Future<Uint8List?> decrypt(Uint8List key, Uint8List nonce, Uint8List data, {List<int> aad = const []}) => _away(() async {
      try {
        // (joined as bytes: a list literal of the two would hold every byte as an object, eight times the size of the note)
        final joined = Uint8List(nonce.length + data.length)
          ..setAll(0, nonce)
          ..setAll(nonce.length, data);
        final box = SecretBox.fromConcatenation(joined, nonceLength: nonce.length, macLength: 16);
        return Uint8List.fromList(await AesGcm.with256bits().decrypt(box, secretKey: SecretKey(key), aad: aad));
      } on SecretBoxAuthenticationError {
        return null;
      }
    }, onMain: platformCryptoOn && data.length <= platformCryptoMostBytes);

/// Whether two byte strings are the same, in a time that does not depend on where they differ.
bool sameBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}
