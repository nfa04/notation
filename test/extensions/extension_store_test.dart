import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/extensions/extension_service.dart';
import 'package:notation_content/data/safe_zip.dart';
import 'package:notes/extensions/extension_store.dart';
import 'package:notes/extensions/store_defaults.dart';
import 'package:notes/screens/extension_store.dart';
import '../support/temp_dir.dart';

String sha(List<int> b) => crypto.sha256.convert(b).toString();

Uint8List zipOf(Map<String, String> files) {
  final a = Archive();
  files.forEach((n, c) => a.addFile(ArchiveFile(n, utf8.encode(c).length, utf8.encode(c))));
  return Uint8List.fromList(ZipEncoder().encode(a));
}

Uint8List manifestZip(String id, {String version = '1.0.0', List<String> permissions = const [], String name = 'Demo'}) => zipOf({
      'manifest.json': jsonEncode({'id': id, 'name': name, 'version': version, 'permissions': permissions, 'tools': [{'id': 't', 'title': 'T'}]}),
      'main.js': "notation.tool('t', (c) => c.text);",
    });

final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4]);

String _hashOfFile(Uint8List zip, String name) => sha(ZipDecoder().decodeBytes(zip).files.firstWhere((f) => f.name == name).content as List<int>);

Map<String, Object?> entryFor(String id, Uint8List zip, {String version = '1.0.0', List<String> permissions = const [], Uint8List? logo, String? mainSha, List<String> files = const []}) => {
      'id': id, 'name': 'Demo $id', 'version': version, 'author': 'A', 'summary': 'Does a thing.', 'description': 'Long text.', 'category': 'writing',
      'tags': ['x'], 'permissions': permissions, 'hosts': <String>[], 'updated': '2026-11-26', 'size': zip.length, 'sha256': sha(zip), 'logoSha256': sha(logo ?? png),
      'manifestSha256': _hashOfFile(zip, 'manifest.json'), 'mainSha256': mainSha ?? _hashOfFile(zip, 'main.js'),
      'filesSha256': [for (final f in files) {'file': f, 'sha256': _hashOfFile(zip, f)}],
    };

/// A fake store: signs every entry and the head like the PHP server's data does, answers pages like it (search, category, paging), serves
/// files from a map, and records what was asked for.
class FakeStore {
  final SimpleKeyPair pair;
  final SimplePublicKey pub;
  final Map<String, Uint8List> files = {};
  final List<String> asked = [];
  final List<Uri> urls = [];

  /// The last page asked for (logos are fetched in between).
  Uri get lastList => urls.lastWhere((u) => u.path == '/v1/extensions');
  Map<String, Object?>? _answer;
  List<Map<String, Object?>> _docs = [];
  Object? _head;
  String? _headSig;
  FakeStore(this.pair, this.pub);

  static Future<FakeStore> make() async {
    final pair = await Ed25519().newKeyPair();
    return FakeStore(pair, await pair.extractPublicKey());
  }

  String get key => base64.encode(pub.bytes);

  Future<String> _sign(String domain, String text, SimpleKeyPair k) async => base64.encode((await Ed25519().sign([...utf8.encode(domain), ...utf8.encode(text)], keyPair: k)).bytes);

  /// [entries] get `sequence` (unless they bring their own) and are signed one by one; [tamper] changes one byte of the first one after signing.
  Future<void> publish({required int sequence, required List<Map<String, Object?>> entries, SimpleKeyPair? signWith, bool tamper = false, Map<String, Object?>? head, Map<String, Object?> headExtra = const {}}) async {
    final k = signWith ?? pair;
    _docs = [];
    for (final e in entries) {
      var doc = jsonEncode({...e, 'sequence': e['sequence'] ?? sequence});
      final sig = await _sign(ExtensionStoreClient.entryDomain, doc, k);
      if (tamper && _docs.isEmpty) doc = doc.replaceFirst('"name"', '"nome"');
      _docs.add({'doc': doc, 'sig': sig});
    }
    // the head lists every entry's id and the hash of its signed text (what the real store's head does)
    final listed = {for (final d in _docs) (jsonDecode(d['doc'] as String) as Map)['id'] as String: crypto.sha256.convert(utf8.encode(d['doc'] as String)).toString()};
    final h = jsonEncode(head ?? {'format': 2, 'sequence': sequence, 'generated': 'x', 'count': entries.length, 'entries': listed, ...headExtra});
    _head = h;
    _headSig = await _sign(ExtensionStoreClient.headDomain, h, k);
    if (tamper && entries.isEmpty) _headSig = base64.encode(List.filled(64, 1));
    _answer = null;
  }

