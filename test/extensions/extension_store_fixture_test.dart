import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/extensions/extension_service.dart';
import 'package:notes/extensions/extension_store.dart';

import '../support/temp_dir.dart';

/// The same check as "the real store repository" of extension_store_test.dart (what the store publishes must be what this app accepts),
/// on a store folder that this test makes itself and signs with a key of its own, so it runs everywhere and not only where the store's
/// repository lies next to this one. The folder has the layout of the real one: `store.pub`, `data/head.json` and `.sig`,
/// `data/entries/<id>.json` and `.sig`, `packages/<id>/extension.zip`.
String _sha(List<int> b) => crypto.sha256.convert(b).toString();

Uint8List _zip(String id, {String version = '1.0.0'}) {
  final files = {
    'manifest.json': jsonEncode({'id': id, 'name': 'Demo $id', 'version': version, 'permissions': <String>[], 'tools': [{'id': 't', 'title': 'T'}]}),
    'main.js': "notation.tool('t', (c) => c.text);",
  };
  final a = Archive();
  files.forEach((n, c) => a.addFile(ArchiveFile(n, utf8.encode(c).length, utf8.encode(c))));
  return Uint8List.fromList(ZipEncoder().encode(a));
}

String _inZip(Uint8List zip, String name) => _sha(ZipDecoder().decodeBytes(zip).files.firstWhere((f) => f.name == name).content as List<int>);

final _png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4]);

Future<String> _sign(String domain, String text, SimpleKeyPair key) async => base64.encode((await Ed25519().sign([...utf8.encode(domain), ...utf8.encode(text)], keyPair: key)).bytes);

/// Makes the folder of a store with [ids] and returns it with the public key it is signed by. [mutate] may damage it afterwards.
Future<(Directory, String)> _makeStore(List<String> ids, {SimpleKeyPair? signWith}) async {
  final pair = await Ed25519().newKeyPair();
  final key = signWith ?? pair;
  final pub = base64.encode((await pair.extractPublicKey()).bytes);
  final dir = await Directory.systemTemp.createTemp('store_fixture');
  File('${dir.path}/store.pub').writeAsStringSync('$pub\n');
  Directory('${dir.path}/data/entries').createSync(recursive: true);
  final docs = <String, String>{};
  for (final id in ids) {
    final zip = _zip(id);
    Directory('${dir.path}/packages/$id').createSync(recursive: true);
    File('${dir.path}/packages/$id/extension.zip').writeAsBytesSync(zip);
    final doc = jsonEncode({
      'id': id, 'name': 'Demo $id', 'version': '1.0.0', 'author': 'A', 'summary': 'Does a thing.', 'description': 'Long text.', 'category': 'writing',
      'tags': ['x'], 'permissions': <String>[], 'hosts': <String>[], 'updated': '2026-12-01', 'size': zip.length, 'sha256': _sha(zip), 'logoSha256': _sha(_png),
      'manifestSha256': _inZip(zip, 'manifest.json'), 'mainSha256': _inZip(zip, 'main.js'), 'sequence': 1,
    });
    docs[id] = doc;
    File('${dir.path}/data/entries/$id.json').writeAsStringSync(doc);
    File('${dir.path}/data/entries/$id.sig').writeAsStringSync('${await _sign(ExtensionStoreClient.entryDomain, doc, key)}\n');
  }
  final head = jsonEncode({'format': 2, 'sequence': 1, 'generated': 'x', 'count': ids.length, 'entries': {for (final e in docs.entries) e.key: _sha(utf8.encode(e.value))}});
  File('${dir.path}/data/head.json').writeAsStringSync(head);
  File('${dir.path}/data/head.sig').writeAsStringSync('${await _sign(ExtensionStoreClient.headDomain, head, key)}\n');
  return (dir, pub);
}

/// What the store's server would answer for a full page, read from the folder as the real-store test does.
Uint8List _answerFrom(Directory dir) {
  final head = File('${dir.path}/data/head.json').readAsStringSync();
  final headSig = File('${dir.path}/data/head.sig').readAsStringSync().trim();
  final docs = [
    for (final f in Directory('${dir.path}/data/entries').listSync().whereType<File>().where((f) => f.path.endsWith('.json')))
      {'doc': f.readAsStringSync(), 'sig': File(f.path.replaceAll(RegExp(r'\.json$'), '.sig')).readAsStringSync().trim()}
  ];
  return Uint8List.fromList(utf8.encode(jsonEncode({'format': 2, 'head': head, 'headSig': headSig, 'total': docs.length, 'offset': 0, 'limit': 50, 'categories': <Object>[], 'extensions': docs})));
}

