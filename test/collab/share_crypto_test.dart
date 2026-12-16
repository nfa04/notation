import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/collab/share_crypto.dart';

void main() {
  test('randomShareKey generates 32 distinct random bytes', () {
    final a = randomShareKey();
    final b = randomShareKey();
    expect(a.length, 32);
    expect(b.length, 32);
    expect(a, isNot(equals(b)));
  });

  test('deriveAccountShareKeyPair is deterministic and depends on profileSecret', () async {
    final s1 = Uint8List.fromList(List.generate(32, (i) => i + 1));
    final s2 = Uint8List.fromList(List.generate(32, (i) => i + 2));

    final p1a = await deriveAccountSharePublicKey(s1);
    final p1b = await deriveAccountSharePublicKey(s1);
    final p2 = await deriveAccountSharePublicKey(s2);

    expect(p1a.length, 32);
    expect(p1a, equals(p1b));
    expect(p1a, isNot(equals(p2)));
  });

  test('wrapShareKey and unwrapShareKey round-trip and authenticate recipient + ciphertext', () async {
    final aliceSecret = Uint8List.fromList(List.generate(32, (i) => 10 + i));
    final bobSecret = Uint8List.fromList(List.generate(32, (i) => 80 + i));
    final alicePair = await deriveAccountShareKeyPair(aliceSecret);
    final alicePub = await deriveAccountSharePublicKey(aliceSecret);
    final bobPair = await deriveAccountShareKeyPair(bobSecret);

    final shareKey = randomShareKey();
    final w1 = await wrapShareKey(alicePub, shareKey);
    final w2 = await wrapShareKey(alicePub, shareKey);

    expect(w1.length, 104);
    expect(w2.length, 104);
    // Ephemeral X25519 keys differ each time.
    expect(w1, isNot(equals(w2)));

    expect(await unwrapShareKey(alicePair, w1), equals(shareKey));
    expect(await unwrapShareKey(alicePair, w2), equals(shareKey));

    // Wrong recipient key fails authentication.
    await expectLater(unwrapShareKey(bobPair, w1), throwsA(anything));

    // Tampered ciphertext fails authentication.
    final tampered = Uint8List.fromList(w1)..[w1.length - 1] ^= 1;
    await expectLater(unwrapShareKey(alicePair, tampered), throwsA(anything));

    // Truncated input throws FormatException.
    await expectLater(unwrapShareKey(alicePair, Uint8List(40)), throwsA(isA<FormatException>()));
  });

  test('deriveSharedBlindRoomKey is deterministic and isolated per shareKey and noteId', () async {
    final k1 = Uint8List.fromList(List.generate(32, (i) => i));
    final k2 = Uint8List.fromList(List.generate(32, (i) => i ^ 0xff));

    final r1a = await deriveSharedBlindRoomKey(k1, 'note-a');
    final r1b = await deriveSharedBlindRoomKey(k1, 'note-a');
    final rOtherNote = await deriveSharedBlindRoomKey(k1, 'note-b');
    final rOtherKey = await deriveSharedBlindRoomKey(k2, 'note-a');

    expect(r1a.length, 32);
    expect(r1a, equals(r1b));
    expect(r1a, isNot(equals(rOtherNote)));
    expect(r1a, isNot(equals(rOtherKey)));
  });
}