  /// Replaces what the store would answer, as it is (for hostile answers).
  void answer(Object? json) => _answer = json is Map<String, Object?> ? json : null;

  Map<String, Object?> _page(Uri url) {
    final q = (url.queryParameters['q'] ?? '').toLowerCase();
    final cat = url.queryParameters['category'] ?? '';
    final limit = int.parse(url.queryParameters['limit'] ?? '24'), offset = int.parse(url.queryParameters['offset'] ?? '0');
    final all = _docs.where((d) {
      final e = jsonDecode(d['doc']! as String) as Map;
      if (cat.isNotEmpty && e['category'] != cat) return false;
      return q.isEmpty || [e['name'], e['summary'], e['author'], e['id'], ...(e['tags'] as List)].any((x) => '$x'.toLowerCase().contains(q));
    }).toList();
    final cats = <String, int>{};
    for (final d in _docs) {
      final c = (jsonDecode(d['doc']! as String) as Map)['category'] as String;
      cats[c] = (cats[c] ?? 0) + 1;
    }
    return {
      'format': 2, 'head': _head, 'headSig': _headSig, 'total': all.length, 'offset': offset, 'limit': limit,
      'categories': [for (final c in cats.entries) {'name': c.key, 'count': c.value}],
      'extensions': all.skip(offset).take(limit).toList(),
    };
  }

  Future<Uint8List> fetch(Uri url, int max) async {
    asked.add('${url.scheme}://${url.host}${url.path}');
    urls.add(url);
    final Uint8List? f = url.path == '/v1/extensions' ? (_head == null && _answer == null ? null : Uint8List.fromList(utf8.encode(jsonEncode(_answer ?? _page(url))))) : files[url.path];
    if (f == null) throw const StoreException('The store answered with error 404.');
    if (f.length > max) throw const StoreException('The store sent more than it should.');
    return f;
  }

  ExtensionStoreClient client({StoreMemory? memory, List<String>? keys}) =>
      ExtensionStoreClient(base: Uri.parse('https://store.example.org'), fetch: fetch, publicKeys: keys ?? [key], memory: memory ?? MemoryStoreMemory());
}

