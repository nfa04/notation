import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// New formats use XChaCha20-Poly1305 (`SecureBox`); AES-GCM stays for the formats that exist (docs/decisions/0011-aead.md). A file
/// that is to use it needs a new decision record before it is put on one of these lists.

/// Where the AES-GCM cipher itself is.
const _cipher = {'lib/core/lock_crypto.dart'};

/// Who seals or opens with its `encrypt` and `decrypt`: locked notes, and what is hidden with them.
const _users = {'lib/lock/note_lock_service.dart', 'lib/data/hidden_text.dart'};

void main() {
  final sources = <String, String>{
    for (final root in [Directory('lib'), for (final p in Directory('packages').listSync().whereType<Directory>()) Directory('${p.path}/lib')])
      if (root.existsSync())
        for (final f in root.listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('.dart')) f.path.replaceAll(r'\', '/'): f.readAsStringSync(),
  };

  test('only the listed file names the AES-GCM cipher', () {
    final named = RegExp(r'''\bAesGcm\b|['"]AES-GCM['"]''');
    expect({for (final e in sources.entries) if (named.hasMatch(e.value)) e.key}, _cipher);
  });

  test('only the listed files seal or open with it', () {
    final imports = RegExp(r'''^(?:import|export)\s+['"][^'"]*lock_crypto\.dart['"]''', multiLine: true);
    final calls = RegExp(r'(?<![.\w])(?:encrypt|decrypt)\(');
    expect({for (final e in sources.entries) if (!_cipher.contains(e.key) && imports.hasMatch(e.value) && calls.hasMatch(e.value)) e.key}, _users);
  });
}
