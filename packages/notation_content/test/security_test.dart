import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:notation_content/collab/compression.dart';
import 'package:notation_content/collab/invite.dart';
import 'package:notation_content/collab/pdf_transfer.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notation_content/collab/secure_box.dart';
import 'package:notation_content/collab/session.dart';
import 'package:notation_content/collab/transport.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'package:notation_content/data/safe_zip.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/ui_types.dart';
import 'package:test/test.dart';

Uint8List _zip(Map<String, List<int>> files) {
  final archive = Archive();
  files.forEach((name, data) => archive.add(ArchiveFile(name, data.length, data)));
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

int _findSignature(Uint8List bytes, List<int> sig) {
  for (var i = 0; i + sig.length <= bytes.length; i++) {
    var ok = true;
    for (var j = 0; j < sig.length; j++) {
      if (bytes[i + j] != sig[j]) {
        ok = false;
        break;
      }
    }
    if (ok) return i;
  }
  throw StateError('signature not found');
}

Uint8List _craftedNoteWithImagePath(String imageEntryPath, List<int> imageBytes) {
  final manifest = {
    'format': 'uninote',
    'version': noteFileVersion,
    'note': {'id': 'crafted', 'title': 'Crafted'},
    'images': [
      {'id': 'img1', 'page': 0, 'file': imageEntryPath, 'x': 1, 'y': 2, 'w': 30, 'h': 40},
    ],
  };
  return _zip({
    'manifest.json': utf8.encode(jsonEncode(manifest)),
    imageEntryPath: imageBytes,
  });
}

Future<void> _waitUntil(bool Function() ok, String what, {Duration timeout = const Duration(seconds: 10)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!ok()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out waiting for: $what');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  group('arbitrary local file read protection', () {
    late Directory tempDir;
    late File secretFile;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('notation_sec_');
      secretFile = File('${tempDir.path}/server_secret')..writeAsStringSync('SERVER_SECRET_DATA');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('decodeNoteFile replaces raw archive image entry name with synthetic archive key', () {
      final bytes = _craftedNoteWithImagePath(secretFile.path, [1, 2, 3, 4]);
      final parsed = decodeNoteFile(bytes);
      final img = parsed.note.images[0]!.single;
      expect(img.path, startsWith('archive:'));
      expect(img.path, isNot(equals(secretFile.path)));
      expect(img.path, endsWith('.png'));
      expect(parsed.images['img1']!.bytes, Uint8List.fromList([1, 2, 3, 4]));
    });

    test('Replica.state without readImage omits bytes and never reads crafted secret file path', () {
      final bytes = _craftedNoteWithImagePath(secretFile.path, [9, 8, 7]);
      final parsed = decodeNoteFile(bytes);
      final replica = Replica('host');
      replica.localChanges(parsed.note);
      final ops = replica.state(parsed.note);
      final imgOp = ops.singleWhere((o) => o.kind == ElementKind.image);
      expect(imgOp.data.containsKey('bytes'), isFalse);
    });

    test('CollabSession.host never leaks local file path bytes and supports readImage callback', () async {
      final craftedBytes = _craftedNoteWithImagePath(secretFile.path, [5, 6, 7, 8]);
      final parsed = decodeNoteFile(craftedBytes);
      // Even if a caller somehow leaves a raw secret path on an ImageItem,
      // Replica.state + CollabBinding(readImage: ...) serves only in-memory bytes.
      final note = parsed.note;
      final memBytes = Uint8List.fromList([10, 20, 30]);
      final hub = LoopbackHub();
      final invite = SessionInvite.create('ws://localhost:1', random: Random(42));
      final binding = CollabBinding(
        note: () => note,
        change: (f) => f(),
        makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
        saveImage: (id, bytes, ext) => 'archive:$id.$ext',
        readImage: (path) => path.startsWith('archive:') ? memBytes : null,
        onNoteField: (f, d) => Replica.applyNoteField(note, f, d),
      );
      final host = CollabSession.host(invite, hub.host, binding, name: 'Host');
      final box = SecureBox(invite.messageKey);
      final rawGuest = await hub.guest.connect();
      final messages = <Map<String, Object?>>[];
      final sub = rawGuest.messages.listen((data) async {
        final plain = await box.open(data);
        final decoded = jsonDecode(utf8.decode(plain));
        if (decoded is Map) messages.add(decoded.cast<String, Object?>());
      });

      await rawGuest.send(await box.seal(Uint8List.fromList(utf8.encode(jsonEncode({
        't': 'join',
        'site': 'guest1',
        'name': 'Guest1',
        'nonce': 'abcd1234',
      })))));
      await _waitUntil(() => host.pending.length == 1, 'guest pending');
      await host.approve(host.pending.single.id);
      await _waitUntil(() => messages.any((m) => m['t'] == 'welcome'), 'welcome message');

      final welcome = messages.firstWhere((m) => m['t'] == 'welcome');
      final ops = (welcome['ops'] as List).cast<Map>();
      final imgOp = ops.singleWhere((o) => o['k'] == 'image');
      final data = imgOp['d'] as Map;
      expect(base64Decode(data['bytes'] as String), memBytes);
      expect(utf8.decode(base64Decode(data['bytes'] as String)), isNot(contains('SERVER_SECRET_DATA')));

      await sub.cancel();
      await rawGuest.close();
      await host.end();
      host.dispose();
    });

    test('Replica.imageBytes blocks empty, synthetic, traversal, NUL, and oversized paths', () {
      expect(Replica.imageBytes(''), isNull);
      expect(Replica.imageBytes('archive:img1_1.png'), isNull);
      expect(Replica.imageBytes('merge:img1.png'), isNull);
      expect(Replica.imageBytes('${tempDir.path}/../${tempDir.uri.pathSegments.where((s) => s.isNotEmpty).last}/server_secret'), isNull);
      expect(Replica.imageBytes('${secretFile.path}\x00.png'), isNull);
      expect(Replica.imageBytes(tempDir.path), isNull);

      final bigFile = File('${tempDir.path}/too_big.png');
      final raf = bigFile.openSync(mode: FileMode.write);
      try {
        raf.truncateSync(maxPeerImageBytes + 1);
      } finally {
        raf.closeSync();
      }
      expect(Replica.imageBytes(bigFile.path), isNull);

      expect(Replica.imageBytes(secretFile.path), Uint8List.fromList(utf8.encode('SERVER_SECRET_DATA')));
    });

    test('CollabSession.host with default reader refuses raw path containing ..', () async {
      final traversalPath = '${tempDir.path}/sub/../server_secret';
      Directory('${tempDir.path}/sub').createSync();
      final note = NoteData(id: 'n1');
      note.images[0] = [
        ImageItem(id: 'i1', path: traversalPath, position: Offset.zero, size: const Size(10, 10)),
      ];
      final hub = LoopbackHub();
      final invite = SessionInvite.create('ws://localhost:1', random: Random(7));
      final host = CollabSession.host(
        invite,
        hub.host,
        CollabBinding(
          note: () => note,
          change: (f) => f(),
          makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
          saveImage: (id, bytes, ext) => '',
          onNoteField: (f, d) => Replica.applyNoteField(note, f, d),
        ),
      );
      final box = SecureBox(invite.messageKey);
      final rawGuest = await hub.guest.connect();
      final messages = <Map<String, Object?>>[];
      final sub = rawGuest.messages.listen((data) async {
        final decoded = jsonDecode(utf8.decode(await box.open(data)));
        if (decoded is Map) messages.add(decoded.cast<String, Object?>());
      });
      await rawGuest.send(await box.seal(Uint8List.fromList(utf8.encode(jsonEncode({
        't': 'join',
        'site': 'guest1',
        'name': 'Guest1',
        'nonce': 'abcd1234',
      })))));
      await _waitUntil(() => host.pending.length == 1, 'guest pending');
      await host.approve(host.pending.single.id);
      await _waitUntil(() => messages.any((m) => m['t'] == 'welcome'), 'welcome');
      final welcome = messages.firstWhere((m) => m['t'] == 'welcome');
      final imgOp = (welcome['ops'] as List).cast<Map>().singleWhere((o) => o['k'] == 'image');
      expect((imgOp['d'] as Map).containsKey('bytes'), isFalse);

      await sub.cancel();
      await rawGuest.close();
      await host.end();
      host.dispose();
    });
  });

  group('decompression and ZIP limits', () {
    test('maxUnpackedMessage is 64 MiB and limit applies to raw JSON, _plain, and _zlib', () async {
      expect(maxUnpackedMessage, 64 * 1024 * 1024);

      final rawJson = Uint8List.fromList(utf8.encode('[${List.filled(100, 1).join(',')}]'));
      expect(() => unpackMessageSync(rawJson, limit: 32), throwsFormatException);
      await expectLater(() => unpackMessage(rawJson, limit: 32), throwsFormatException);
      expect(unpackMessageSync(rawJson, limit: rawJson.length), rawJson);

      final plainFramed = Uint8List.fromList([0x00, ...List.filled(100, 0x41)]);
      expect(() => unpackMessageSync(plainFramed, limit: 50), throwsFormatException);
      await expectLater(() => unpackMessage(plainFramed, limit: 50), throwsFormatException);
      expect(unpackMessageSync(plainFramed, limit: 100), hasLength(100));

      final packed = packMessageSync(Uint8List(5000));
      expect(() => unpackMessageSync(packed, limit: 1000), throwsFormatException);
      await expectLater(() => unpackMessage(packed, limit: 1000), throwsFormatException);
      expect(unpackMessageSync(packed, limit: 5000), hasLength(5000));
    });

    test('default ZIP limits are tightened and decodeNoteFile rejects oversized manifest and archive', () {
      expect(defaultMaxZipEntryBytes, 128 << 20);
      expect(defaultMaxZipTotalBytes, 256 << 20);

      final bytes = _zip({'manifest.json': utf8.encode('{}')});
      final forged = Uint8List.fromList(bytes);
      final at = _findSignature(forged, [0x50, 0x4b, 0x01, 0x02]);
      ByteData.sublistView(forged).setUint32(at + 24, maxNoteManifestBytes + 1, Endian.little);
      expect(() => decodeNoteFile(forged), throwsA(isA<NoteFileException>()));

      final multi = _zip({
        'manifest.json': utf8.encode(jsonEncode({'format': 'uninote', 'version': 1, 'note': {}})),
        'a.bin': List.filled(400, 1),
        'b.bin': List.filled(400, 2),
      });
      expect(() => decodeNoteFile(multi, maxTotalBytes: 500), throwsA(isA<NoteFileException>()));
      expect(() => decodeNoteFile(multi, maxEntryBytes: 300), throwsA(isA<NoteFileException>()));
      expect(() => decodeNoteFile(multi, maxTotalBytes: 2000), returnsNormally);
    });
  });

  group('PDF transfer and NotePdfs limits', () {
    test('PdfTransfer.from enforces total byte budget, layout length, and pages validity', () {
      final one = Uint8List.fromList(utf8.encode('%PDF-1.4 ${'a' * 100}'));
      final two = Uint8List.fromList(utf8.encode('%PDF-1.4 ${'b' * 100}'));
      expect(
        PdfTransfer.from({'name': 'a.pdf', 'bytes': base64Encode(one), 'pages': 1}, maxTotalBytes: 50),
        isNull,
      );
      expect(
        PdfTransfer.from({'name': 'a.pdf', 'bytes': base64Encode(one), 'pages': -1}),
        isNull,
      );
      expect(
        PdfTransfer.from({'name': 'a.pdf', 'bytes': base64Encode(one), 'pages': double.nan}),
        isNull,
      );
      expect(
        PdfTransfer.from({
          'name': 'a.pdf',
          'bytes': base64Encode(one),
          'pages': 1,
          'more': [
            {'name': 'b.pdf', 'bytes': base64Encode(two), 'pages': 1},
          ],
          'layout': [
            [0, 0],
            [1, 0],
          ],
        }, maxTotalBytes: one.length + two.length - 1),
        isNull,
      );
      final ok = PdfTransfer.from({
        'name': 'a.pdf',
        'bytes': base64Encode(one),
        'pages': 1,
        'more': [
          {'name': 'b.pdf', 'bytes': base64Encode(two), 'pages': 1},
        ],
        'layout': [
          [0, 0],
          [1, 0],
        ],
      }, maxTotalBytes: one.length + two.length);
      expect(ok, isNotNull);
      expect(ok!.more, hasLength(1));

      final hugeLayout = List.generate(PdfTransfer.maxLayoutPages + 1, (_) => [-1, 0]);
      expect(
        PdfTransfer.from({
          'name': 'a.pdf',
          'bytes': base64Encode(one),
          'pages': 1,
          'more': const [],
          'layout': hugeLayout,
        }),
        isNull,
      );
    });

    test('NotePdfs.fromJson rejects layouts over 10,000 blank pages', () {
      final json = {
        'files': [
          {'name': 'a.pdf', 'path': '', 'sha256': '', 'pages': 1},
        ],
        'layout': List.generate(NotePdfs.maxLayoutPages + 1, (_) => [-1, 0]),
      };
      expect(NotePdfs.fromJson(json), isNull);
    });
  });

  group('malformed peer JSON deserialization', () {
    test('Version.tryFromJson and Version.fromJson reject invalid inputs without TypeError or RangeError', () {
      const badValues = <Object?>[
        null,
        'bad',
        <Object?>[],
        [1],
        ['a', 'b'],
        [1, 2],
        [double.nan, 'a'],
        [double.infinity, 'a'],
        [1, 'a', 'extra'],
      ];
      for (final bad in badValues) {
        expect(Version.tryFromJson(bad), isNull, reason: 'tryFromJson($bad)');
        expect(() => Version.fromJson(bad), throwsFormatException, reason: 'fromJson($bad)');
      }
      expect(Version.fromJson([3, 'siteA']), const Version(3, 'siteA'));
    });

    test('CollabOp.fromJson rejects invalid v, generation, and data', () {
      expect(CollabOp.fromJson({'k': 'stroke', 'i': 's1', 'v': 'bad'}), isNull);
      expect(CollabOp.fromJson({'k': 'stroke', 'i': 's1', 'v': [1, 'a'], 'g': -1}), isNull);
      expect(CollabOp.fromJson({'k': 'stroke', 'i': 's1', 'v': [1, 'a'], 'g': 'two'}), isNull);
      expect(CollabOp.fromJson({'k': 'stroke', 'i': 's1', 'v': [1, 'a'], 'g': double.nan}), isNull);
      expect(CollabOp.fromJson({'k': 'stroke', 'i': 's1', 'v': [1, 'a'], 'd': [1, 2, 3]}), isNull);
      final ok = CollabOp.fromJson({
        'k': 'stroke',
        'i': 's1',
        'v': [1, 'a'],
        'g': 2,
        'd': {'p': 0, 123: 'ignored'},
      });
      expect(ok, isNotNull);
      expect(ok!.data, {'p': 0});
    });

    test('Replica.apply handles malformed ops safely and sanitizes image extension', () {
      final note = NoteData(id: 'n');
      final replica = Replica('a');
      final savedExts = <String>[];
      bool apply(CollabOp op) => replica.apply(
            note,
            op,
            makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
            saveImage: (id, bytes, ext) {
              savedExts.add(ext);
              return 'mem:$id.$ext';
            },
            onNoteField: (f, d) => Replica.applyNoteField(note, f, d),
          );

      expect(apply(const CollabOp(ElementKind.stroke, 's1', Version(1, 'a'), data: {'pts': '!!!bad-b64!!!', 'c': 0xFF000000})), isFalse);
      expect(apply(const CollabOp(ElementKind.stroke, 's2', Version(2, 'a'), data: {'pts': '', 'c': 'red'})), isFalse);
      expect(apply(const CollabOp(ElementKind.stroke, 's3', Version(3, 'a'), data: {'pts': '', 'c': 0xFF000000, 'p': 99999999})), isFalse);
      expect(apply(const CollabOp(ElementKind.mark, 'm1', Version(4, 'a'), data: {'c': 'yellow'})), isFalse);
      expect(apply(const CollabOp(ElementKind.image, 'i1', Version(5, 'a'), data: {'bytes': '!!!bad!!!'})), isFalse);
      expect(apply(const CollabOp(ElementKind.image, 'i2', Version(6, 'a'), data: {'bytes': 12345})), isFalse);
      expect(apply(const CollabOp(ElementKind.box, 'b1', Version(7, 'a'), data: {'text': 999, 'a': 123, 'ly': 456, 'gr': 789, 'ci': 101})), isTrue);
      expect(apply(const CollabOp(ElementKind.note, 'doc', Version(8, 'a'), data: {'text': 999})), isTrue);
      Replica.applyNoteField(note, 'setup', {'layers': null});
      expect(note.layers.isPlain, isTrue);
      Replica.applyNoteField(note, 'setup', {'layers': 12345});
      expect(note.layers.isPlain, isTrue);
      expect(
        apply(CollabOp(ElementKind.image, 'i3', const Version(9, 'a'), data: {
          'bytes': base64Encode([1, 2, 3]),
          'ext': '../../sh',
        })),
        isTrue,
      );
      expect(savedExts, ['png']);
    });

    test('HostDesk survives malformed join, ops, and pdf messages and still syncs valid guest', () async {
      final note = NoteData(id: 'room');
      final hub = LoopbackHub();
      final invite = SessionInvite.create('ws://localhost:1', random: Random(99));
      final host = CollabSession.host(
        invite,
        hub.host,
        CollabBinding(
          note: () => note,
          change: (f) => f(),
          makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
          saveImage: (id, bytes, ext) => 'mem:$id.$ext',
          onNoteField: (f, d) => Replica.applyNoteField(note, f, d),
        ),
      );
      final box = SecureBox(invite.messageKey);

      // 1) Malicious peer sends join without valid site
      final badJoin = await hub.guest.connect();
      final badJoinSub = badJoin.messages.listen((_) {});
      await badJoin.send(await box.seal(Uint8List.fromList(utf8.encode(jsonEncode({
        't': 'join',
        'site': 123,
        'name': 456,
      })))));
      await badJoin.closed.timeout(const Duration(seconds: 5));
      await badJoinSub.cancel();

      // 2) Admitted malicious peer sends malformed ops and pdf
      final attacker = await hub.guest.connect();
      final attackerSub = attacker.messages.listen((_) {});
      await attacker.send(await box.seal(Uint8List.fromList(utf8.encode(jsonEncode({
        't': 'join',
        'site': 'attacker',
        'name': 999,
        'nonce': 'n1',
      })))));
      await _waitUntil(() => host.pending.length == 1, 'attacker pending');
      await host.approve(host.pending.single.id);
      await _waitUntil(() => host.participants.any((p) => p.site == 'attacker'), 'attacker admitted');

      await attacker.send(await box.seal(Uint8List.fromList(utf8.encode(jsonEncode({'t': 'ops', 'ops': 'not-a-list'})))));
      await attacker.send(await box.seal(Uint8List.fromList(utf8.encode(jsonEncode({
        't': 'ops',
        'ops': [
          {'k': 'stroke', 'i': 'bad', 'v': 'not-a-version'},
          {'k': 'image', 'i': 'badimg', 'v': [1, 'attacker'], 'd': {'bytes': '!!!'}},
        ],
      })))));
      await attacker.send(await box.seal(Uint8List.fromList(utf8.encode(jsonEncode({
        't': 'pdf',
        'f': {'name': 'x.pdf', 'bytes': '!!!', 'pages': -5},
      })))));

      // 3) Honest guest joins and syncs a valid note title change
      final honest = await CollabSession.join(
        invite,
        _LoopbackJoin(hub),
        name: 'Honest',
        onWelcome: (_) {},
      );
      await _waitUntil(() => host.pending.length == 1, 'honest pending');
      await host.approve(host.pending.single.id);
      await _waitUntil(() => honest.state == SessionState.live, 'honest live');

      await attacker.send(await box.seal(Uint8List.fromList(utf8.encode(jsonEncode({
        't': 'ops',
        'ops': [
          {
            'k': 'note',
            'i': 'title',
            'v': [10, 'attacker'],
            'd': {'title': 'Still Alive'},
          },
        ],
      })))));
      await _waitUntil(() => note.title == 'Still Alive', 'valid op applied after malformed ops');

      await honest.end();
      honest.dispose();
      await attackerSub.cancel();
      await attacker.close();
      await host.end();
      host.dispose();
    });
  });
}

class _LoopbackJoin implements JoinTransport {
  final LoopbackHub hub;
  _LoopbackJoin(this.hub);

  @override
  void Function(String stage)? onStage;

  @override
  Future<PeerChannel> connect() => hub.guest.connect();
}