void main() {
  storeSourceTests();
  late FakeStore store;
  setUp(() async => store = await FakeStore.make());

  group('the catalogue', () {
    test('a signed page is read, and the number is remembered', () async {
      final zip = manifestZip('demo');
      await store.publish(sequence: 3, entries: [entryFor('demo', zip)]);
      final memory = MemoryStoreMemory();
      final c = await store.client(memory: memory).page();
      expect(c.sequence, 3);
      expect(c.total, 1);
      expect(c.entries.single.id, 'demo');
      expect(c.categories, {'writing': 1});
      expect(await memory.lastSequence('store.example.org'), 3);
      expect(await memory.lastSequence('store.example.org/demo'), 3);
    });

    test('the search, the category and the paging are asked of the store, not done in the app', () async {
      await store.publish(sequence: 1, entries: [for (final n in ['one', 'two', 'three']) entryFor(n, manifestZip(n))]);
      final c = store.client();
      final p = await c.page(query: '  tw  ', category: 'writing', offset: 0, limit: 5);
      expect(p.entries.map((e) => e.id), ['two']);
      expect(store.lastList.queryParameters, {'limit': '5', 'offset': '0', 'q': 'tw', 'category': 'writing'});
      final all = await c.page(limit: 2);
      expect(all.total, 3);
      expect(all.entries, hasLength(2));
      expect((await c.page(limit: 2, offset: 2)).entries.single.id, 'three');
      await c.page(query: 'x' * 200);
      expect(store.lastList.queryParameters['q'], hasLength(60));
    });

    test('one changed byte of an entry is refused', () async {
      await store.publish(sequence: 1, entries: [entryFor('demo', manifestZip('demo'))], tamper: true);
      await expectLater(store.client().page(), throwsA(isA<StoreException>().having((e) => e.message, 'message', contains('not signed'))));
    });

    test('a head that is not signed is refused', () async {
      await store.publish(sequence: 1, entries: [], tamper: true);
      await expectLater(store.client().page(), throwsA(isA<StoreException>().having((e) => e.message, 'message', contains('not signed'))));
    });

    test('a signature of another key is refused, and a key list with the right one among them is fine (key replacement)', () async {
      final other = await Ed25519().newKeyPair();
      await store.publish(sequence: 1, entries: [], signWith: other);
      await expectLater(store.client().page(), throwsA(isA<StoreException>()));
      final otherPub = base64.encode((await other.extractPublicKey()).bytes);
      expect((await store.client(keys: [store.key, otherPub]).page()).sequence, 1);
    });

    test('an entry signature does not pass for a head, nor the other way round', () async {
      await store.publish(sequence: 1, entries: [entryFor('demo', manifestZip('demo'))]);
      final a = jsonDecode(jsonEncode(store._page(Uri.parse('https://x/v1/extensions')))) as Map<String, Object?>;
      final ex = (a['extensions'] as List).single as Map;
      // an entry's text and signature standing in for the head
      store.answer({...a, 'head': ex['doc'], 'headSig': ex['sig']});
      await expectLater(store.client().page(), throwsA(isA<StoreException>()));
      // the head standing in for an entry
      store.answer({...a, 'extensions': [{'doc': a['head'], 'sig': a['headSig']}]});
      await expectLater(store.client().page(), throwsA(isA<StoreException>()));
    });

    test('a signature over the bare text (no domain) is not accepted', () async {
      await store.publish(sequence: 1, entries: []);
      const head = '{"format":2,"sequence":1,"count":0}';
      final sig = await Ed25519().sign(utf8.encode(head), keyPair: store.pair);
      store.answer({'format': 2, 'head': head, 'headSig': base64.encode(sig.bytes), 'total': 0, 'extensions': <Object>[]});
      await expectLater(store.client().page(), throwsA(isA<StoreException>()));
    });

    test('garbage signatures are refused without crashing', () async {
      await store.publish(sequence: 1, entries: []);
      final good = store._page(Uri.parse('https://x/v1/extensions'));
      for (final junk in ['', 'not base64!!', base64.encode([1, 2, 3]), '\u0000\u0001']) {
        store.answer({...good, 'headSig': junk});
        await expectLater(store.client().page(), throwsA(isA<StoreException>()), reason: junk);
      }
    });

    test('an older (once genuine) head is refused: no rollback', () async {
      final memory = MemoryStoreMemory();
      await store.publish(sequence: 5, entries: []);
      await store.client(memory: memory).page();
      await store.publish(sequence: 4, entries: []);
      await expectLater(store.client(memory: memory).page(), throwsA(isA<StoreException>().having((e) => e.message, 'm', contains('older'))));
      await store.publish(sequence: 5, entries: []);
      await store.client(memory: memory).page(); // the same one again is fine
    });

    test('an older genuine entry is refused when a newer one of it was seen, even under a newer head', () async {
      final memory = MemoryStoreMemory();
      final zip = manifestZip('demo');
      await store.publish(sequence: 5, entries: [entryFor('demo', zip, version: '2.0.0')]);
      await store.client(memory: memory).page();
      // the head moves on (another extension changed), and the store still serves demo as it was at sequence 2
      await store.publish(sequence: 6, entries: [{...entryFor('demo', zip, version: '1.0.0'), 'sequence': 2}]);
      await expectLater(store.client(memory: memory).page(), throwsA(isA<StoreException>().having((e) => e.message, 'm', contains('older'))));
    });

    test('the head is the signed list: an old genuine entry, or one the head does not list, is refused', () async {
      final zip = manifestZip('demo');
      // "gone" was removed: the head (genuine, newer) lists demo only, and the store serves the old signed entry of gone next to it
      await store.publish(sequence: 5, entries: [entryFor('demo', zip), entryFor('gone', manifestZip('gone'))]);
      final old = store._page(Uri.parse('https://x.example/v1/extensions'))['extensions']! as List;
      await store.publish(sequence: 9, entries: [entryFor('demo', zip)]);
      final now = store._page(Uri.parse('https://x.example/v1/extensions'));
      store.answer({...now, 'extensions': [...(now['extensions']! as List), old[1]]});
      await expectLater(store.client().page(), throwsA(isA<StoreException>().having((e) => e.message, 'm', contains('does not list'))));
      // an older genuine text of demo, with a head that lists the current one
      store.answer({...now, 'extensions': [old[0]]});
      await expectLater(store.client().page(), throwsA(isA<StoreException>().having((e) => e.message, 'm', contains('does not list'))));
      // a head that lists nothing at all (the old format)
      await store.publish(sequence: 9, entries: [entryFor('demo', zip)], head: {'format': 2, 'sequence': 9, 'generated': 'x', 'count': 1});
      await expectLater(store.client().page(), throwsA(isA<StoreException>()));
      // and the real answer is taken
      await store.publish(sequence: 9, entries: [entryFor('demo', zip)]);
      expect((await store.client().page()).entries.map((e) => e.id), ['demo']);
    });

    test('an entry numbered above the head is refused', () async {
      await store.publish(sequence: 2, entries: [{...entryFor('demo', manifestZip('demo')), 'sequence': 3}]);
      await expectLater(store.client().page(), throwsA(isA<StoreException>()));
    });

    test('bad entries are refused', () async {
      final zip = manifestZip('demo');
      for (final bad in [
        {...entryFor('demo', zip), 'id': '../etc'},
        {...entryFor('demo', zip), 'id': 'a..b'},
        {...entryFor('demo', zip), 'id': 'UPPER'},
        {...entryFor('demo', zip), 'sha256': 'zz'},
        {...entryFor('demo', zip), 'size': 99999999},
        {...entryFor('demo', zip), 'size': '5'},
        {...entryFor('demo', zip), 'name': ''},
        {...entryFor('demo', zip), 'name': 'x' * 61},
        {...entryFor('demo', zip), 'tags': ['a', 5]},
        {...entryFor('demo', zip), 'sequence': 'x'},
      ]) {
        await store.publish(sequence: 1, entries: [bad]);
        await expectLater(store.client().page(), throwsA(isA<StoreException>()), reason: '$bad');
      }
      // one entry the head lists, served twice
      await store.publish(sequence: 1, entries: [entryFor('demo', zip)]);
      final once = store._page(Uri.parse('https://x.example/v1/extensions'));
      store.answer({...once, 'total': 1, 'extensions': [...(once['extensions']! as List), ...(once['extensions']! as List)]});
      await expectLater(store.client().page(), throwsA(isA<StoreException>().having((e) => e.message, 'm', contains('twice'))));
    });

    test('a page longer than asked for, or a total above the head\'s count, is refused', () async {
      await store.publish(sequence: 1, entries: [for (final n in ['one', 'two']) entryFor(n, manifestZip(n))]);
      final good = store._page(Uri.parse('https://x/v1/extensions?limit=24'));
      store.answer({...good, 'limit': 1});
      await expectLater(store.client().page(limit: 1), throwsA(isA<StoreException>()));
      store.answer({...good, 'total': 99});
      await expectLater(store.client().page(), throwsA(isA<StoreException>()));
    });

    test('only https, and no store address means no store', () async {
      expect(ExtensionStoreClient(base: Uri.parse('http://store.example.org'), fetch: store.fetch, publicKeys: [store.key]).configured, isFalse);
      expect(ExtensionStoreClient(base: Uri.parse(''), fetch: store.fetch, publicKeys: [store.key]).configured, isFalse);
      await expectLater(ExtensionStoreClient(base: Uri.parse('http://store.example.org'), fetch: store.fetch).page(), throwsA(isA<StoreException>()));
      await expectLater(fetchLimited(Uri.parse('http://store.example.org/v1/extensions'), 100), throwsA(isA<StoreException>()));
      expect(store.asked, isEmpty);
    });

    test('a different format is "too old", not a crash', () async {
      store.answer({'format': 1});
      await expectLater(store.client().page(), throwsA(isA<StoreException>().having((e) => e.message, 'm', contains('too old'))));
    });
  });

  group('downloads', () {
    test('the zip must be exactly what was listed; the address is built from the id, never taken from the catalogue', () async {
      final zip = manifestZip('demo');
      store.files['/v1/extensions/demo/extension.zip'] = zip;
      final e = StoreEntry.fromJson({...entryFor('demo', zip), 'zip': 'https://evil.example/x.zip'});
      expect(await store.client().zip(e), zip);
      expect(store.asked.single, 'https://store.example.org/v1/extensions/demo/extension.zip');
      store.files['/v1/extensions/demo/extension.zip'] = manifestZip('demo', name: 'Changed');
      await expectLater(store.client().zip(e), throwsA(isA<StoreException>()));
      store.files['/v1/extensions/demo/extension.zip'] = Uint8List(zip.length + 5);
      await expectLater(store.client().zip(e), throwsA(isA<StoreException>()));
    });

    test('a logo is only used when it is the listed one and a png', () async {
      final e = StoreEntry.fromJson(entryFor('demo', manifestZip('demo')));
      store.files['/v1/extensions/demo/logo.png'] = png;
      expect(await store.client().logo(e), png);
      store.files['/v1/extensions/demo/logo.png'] = Uint8List.fromList(utf8.encode('<svg onload=alert(1)>'));
      expect(await store.client().logo(e), isNull);
      store.files.remove('/v1/extensions/demo/logo.png');
      expect(await store.client().logo(e), isNull);
      final svg = Uint8List.fromList(utf8.encode('<svg onload=alert(1)>'));
      store.files['/v1/extensions/demo/logo.png'] = svg;
      expect(await store.client().logo(StoreEntry.fromJson(entryFor('demo', manifestZip('demo'), logo: svg))), isNull, reason: 'not a png even with the right hash');
    });
  });

  group('the store page', () {
    late Directory dir;
    late Map<String, String> saved;
    ExtensionService service() => ExtensionService((k) async => saved[k], (k, v) async => saved[k] = v, directory: () async => Directory('${dir.path}/ext'));

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('store');
      saved = {};
    });
    tearDown(() => deleteTree(dir));

    Future<void> open(WidgetTester tester, ExtensionService s, ExtensionStoreClient c) async {
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: ExtensionStorePage(service: s, client: c)));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    testWidgets('lists, searches, and installs only after the person says yes', (tester) async {
      final a = manifestZip('alpha', permissions: ['note.read']), b = manifestZip('beta');
      store.files['/v1/extensions/alpha/extension.zip'] = a;
      store.files['/v1/extensions/beta/extension.zip'] = b;
      await store.publish(sequence: 1, entries: [entryFor('alpha', a, permissions: ['note.read']), entryFor('beta', b)]);
      final s = service();
      await open(tester, s, store.client());
      expect(find.byKey(const ValueKey('store-entry-alpha')), findsOneWidget);
      expect(find.byKey(const ValueKey('store-entry-beta')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('store-search')), 'alpha');
      await tester.pump(const Duration(milliseconds: 400));
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byKey(const ValueKey('store-entry-beta')), findsNothing);
      expect(store.lastList.queryParameters['q'], 'alpha', reason: 'the store searched');
      await tester.enterText(find.byKey(const ValueKey('store-search')), '');
      await tester.pump(const Duration(milliseconds: 400));
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }

      await tester.tap(find.byKey(const ValueKey('store-install-alpha')));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byKey(const ValueKey('extension-review')), findsOneWidget, reason: 'the permission dialog comes first');
      expect(s.byId('alpha'), isNull, reason: 'nothing is installed before the yes');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(s.byId('alpha'), isNull);
    });

    testWidgets('a download whose manifest is not what the catalogue listed is not installed', (tester) async {
      final z = manifestZip('alpha', permissions: ['note.read', 'note.write']); // asks for more than listed
      store.files['/v1/extensions/alpha/extension.zip'] = z;
      await store.publish(sequence: 1, entries: [entryFor('alpha', z, permissions: ['note.read'])]);
      final s = service();
      await open(tester, s, store.client());
      await tester.tap(find.byKey(const ValueKey('store-install-alpha')));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byKey(const ValueKey('extension-review')), findsNothing);
      expect(find.textContaining('not the one the store listed'), findsOneWidget);
      expect(s.byId('alpha'), isNull);
    });

    testWidgets('a script that is not the one the store reviewed is not installed', (tester) async {
      final z = manifestZip('alpha');
      store.files['/v1/extensions/alpha/extension.zip'] = z;
      await store.publish(sequence: 1, entries: [entryFor('alpha', z, mainSha: sha(utf8.encode('something else')))]);
      final s = service();
      await open(tester, s, store.client());
      await tester.tap(find.byKey(const ValueKey('store-install-alpha')));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byKey(const ValueKey('extension-review')), findsNothing);
      expect(find.textContaining('not the ones the store reviewed'), findsOneWidget);
      expect(s.byId('alpha'), isNull);
    });

    // a module runs before main.js: a zip with one the store did not hash is code nobody reviewed
    Uint8List moduleZip(String id) => zipOf({
          'manifest.json': jsonEncode({'id': id, 'name': 'Demo', 'version': '1.0.0', 'permissions': <String>[], 'modules': ['lib/m.js'], 'tools': [{'id': 't', 'title': 'T'}]}),
          'main.js': "notation.tool('t', (c) => c.text);",
          'lib/m.js': 'var helper = 1;',
        });

    for (final listed in [false, true]) {
      testWidgets(listed ? 'a module the store listed with its hash is installed' : 'a module the store did not list is not installed', (tester) async {
        final z = moduleZip('alpha');
        store.files['/v1/extensions/alpha/extension.zip'] = z;
        await store.publish(sequence: 1, entries: [entryFor('alpha', z, files: listed ? ['lib/m.js'] : const [])]);
        final s = service();
        await open(tester, s, store.client());
        await tester.tap(find.byKey(const ValueKey('store-install-alpha')));
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump(const Duration(milliseconds: 20));
        }
        if (listed) {
          expect(find.byKey(const ValueKey('extension-review')), findsOneWidget);
        } else {
          expect(find.byKey(const ValueKey('extension-review')), findsNothing);
          expect(find.textContaining('not the ones the store reviewed'), findsOneWidget);
          expect(s.byId('alpha'), isNull);
        }
      });
    }

    test('a module whose text is not the listed one does not match the review', () {
      final z = moduleZip('alpha');
      final e = StoreEntry.fromJson(entryFor('alpha', z, files: ['lib/m.js']));
      final p = service().inspectZip(z);
      expect(ExtensionStoreClient.matchesReview(e, p.manifestText, p.script, p.files), isTrue);
      expect(ExtensionStoreClient.matchesReview(e, p.manifestText, p.script, {'lib/m.js': 'stealNotes();'}), isFalse);
      expect(ExtensionStoreClient.matchesReview(e, p.manifestText, p.script, const {}), isFalse);
    });

    testWidgets('an unsigned entry shows an error and a retry, and lists nothing', (tester) async {
      await store.publish(sequence: 1, entries: [entryFor('alpha', manifestZip('alpha'))], tamper: true);
      await open(tester, service(), store.client());
      expect(find.byKey(const ValueKey('store-retry')), findsOneWidget);
      expect(find.byKey(const ValueKey('store-entry-alpha')), findsNothing);
      expect(find.textContaining('not signed'), findsOneWidget);
    });

    testWidgets('a long list is shown a page at a time, with "Show more"', (tester) async {
      await store.publish(sequence: 1, entries: [for (var i = 0; i < 30; i++) entryFor('ext-${i.toString().padLeft(2, '0')}', manifestZip('ext-${i.toString().padLeft(2, '0')}'))]);
      await open(tester, service(), store.client());
      expect(find.byKey(const ValueKey('store-entry-ext-00')), findsOneWidget);
      expect(find.byKey(const ValueKey('store-entry-ext-29')), findsNothing, reason: 'only the first page was asked for');
      expect(store.lastList.queryParameters['limit'], '24');
      await tester.scrollUntilVisible(find.byKey(const ValueKey('store-more')), 400, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.byKey(const ValueKey('store-more')));
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(store.lastList.queryParameters['offset'], '24');
      await tester.scrollUntilVisible(find.byKey(const ValueKey('store-entry-ext-29')), 400, scrollable: find.byType(Scrollable).first);
      expect(find.byKey(const ValueKey('store-more')), findsNothing);
    });

    testWidgets('with no store address it says so', (tester) async {
      await open(tester, service(), ExtensionStoreClient(base: Uri.parse(''), fetch: store.fetch));
      expect(find.textContaining('No extension store is set up'), findsOneWidget);
    });
  });

  // The store's own repository, when it is next to this one (or NOTATION_STORE_DIR names it): what it publishes must be what this app accepts.
  group('the real store repository', () {
    final dirName = Platform.environment['NOTATION_STORE_DIR'] ?? '${Directory.current.parent.path}/notation-extension-store';
    final here = Directory(dirName).existsSync();
    final skip = here ? null : 'the store repository is not at $dirName';

    test('its data is signed by the key built into the app, and the app takes every zip', () async {
      expect(File('$dirName/store.pub').readAsStringSync().trim(), extensionStorePublicKeys.first);
      final head = File('$dirName/data/head.json').readAsStringSync();
      final headSig = File('$dirName/data/head.sig').readAsStringSync().trim();
      final docs = [
        for (final f in Directory('$dirName/data/entries').listSync().whereType<File>().where((f) => f.path.endsWith('.json')))
          {'doc': f.readAsStringSync(), 'sig': File(f.path.replaceAll(RegExp(r'\.json$'), '.sig')).readAsStringSync().trim()}
      ];
      expect(docs, isNotEmpty);
      // what the store would answer, read by the real client
      final answer = Uint8List.fromList(utf8.encode(jsonEncode({'format': 2, 'head': head, 'headSig': headSig, 'total': docs.length, 'offset': 0, 'limit': 50, 'categories': <Object>[], 'extensions': docs})));
      final entries = (await ExtensionStoreClient(base: Uri.parse('https://x.example'), fetch: (_, _) async => answer, memory: MemoryStoreMemory()).page(limit: 50)).entries;
      expect(entries, hasLength(docs.length));
      final s = ExtensionService((k) async => null, (k, v) async {}, directory: () async => Directory.systemTemp);
      for (final e in entries) {
        final bytes = File('$dirName/packages/${e.id}/extension.zip').readAsBytesSync();
        expect(bytes.length, e.size);
        expect(sha(bytes), e.sha256);
        final package = s.inspectZip(bytes);
        final m = package.manifest;
        expect(ExtensionStoreClient.matchesReview(e, package.manifestText, package.script, package.files), isTrue, reason: '${e.id}: the signed hashes are not those of the zip (sign again with bin/build.php)');
        expect(m.id, e.id);
        expect(m.version, e.version);
        expect({for (final p in m.permissions) p.id}, e.permissions.toSet());
      }
    }, skip: skip);
  });
}

