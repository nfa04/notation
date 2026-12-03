import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/extensions/extension_manifest.dart';
import 'package:notes/extensions/extension_service.dart';
import 'package:notes/extensions/extension_store.dart';
import 'package:notes/extensions/pinned_connection.dart';
import 'package:notes/screens/extension_store.dart';

import '../support/temp_dir.dart';
import 'extension_store_test.dart' show FakeStore, entryFor, manifestZip;

/// What the fake lookup answers.
HostResolver answers(List<String> addresses) => (host) async => [for (final a in addresses) InternetAddress(a)];

class _Reached implements Exception {
  final InternetAddress address;
  final int port;
  _Reached(this.address, this.port);
}

void main() {
  group('what an extension may fetch', () {
    for (final bad in ['127.0.0.1', '10.0.0.5', '::1', 'fe80::1', '::ffff:192.168.1.1', '172.16.4.4', '192.168.0.9', '100.64.1.1', '169.254.169.254', 'fd00::5', '0.1.2.3', '0.0.0.0', '::', '224.0.0.1', 'ff02::1', '::ffff:127.0.0.1']) {
      test('a host that resolves to $bad is refused', () async {
        await expectLater(checkedAddress('example.org', resolve: answers([bad])), throwsA(isA<ExtensionError>()));
        // and no connection is even tried
        var tried = false;
        final open = pinnedConnectionFactory(resolve: answers([bad]), connect: (a, p) async {
          tried = true;
          throw _Reached(a, p);
        });
        await expectLater(open(Uri.parse('https://example.org/x'), null, null), throwsA(isA<ExtensionError>()));
        expect(tried, isFalse);
      });
    }

    test('one private address among public ones refuses the host (rebinding tricks hand out both)', () async {
      await expectLater(checkedAddress('example.org', resolve: answers(['93.184.216.34', '10.0.0.5'])), throwsA(isA<ExtensionError>()));
    });

    test('names of this machine are refused without a lookup', () async {
      for (final n in ['localhost', 'a.localhost', 'printer.local', 'db.internal']) {
        await expectLater(checkedAddress(n, resolve: (_) async => fail('looked up $n')), throwsA(isA<ExtensionError>()), reason: n);
      }
    });

    test('a public address is allowed, and the connection goes to the very address that was checked', () async {
      var lookups = 0;
      InternetAddress? connectedTo;
      int? port;
      // the first lookup is public; any later one would be private (a rebinding name): it must never be asked again
      final open = pinnedConnectionFactory(
        resolve: (host) async => [InternetAddress(++lookups == 1 ? '93.184.216.34' : '127.0.0.1')],
        connect: (a, p) async {
          connectedTo = a;
          port = p;
          throw _Reached(a, p);
        },
      );
      await expectLater(open(Uri.parse('https://api.example.org/v1'), null, null), throwsA(isA<_Reached>()));
      expect(lookups, 1);
      expect(connectedTo?.address, '93.184.216.34');
      expect(port, 443);
    });

    test('no proxy is used (it would look the name up itself)', () async {
      final open = pinnedConnectionFactory(resolve: answers(['93.184.216.34']), connect: (a, p) async => throw _Reached(a, p));
      await expectLater(open(Uri.parse('https://api.example.org/'), 'proxy.example', 3128), throwsA(isA<ExtensionError>()));
    });
  });

  group('the pinned connection speaks TLS for the host it was asked for', () {
    // (the test binding hands out a client that answers 400 to everything: these tests need the real one)
    setUp(() => HttpOverrides.global = null);
    SecurityContext serverContext(String name) => SecurityContext()
      ..useCertificateChain('test/fixtures/tls/$name.cert.pem')
      ..usePrivateKey('test/fixtures/tls/$name.key.pem');

    /// A client that trusts exactly [trusted] and whose connections all go to [server] (the fake lookup says the name is a public address).
    HttpClient clientFor(SecureServerSocket server, List<String> trusted, List<InternetAddress> connectedTo) {
      final trust = SecurityContext(withTrustedRoots: false);
      for (final t in trusted) {
        trust.setTrustedCertificates('test/fixtures/tls/$t.cert.pem');
      }
      return pinnedHttpClient(
        resolve: answers(['93.184.216.34']),
        connect: (address, port) {
          connectedTo.add(address);
          return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
        },
        context: trust,
      );
    }

    test('a request goes out over TLS to the checked address, with the host as name', () async {
      final server = await SecureServerSocket.bind(InternetAddress.loopbackIPv4, 0, serverContext('ext-test'));
      addTearDown(server.close);
      final seen = Completer<String>();
      server.listen((socket) async {
        final bytes = <int>[];
        await for (final chunk in socket) {
          bytes.addAll(chunk);
          if (String.fromCharCodes(bytes).contains('\r\n\r\n')) break;
        }
        seen.complete(String.fromCharCodes(bytes));
        socket.add(utf8.encode('HTTP/1.1 200 OK\r\ncontent-length: 2\r\nconnection: close\r\n\r\nhi'));
        await socket.flush();
        await socket.close();
      });
      final to = <InternetAddress>[];
      final client = clientFor(server, ['ext-test'], to);
      addTearDown(() => client.close(force: true));
      final response = await (await client.getUrl(Uri.parse('https://ext-test.example/hello'))).close();
      expect(response.statusCode, 200);
      expect(await utf8.decodeStream(response), 'hi');
      // (the server only answers after a finished TLS handshake: what it read is the request, in clear, inside TLS)
      final request = await seen.future;
      expect(request, startsWith('GET /hello HTTP/1.1'));
      expect(request.toLowerCase(), contains('host: ext-test.example'));
      expect(to.map((a) => a.address), ['93.184.216.34'], reason: 'the connector was given the checked address, not the name');
    },
        // (on macOS Dart hands the check of a trusted certificate to the system's trust evaluation, which on the CI runner refuses this
        // fixture: "CERTIFICATE_VERIFY_FAILED: application verification failure". Not reproducible on Linux; the fixture is a 100-year
        // self-signed certificate, which Apple's rules (validity limits) most likely reject. The refusal tests below do run there.)
        skip: Platform.isMacOS ? 'the macOS trust evaluation refuses the self-signed test certificate (to be checked on a Mac)' : null);

    test('a certificate for another name is refused, even when the client trusts that certificate', () async {
      final server = await SecureServerSocket.bind(InternetAddress.loopbackIPv4, 0, serverContext('other-test'));
      addTearDown(server.close);
      server.listen((socket) => socket.destroy(), onError: (_) {});
      final client = clientFor(server, ['ext-test', 'other-test'], []);
      addTearDown(() => client.close(force: true));
      await expectLater(() async => (await client.getUrl(Uri.parse('https://ext-test.example/'))).close(), throwsA(isA<HandshakeException>()));
    });

    test('a certificate that is not trusted is refused', () async {
      final server = await SecureServerSocket.bind(InternetAddress.loopbackIPv4, 0, serverContext('ext-test'));
      addTearDown(server.close);
      server.listen((socket) => socket.destroy(), onError: (_) {});
      final client = clientFor(server, ['other-test'], []);
      addTearDown(() => client.close(force: true));
      await expectLater(() async => (await client.getUrl(Uri.parse('https://ext-test.example/'))).close(), throwsA(isA<HandshakeException>()));
    });
  });

  group('a store that rotates its key', () {
    late FakeStore store;
    late SimpleKeyPair next;
    late String nextKey;
    setUp(() async {
      store = await FakeStore.make();
      next = await Ed25519().newKeyPair();
      nextKey = base64.encode((await next.extractPublicKey()).bytes);
    });

    Future<Map<String, Object?>> handOver({SimpleKeyPair? by, String? key}) async {
      final k = key ?? nextKey;
      final sig = await Ed25519().sign([...utf8.encode(ExtensionStoreClient.nextKeyDomain), ...utf8.encode(k)], keyPair: by ?? store.pair);
      return {
        'nextKey': {'key': k, 'sig': base64.encode(sig.bytes)},
      };
    }

    Future<void> publish(int n, {SimpleKeyPair? signWith, Map<String, Object?> extra = const {}}) =>
        store.publish(sequence: n, entries: [entryFor('demo', manifestZip('demo'))], signWith: signWith, headExtra: extra);

    test('a head signed by the next key is accepted after the rotation, and the old key is refused for newer heads', () async {
      final memory = MemoryStoreMemory();
      await publish(1, extra: await handOver());
      expect((await store.client(memory: memory).page()).sequence, 1);
      // the store now signs with the new key; the app only has the old one built in
      await publish(2, signWith: next);
      expect((await store.client(memory: memory).page()).sequence, 2);
      // a head signed with the old key (stolen, say) is no longer accepted for a newer sequence
      await publish(3);
      await expectLater(store.client(memory: memory).page(), throwsA(isA<StoreException>()));
      await publish(3, signWith: next);
      expect((await store.client(memory: memory).page()).sequence, 3);
    });

    test('the old key still works until a head signed by the next key has been seen', () async {
      final memory = MemoryStoreMemory();
      await publish(1, extra: await handOver());
      await store.client(memory: memory).page();
      await publish(2);
      expect((await store.client(memory: memory).page()).sequence, 2);
    });

    test('a next key that the current key did not sign is ignored', () async {
      final memory = MemoryStoreMemory();
      final thief = await Ed25519().newKeyPair();
      await publish(1, extra: await handOver(by: thief));
      await store.client(memory: memory).page();
      await publish(2, signWith: next);
      await expectLater(store.client(memory: memory).page(), throwsA(isA<StoreException>()));
    });

    test('a next key in a head nobody trusts is never taken', () async {
      final memory = MemoryStoreMemory();
      final thief = await Ed25519().newKeyPair();
      final thiefKey = base64.encode((await thief.extractPublicKey()).bytes);
      await publish(1, signWith: thief, extra: await handOver(by: thief, key: thiefKey));
      await expectLater(store.client(memory: memory).page(), throwsA(isA<StoreException>()));
      await publish(2, signWith: thief);
      await expectLater(store.client(memory: memory).page(), throwsA(isA<StoreException>()));
    });

    test('the sequence still only goes up across a rotation', () async {
      final memory = MemoryStoreMemory();
      await publish(5, extra: await handOver());
      await store.client(memory: memory).page();
      await publish(6, signWith: next);
      await store.client(memory: memory).page();
      await publish(4, signWith: next);
      await expectLater(store.client(memory: memory).page(), throwsA(isA<StoreException>()));
    });

    test('what the head revokes is read, and a bad list is refused', () async {
      await publish(1, extra: {
        'revoked': [
          'bad-one',
          {'id': 'demo', 'versions': ['1.0.0']},
        ],
      });
      final page = await store.client().page();
      expect(page.revoked.map((r) => r.id), ['bad-one', 'demo']);
      expect(page.revoked[0].covers('bad-one', '9.9.9'), isTrue);
      expect(page.revoked[1].covers('demo', '1.0.0'), isTrue);
      expect(page.revoked[1].covers('demo', '1.1.0'), isFalse);
      await publish(2, extra: {
        'revoked': [42]
      });
      await expectLater(store.client().page(), throwsA(isA<StoreException>()));
    });
  });

  group('revoked and updated extensions', () {
    late Directory dir;
    late Map<String, String> saved;
    late FakeStore store;
    ExtensionService service() => ExtensionService((k) async => saved[k], (k, v) async => saved[k] = v, directory: () async => Directory('${dir.path}/ext'));

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('hard');
      saved = {};
      store = await FakeStore.make();
    });
    tearDown(() => deleteTree(dir));

    String manifestText(String id, String version, {List<String> permissions = const [], List<String> hosts = const []}) => jsonEncode({
          'id': id,
          'name': 'Demo',
          'version': version,
          'permissions': permissions,
          if (hosts.isNotEmpty) 'hosts': hosts,
          'tools': [
            {'id': 't', 'title': 'T'}
          ],
        });

    Future<ExtensionService> withDemo({String version = '1.0.0'}) async {
      final s = service();
      await s.installSource(manifestText('demo', version), "notation.tool('t', (c) => c.text);", fromStore: 'store.example.org');
      await s.setEnabled('demo', true);
      return s;
    }

    test('a revoked id is switched off, cannot be switched on, and stays so after a restart', () async {
      final s = await withDemo();
      expect(s.byId('demo')!.enabled, isTrue);
      final off = await s.applyRevocations('store.example.org', [const StoreRevocation('demo')]);
      expect(off, ['Demo']);
      expect(s.byId('demo')!.enabled, isFalse);
      expect(s.isRevoked('demo'), isTrue);
      await s.setEnabled('demo', true);
      expect(s.byId('demo')!.enabled, isFalse);
      final again = service();
      await again.load();
      expect(again.isRevoked('demo'), isTrue);
      await again.setEnabled('demo', true);
      expect(again.byId('demo')!.enabled, isFalse);
      // the store takes the revocation back
      await again.applyRevocations('store.example.org', const []);
      await again.setEnabled('demo', true);
      expect(again.byId('demo')!.enabled, isTrue);
    });

    test('a revoked version only covers that version: the next one can be installed and switched on', () async {
      final s = await withDemo();
      await s.applyRevocations('store.example.org', [const StoreRevocation('demo', ['1.0.0'])]);
      expect(s.byId('demo')!.enabled, isFalse);
      await s.installSource(manifestText('demo', '1.0.1'), "notation.tool('t', (c) => c.text);", fromStore: 'store.example.org');
      expect(s.isRevoked('demo'), isFalse);
      await s.setEnabled('demo', true);
      expect(s.byId('demo')!.enabled, isTrue);
    });

    test('a store only revokes what it installed itself', () async {
      final s = service();
      const script = "notation.tool('t', (c) => c.text);";
      await s.installSource(manifestText('from-file', '1.0.0'), script);
      await s.installSource(manifestText('from-other', '1.0.0'), script, fromStore: 'other.example.org');
      await s.installSource(manifestText('demo', '1.0.0'), script, fromStore: 'store.example.org');
      for (final id in ['from-file', 'from-other', 'demo']) {
        await s.setEnabled(id, true);
      }
      final off = await s.applyRevocations('store.example.org', [const StoreRevocation('from-file'), const StoreRevocation('from-other'), const StoreRevocation('demo')]);
      expect(off, ['Demo']);
      expect(s.byId('demo')!.enabled, isFalse);
      expect(s.byId('from-file')!.enabled, isTrue);
      expect(s.byId('from-other')!.enabled, isTrue);
      expect(s.isRevoked('from-file'), isFalse);
      expect(s.isRevoked('from-other'), isFalse);
      // nor does a restart change that
      final again = service();
      await again.load();
      expect(again.isRevoked('from-other'), isFalse);
      expect(again.isRevoked('demo'), isTrue);
    });

    test('an update the catalogue has is found (once a day), and none when the version is not newer', () async {
      final s = await withDemo();
      final v2 = manifestZip('demo', version: '1.1.0');
      store.files['/v1/extensions/demo/extension.zip'] = v2;
      await store.publish(sequence: 1, entries: [entryFor('demo', v2, version: '1.1.0')]);
      final client = store.client();
      await s.checkStoreUpdates(client, now: DateTime(2026, 12, 1, 8));
      expect(s.availableUpdates['demo']?.version, '1.1.0');
      final asked = store.urls.length;
      await s.checkStoreUpdates(client, now: DateTime(2026, 12, 1, 20));
      expect(store.urls.length, asked, reason: 'not again within a day');
      await s.checkStoreUpdates(client, now: DateTime(2026, 12, 2, 9));
      expect(store.urls.length, greaterThan(asked));
      // the same version: nothing to update
      final v1 = manifestZip('demo');
      await store.publish(sequence: 2, entries: [entryFor('demo', v1)]);
      await s.checkStoreUpdates(client, force: true);
      expect(s.availableUpdates, isEmpty);
    });

    test('an extension that came from a file is never replaced from the store', () async {
      final s = service();
      await s.installSource(manifestText('demo', '1.0.0'), "notation.tool('t', (c) => c.text);");
      final v2 = manifestZip('demo', version: '2.0.0');
      await store.publish(sequence: 1, entries: [entryFor('demo', v2, version: '2.0.0')]);
      await s.checkStoreUpdates(store.client(), force: true);
      expect(s.availableUpdates, isEmpty);
    });

    test('a revocation in the catalogue switches an installed extension off during the check', () async {
      final s = await withDemo();
      final v1 = manifestZip('demo');
      await store.publish(sequence: 1, entries: [entryFor('demo', v1)], headExtra: {
        'revoked': ['demo']
      });
      final off = await s.checkStoreUpdates(store.client(), force: true);
      expect(off, ['Demo']);
      expect(s.byId('demo')!.enabled, isFalse);
    });

    test('an update needs approval only when it asks for more permissions or websites', () {
      ExtensionManifest m(List<String> permissions, [List<String> hosts = const []]) => ExtensionManifest.fromJson(jsonDecode(manifestText('demo', '1', permissions: permissions, hosts: hosts)));
      expect(ExtensionService.needsApproval(m(['note.read']), m(['note.read'])), isFalse);
      expect(ExtensionService.needsApproval(m(['note.read']), m([])), isFalse);
      expect(ExtensionService.needsApproval(m([]), m(['note.read'])), isTrue);
      expect(ExtensionService.needsApproval(m(['network'], ['a.example.org']), m(['network'], ['a.example.org'])), isFalse);
      expect(ExtensionService.needsApproval(m(['network'], ['a.example.org']), m(['network'], ['a.example.org', 'b.example.org'])), isTrue);
      expect(ExtensionService.needsApproval(null, m([])), isTrue);
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    /// Like [settle], but goes on (up to 15 s, real time) until [done] is true: a slow runner needs more than 200 ms for a download
    /// and an install through the local store.
    Future<void> settleUntil(WidgetTester tester, bool Function() done) async {
      await settle(tester);
      for (var i = 0; i < 300 && !done(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    Future<void> open(WidgetTester tester, ExtensionService s) async {
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: ExtensionStorePage(service: s, client: store.client())));
      await settle(tester);
    }

    testWidgets('the store shows "Update available", and an update that asks for nothing more goes in place', (tester) async {
      final s = (await tester.runAsync(withDemo))!;
      final v2 = manifestZip('demo', version: '1.1.0');
      store.files['/v1/extensions/demo/extension.zip'] = v2;
      await tester.runAsync(() => store.publish(sequence: 1, entries: [entryFor('demo', v2, version: '1.1.0')]));
      await open(tester, s);
      expect(find.byKey(const ValueKey('store-update-demo')), findsOneWidget);
      expect(s.availableUpdates['demo']?.version, '1.1.0');
      await tester.tap(find.byKey(const ValueKey('store-install-demo')));
      await settleUntil(tester, () => s.byId('demo')!.manifest.version == '1.1.0');
      expect(find.byKey(const ValueKey('extension-review')), findsNothing, reason: 'same permissions: no review');
      expect(s.byId('demo')!.manifest.version, '1.1.0');
      expect(s.byId('demo')!.enabled, isTrue, reason: 'settings are kept');
      expect(s.availableUpdates, isEmpty);
      expect(find.byKey(const ValueKey('store-update-demo')), findsNothing);
    });

    testWidgets('an update that asks for a new permission is reviewed first, with the new one marked, and only goes in when approved', (tester) async {
      final s = (await tester.runAsync(withDemo))!;
      final v2 = manifestZip('demo', version: '1.1.0', permissions: ['note.read']);
      store.files['/v1/extensions/demo/extension.zip'] = v2;
      await tester.runAsync(() => store.publish(sequence: 1, entries: [entryFor('demo', v2, version: '1.1.0', permissions: ['note.read'])]));
      await open(tester, s);
      await tester.tap(find.byKey(const ValueKey('store-install-demo')));
      await settleUntil(tester, () => find.byKey(const ValueKey('extension-review')).evaluate().isNotEmpty);
      expect(find.byKey(const ValueKey('extension-review')), findsOneWidget);
      expect(find.textContaining('(new)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('extension-review-cancel')));
      await settle(tester);
      expect(s.byId('demo')!.manifest.version, '1.0.0', reason: 'not approved: nothing changed');
      await tester.tap(find.byKey(const ValueKey('store-install-demo')));
      await settleUntil(tester, () => find.byKey(const ValueKey('extension-review-install')).evaluate().isNotEmpty);
      await tester.tap(find.byKey(const ValueKey('extension-review-install')));
      await settleUntil(tester, () => s.byId('demo')!.manifest.version == '1.1.0');
      expect(s.byId('demo')!.manifest.version, '1.1.0');
      expect(s.byId('demo')!.granted, isEmpty, reason: 'the new permission still has to be given');
    });
  });
}
