import 'dart:typed_data';

/// The browser has no libsodium here: the Dart code of `package:cryptography` does the work.
Future<Uint8List?> argon2idNative(String passphrase, Uint8List salt, {required int memoryKiB, required int iterations, required int parallelism}) async => null;