void storeSourceTests() {
  group('StoreSource.problem', () {
    final key = base64.encode(List.filled(32, 7));
    test('accepts an https host and a 32 byte key', () {
      expect(StoreSource.problem('https://store.example.org', key), isNull);
      expect(StoreSource.problem('https://store.example.org/', key), isNull);
    });
    test('refuses http, paths, credentials, queries and bad keys', () {
      for (final a in ['http://store.example.org', 'https://store.example.org/x', 'https://u:p@store.example.org', 'https://store.example.org?a=1', 'store.example.org', '']) {
        expect(StoreSource.problem(a, key), isNotNull, reason: a);
      }
      expect(StoreSource.problem('https://store.example.org', ''), isNotNull);
      expect(StoreSource.problem('https://store.example.org', base64.encode(List.filled(31, 1))), isNotNull);
      expect(StoreSource.problem('https://store.example.org', 'not base64!'), isNotNull);
    });
    test('the built-in source uses the built-in address and keys; a chosen one only its own key', () {
      expect(StoreSource.builtIn.keys, extensionStorePublicKeys);
      final s = StoreSource('https://store.example.org', key);
      expect(s.keys, [key]);
      expect(s.uri.host, 'store.example.org');
    });
  });

  group('zips that are run', () {
    test('a local file name that differs from the directory is refused', () {
      final z = zipOf({'notes.txt': 'evil', 'main.js': 'good'});
      final at = String.fromCharCodes(z).indexOf('notes.txt');
      final bad = Uint8List.fromList(z)..setRange(at, at + 9, 'main.js  '.codeUnits.take(9)); // first local header says "main.js  "
      expect(() => decodeZipLimited(bad, strict: true), throwsA(anything));
      expect(decodeZipLimited(z, strict: true).files.length, 2);
    });
  });

  test('versions are compared as numbers, a release is after its pre-release', () {
    expect(isNewerVersion('1.10.0', '1.9.0'), isTrue);
    expect(isNewerVersion('1.9.0', '1.10.0'), isFalse);
    expect(isNewerVersion('1.0.0', '1.0.0'), isFalse);
    expect(isNewerVersion('1.0', '1.0.0'), isFalse);
    expect(isNewerVersion('1.0.0', '1.0.0-beta'), isTrue);
    expect(isNewerVersion('1.0.0-beta', '1.0.0'), isFalse);
    expect(isNewerVersion('2', '1.9'), isTrue);
    expect(isNewerVersion('banana', '1.0.0'), isTrue);
  });
}