ExtensionStoreClient _client(Uint8List answer, String key) => ExtensionStoreClient(base: Uri.parse('https://x.example'), fetch: (_, _) async => answer, publicKeys: [key], memory: MemoryStoreMemory());

void main() {
  late Directory dir;
  late String pub;

  tearDown(() async {
    if (dir.existsSync()) await deleteTree(dir);
  });

  test('a store folder signed by its key is accepted, and every zip in it matches its entry and is taken by the app', () async {
    (dir, pub) = await _makeStore(['alpha-ext', 'beta-ext', 'gamma-ext']);
    expect(File('${dir.path}/store.pub').readAsStringSync().trim(), pub);
    final entries = (await _client(_answerFrom(dir), pub).page(limit: 50)).entries;
    expect(entries.map((e) => e.id).toSet(), {'alpha-ext', 'beta-ext', 'gamma-ext'});
    final s = ExtensionService((k) async => null, (k, v) async {}, directory: () async => Directory.systemTemp);
    for (final e in entries) {
      final bytes = File('${dir.path}/packages/${e.id}/extension.zip').readAsBytesSync();
      expect(bytes.length, e.size);
      expect(_sha(bytes), e.sha256);
      final m = s.inspectZip(bytes).manifest;
      expect(m.id, e.id);
      expect(m.version, e.version);
      expect({for (final p in m.permissions) p.id}, e.permissions.toSet());
    }
  });

  test('the client reads the files as the folder holds them, and the zip it asks for must be the listed one', () async {
    (dir, pub) = await _makeStore(['alpha-ext']);
    final c = _client(_answerFrom(dir), pub);
    final entry = (await c.page()).entries.single;
    final zip = File('${dir.path}/packages/alpha-ext/extension.zip').readAsBytesSync();
    final served = ExtensionStoreClient(base: Uri.parse('https://x.example'), fetch: (u, _) async => zip, publicKeys: [pub], memory: MemoryStoreMemory());
    expect(await served.zip(entry), zip);
    final changed = Uint8List.fromList(zip)..[zip.length ~/ 2] ^= 1;
    final tampered = ExtensionStoreClient(base: Uri.parse('https://x.example'), fetch: (u, _) async => changed, publicKeys: [pub], memory: MemoryStoreMemory());
    await expectLater(tampered.zip(entry), throwsA(isA<StoreException>()));
  });

  test('a folder signed by another key is refused, and so is one whose entry was changed after signing', () async {
    final stranger = await Ed25519().newKeyPair();
    (dir, pub) = await _makeStore(['alpha-ext'], signWith: stranger);
    await expectLater(_client(_answerFrom(dir), pub).page(), throwsA(isA<StoreException>().having((e) => e.message, 'message', contains('not signed'))));
    await deleteTree(dir);

    (dir, pub) = await _makeStore(['alpha-ext']);
    final entry = File('${dir.path}/data/entries/alpha-ext.json');
    entry.writeAsStringSync(entry.readAsStringSync().replaceFirst('Demo alpha-ext', 'Demo alpha-eXt'));
    await expectLater(_client(_answerFrom(dir), pub).page(), throwsA(isA<StoreException>()));
  });

  test('an entry that the signed head does not list is refused, whatever its own signature says', () async {
    final key = await Ed25519().newKeyPair();
    (dir, pub) = await _makeStore(['alpha-ext', 'beta-ext'], signWith: key);
    // the folder was signed by a fresh key above: sign again with the key the folder says, so only the head's list is wrong
    final pair = key;
    final pubText = base64.encode((await pair.extractPublicKey()).bytes);
    File('${dir.path}/store.pub').writeAsStringSync(pubText);
    final head = jsonDecode(File('${dir.path}/data/head.json').readAsStringSync()) as Map;
    (head['entries'] as Map).remove('beta-ext');
    head['count'] = 1;
    final text = jsonEncode(head);
    File('${dir.path}/data/head.json').writeAsStringSync(text);
    File('${dir.path}/data/head.sig').writeAsStringSync(await _sign(ExtensionStoreClient.headDomain, text, pair));
    await expectLater(_client(_answerFrom(dir), pubText).page(limit: 50), throwsA(isA<StoreException>()));
  });

  test('an empty store is a signed store with nothing in it', () async {
    (dir, pub) = await _makeStore([]);
    final page = await _client(_answerFrom(dir), pub).page();
    expect(page.entries, isEmpty);
    expect(page.total, 0);
  });
}
