import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'package:notation_content/collab/secure_box.dart';

const _shareKeyPairInfo = 'notation-server share-key x25519 v1';
const _wrapShareKeyInfo = 'notation-server wrap-share-key v1';
const _sharedBlindRoomInfo = 'notation-server shared-blind-room v1\n';

final _x25519 = X25519();
final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

/// Generates a random 32-byte key for sealing a shared folder and its live rooms.
Uint8List randomShareKey() {
  final r = Random.secure();
  return Uint8List.fromList([for (var i = 0; i < 32; i++) r.nextInt(256)]);
}

/// Derives this account's deterministic X25519 key pair from [profileSecret].
Future<SimpleKeyPair> deriveAccountShareKeyPair(Uint8List profileSecret) async {
  if (profileSecret.length != 32) {
    throw ArgumentError.value(profileSecret.length, 'profileSecret.length', 'Expected 32 bytes');
  }
  final seedKey = await _hkdf.deriveKey(
    secretKey: SecretKey(profileSecret),
    nonce: const [],
    info: utf8.encode(_shareKeyPairInfo),
  );
  final seed = await seedKey.extractBytes();
  return _x25519.newKeyPairFromSeed(seed);
}

/// Extracts the 32-byte X25519 public key derived from [profileSecret].
Future<Uint8List> deriveAccountSharePublicKey(Uint8List profileSecret) async {
  final pair = await deriveAccountShareKeyPair(profileSecret);
  final pub = await pair.extractPublicKey();
  return Uint8List.fromList(pub.bytes);
}

/// Wraps [shareKey] (32 bytes) for [recipientPublicKey] (32-byte X25519 public key).
/// Format: 32-byte ephemeral public key || XChaCha20-Poly1305 box(shareKey, aad: recipientPublicKey) = 104 bytes.
Future<Uint8List> wrapShareKey(Uint8List recipientPublicKey, Uint8List shareKey) async {
  if (recipientPublicKey.length != 32) {
    throw ArgumentError.value(recipientPublicKey.length, 'recipientPublicKey.length', 'Expected 32 bytes');
  }
  if (shareKey.length != 32) {
    throw ArgumentError.value(shareKey.length, 'shareKey.length', 'Expected 32 bytes');
  }
  final eph = await _x25519.newKeyPair();
  final ephPub = Uint8List.fromList((await eph.extractPublicKey()).bytes);
  final shared = await _x25519.sharedSecretKey(
    keyPair: eph,
    remotePublicKey: SimplePublicKey(recipientPublicKey, type: KeyPairType.x25519),
  );
  final wrapKey = await _deriveWrapKey(shared, ephPub);
  final sealed = await SecureBox(wrapKey).seal(shareKey, aad: recipientPublicKey);
  final out = Uint8List(ephPub.length + sealed.length)
    ..setRange(0, ephPub.length, ephPub)
    ..setRange(ephPub.length, ephPub.length + sealed.length, sealed);
  return out;
}

/// Unwraps a key produced by [wrapShareKey] using [recipientKeyPair].
Future<Uint8List> unwrapShareKey(SimpleKeyPair recipientKeyPair, Uint8List wrapped) async {
  if (wrapped.length < 32 + 24 + 16) {
    throw const FormatException('Wrapped share key is too short');
  }
  final ephPub = Uint8List.sublistView(wrapped, 0, 32);
  final sealed = Uint8List.sublistView(wrapped, 32);
  final recipientPub = Uint8List.fromList((await recipientKeyPair.extractPublicKey()).bytes);
  final shared = await _x25519.sharedSecretKey(
    keyPair: recipientKeyPair,
    remotePublicKey: SimplePublicKey(ephPub, type: KeyPairType.x25519),
  );
  final wrapKey = await _deriveWrapKey(shared, ephPub);
  final shareKey = await SecureBox(wrapKey).open(sealed, aad: recipientPub);
  if (shareKey.length != 32) {
    throw const FormatException('Unwrapped share key must be 32 bytes');
  }
  return shareKey;
}

Future<Uint8List> _deriveWrapKey(SecretKey shared, Uint8List ephPub) async {
  final key = await _hkdf.deriveKey(
    secretKey: shared,
    nonce: ephPub,
    info: utf8.encode(_wrapShareKeyInfo),
  );
  return Uint8List.fromList(await key.extractBytes());
}

/// Derives the 32-byte blind room key for a note inside a sealed share from [shareKey] and [noteId].
Future<Uint8List> deriveSharedBlindRoomKey(Uint8List shareKey, String noteId) async {
  if (shareKey.length != 32) {
    throw ArgumentError.value(shareKey.length, 'shareKey.length', 'Expected 32 bytes');
  }
  final key = await _hkdf.deriveKey(
    secretKey: SecretKey(shareKey),
    nonce: const [],
    info: utf8.encode('$_sharedBlindRoomInfo$noteId'),
  );
  return Uint8List.fromList(await key.extractBytes());
}
