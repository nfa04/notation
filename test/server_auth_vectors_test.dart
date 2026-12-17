import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/collab/notation_server_account.dart';

/// The wire-format vectors of the Notation Server sign-in (`test/vectors/server_auth_vectors.json`; a copy is kept in the server's
/// repository so that its client code in other languages can check itself against it). Run with `UPDATE_VECTORS=1` to write the file.
const _file = 'test/vectors/server_auth_vectors.json';

String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Future<Map<String, dynamic>> _build() async {
  const cases = [
    (name: 'ascii', address: 'Notes.Example.org/', username: 'Alice', password: 'correct horse battery staple', kdfSalt: null),
    (name: 'unicode-port', address: 'https://example.org:8443/notation', username: 'bob_2', password: 'pässwörd 日本語 🙂', kdfSalt: null),
    (name: 'server-salt', address: 'https://tunnel.example.net', username: 'Carol', password: 'correct horse battery staple', kdfSalt: '0123456789abcdef0123456789abcdef'),
  ];
  final secret = Uint8List.fromList(List.generate(32, (i) => i));
  final nonce = Uint8List.fromList(List.generate(24, (i) => 100 + i));
  final out = <Map<String, dynamic>>[];
  for (final c in cases) {
    final address = normalizeServerAddress(c.address)!;
    final user = normalizeServerUsername(c.username);
    final keys = await deriveServerKeys(c.password, c.address, c.username, kdfSalt: c.kdfSalt);
    final plain = ServerKeybag.plain(secret);
    final box = await Xchacha20.poly1305Aead().encrypt(plain, secretKey: SecretKey(keys.keybagKey), nonce: nonce, aad: ServerKeybag.aad(user));
    out.add({
      'name': c.name,
      'input': {'address': c.address, 'username': c.username, 'password_utf8_hex': hex(utf8.encode(c.password))},
      if (c.kdfSalt != null) 'kdf_salt': c.kdfSalt,
      'address_normalised': address,
      'username_normalised': user,
      'salt_hex': hex(c.kdfSalt == null ? serverSalt(address, user) : serverSaltV2(c.kdfSalt!, user)),
      'argon2id_hex': hex(keys.argon),
      'auth_key': keys.authKeyText,
      'keybag_key_hex': hex(keys.keybagKey),
      'keybag': {
        'profile_secret_hex': hex(secret),
        'plain_json': utf8.decode(plain),
        'aad': utf8.decode(ServerKeybag.aad(user)),
        'nonce_hex': hex(nonce),
        'sealed_b64url': b64u(box.concatenation()),
      },
    });
  }
  return {
    'about': 'Notation Server sign-in vectors: see docs/notation-server-sign-in.md',
    'argon2id': {'memory_kib': 65536, 'iterations': 3, 'parallelism': 1, 'hash_length': 32, 'version': '0x13'},
    'salt': 'sha256("notation-server salt v1" \\n address \\n username), or when the server has a kdf_salt: sha256("notation-server salt v2" \\n kdf_salt \\n username)',
    'hkdf': {'hash': 'sha256', 'salt': '', 'auth_info': 'notation-server auth v1', 'keybag_info': 'notation-server keybag v1', 'length': 32},
    'cases': out,
  };
}

void main() {
  test('the vectors file still matches the code (UPDATE_VECTORS=1 writes it)', () async {
    final built = await _build();
    final text = '${const JsonEncoder.withIndent('  ').convert(built)}\n';
    if (Platform.environment['UPDATE_VECTORS'] == '1') {
      File(_file).writeAsStringSync(text);
      return;
    }
    expect(File(_file).readAsStringSync(), text);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a keybag sealed with a fixed nonce opens through SecureBox (same bytes as the app makes)', () async {
    final j = jsonDecode(File(_file).readAsStringSync()) as Map<String, dynamic>;
    for (final c in (j['cases'] as List).cast<Map<String, dynamic>>()) {
      final key = Uint8List.fromList(List.generate(32, (i) => int.parse((c['keybag_key_hex'] as String).substring(i * 2, i * 2 + 2), radix: 16)));
      final user = c['username_normalised'] as String;
      final secret = await ServerKeybag.open(key, user, unb64u((c['keybag'] as Map)['sealed_b64url'] as String));
      expect(hex(secret!), (c['keybag'] as Map)['profile_secret_hex']);
    }
  });
}
