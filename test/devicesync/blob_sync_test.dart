import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/compression.dart';
import 'package:notation_content/collab/secure_box.dart';
import 'package:notation_content/collab/transport.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';

import '../support/temp_dir.dart';
import 'harness.dart';

/// A link that remembers what is sent over it (as the other device opens it).
class _Spy implements PeerChannel {
  final PeerChannel inner;
  final SecureBox box;
  final List<Map<String, Object?>> sent = [];
  Future<void> _seen = Future.value();
  _Spy(this.inner, this.box);

  @override
  Future<String> binding() => inner.binding();

  @override
  Stream<Uint8List> get messages => inner.messages;

  @override
  Future<void> send(Uint8List message) {
    _seen = _seen.then((_) async {
      final plain = unpackMessageSync(await box.open(message));
      sent.add((jsonDecode(utf8.decode(plain)) as Map).cast<String, Object?>());
    });
    return inner.send(message);
  }

  Future<List<Map<String, Object?>>> all(String type) async {
    await _seen;
    return [for (final m in sent) if (m['t'] == type) m];
  }

  @override
  Future<void> get closed => inner.closed;

  @override
  Future<void> close() => inner.close();
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late SyncSecret secret;
  late String room;
  late Device a, b;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('blob_sync_');
    secret = SyncSecret.create(Random(3));
    room = (await secret.roomKeys()).room;
    a = await Device.create('Anna laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    b = await Device.create('Anna tablet', root, profileId: 'bbbbbbbbbbbbbbbb');
    for (final d in [a, b]) {
      for (final o in [a, b]) {
        await d.book.add(PairedDevice(id: o.identity.id, name: o.name, publicKey: o.identity.publicKey, addedAt: 1));
      }
    }
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await deleteTree(root);
  });

  Uint8List pdfBytes(int seed, int length) => Uint8List.fromList(List.generate(length, (i) => (i * 7919 + i ~/ 13 + seed * 31) & 255));

  Future<String> noteWithPdf(Device d, String title, String name, Uint8List bytes) async {
    final dir = await Directory('${d.dir.path}/pdfs').create(recursive: true);
    final file = File('${dir.path}/$name')..writeAsBytesSync(bytes);
    final id = await d.note(title, 'text of $title');
    await d.db.update('notes', {'pdf_name': name, 'pdf_path': file.path, 'pdf_page_count': 1}, where: 'id = ?', whereArgs: [id]);
    return id;
  }

  /// One meeting; [x] is cut after [cut] messages when that is given. Returns what [x] and [y] sent.
  Future<(_Spy, _Spy, List<dynamic>)> meet({int? cut, bool oldY = false}) async {
    final (c1, c2) = await pipe();
    final box = SecureBox(secret.messageKey);
    final sx = _Spy(cut == null ? c1 : CuttingChannel(c1, cut), box);
    final sy = _Spy(c2, box);
    final r = await Future.wait([a.session(sx, secret, room).run(), b.session(sy, secret, room, splitFiles: !oldY).run()]);
    return (sx, sy, r);
  }

  int pieces(List<Map<String, Object?>> blobs) => blobs.where((m) => m['d'] is String).length;

  test('the same PDF in two notes goes over once; the notes arrive whole', () async {
    final pdf = pdfBytes(1, 700 * 1024);
    final one = await noteWithPdf(a, 'One', 'one.pdf', pdf);
    final two = await noteWithPdf(a, 'Two', 'two.pdf', pdf);
    final (sx, _, r) = await meet();
    expect(r[0].ok && r[1].ok, isTrue, reason: '${r[0].problem} ${r[1].problem}');
    final blobs = await sx.all('blob');
    expect({for (final m in blobs) m['h']}, hasLength(1), reason: 'one file, whichever notes hold it');
    expect(pieces(blobs), (pdf.length / (256 * 1024)).ceil());
    final notes = await sx.all('note');
    expect(notes.where((m) => m['blobs'] != null), hasLength(2));
    expect(notes.map((m) => (m['bytes'] as String).length).reduce(max), lessThan(100 * 1024), reason: 'the notes went without the PDF');
    for (final id in [one, two]) {
      final got = (await b.repo.loadNote(id))!;
      expect(File(got.pdfPath!).readAsBytesSync(), pdf);
      expect(got.documentText, startsWith('text of'));
    }
    expect(Directory('${b.dir.path}/sync_blobs').existsSync(), isFalse, reason: 'what waited is cleared after a good meeting');
  });

  test('a device that has the file answers "have": it is not sent', () async {
    final pdf = pdfBytes(2, 600 * 1024);
    await noteWithPdf(b, 'Mine', 'mine.pdf', pdf); // the same file, in another note of the other device
    final id = await noteWithPdf(a, 'Theirs', 'theirs.pdf', pdf);
    final (sx, sy, r) = await meet();
    expect(r[0].ok && r[1].ok, isTrue, reason: '${r[0].problem} ${r[1].problem}');
    expect(await sx.all('blob'), isEmpty, reason: 'nothing was sent: the other device has the file');
    final need = await sy.all('need');
    expect(need.expand((m) => m['l'] as List), isEmpty);
    expect(File((await b.repo.loadNote(id))!.pdfPath!).readAsBytesSync(), pdf);
  });

  test('a device of an older version (it does not say it can) gets and gives whole notes', () async {
    final pdf = pdfBytes(3, 600 * 1024);
    final id = await noteWithPdf(a, 'Theirs', 'theirs.pdf', pdf);
    final back = pdfBytes(4, 500 * 1024);
    final other = await noteWithPdf(b, 'Back', 'back.pdf', back);
    final (sx, sy, r) = await meet(oldY: true);
    expect(r[0].ok && r[1].ok, isTrue, reason: '${r[0].problem} ${r[1].problem}');
    for (final m in [sx, sy]) {
      expect(await m.all('offer'), isEmpty);
      expect(await m.all('blob'), isEmpty);
      expect((await m.all('note')).where((n) => n['blobs'] != null), isEmpty);
    }
    expect(File((await b.repo.loadNote(id))!.pdfPath!).readAsBytesSync(), pdf);
    expect(File((await a.repo.loadNote(other))!.pdfPath!).readAsBytesSync(), back);
  });

  test('a connection cut anywhere leaves no half note and no half file, and the next meeting goes on from the files that came', () async {
    final first = pdfBytes(5, 900 * 1024);
    final second = pdfBytes(6, 900 * 1024);
    final ids = [await noteWithPdf(a, 'First', 'first.pdf', first), await noteWithPdf(a, 'Second', 'second.pdf', second)];
    final pdfs = {ids[0]: first, ids[1]: second};
    var finished = false;
    var lastPieces = 0;
    for (var cut = 6; cut < 120 && !finished; cut++) {
      final (sx, _, r) = await meet(cut: cut);
      finished = r[0].ok && r[1].ok;
      lastPieces = pieces(await sx.all('blob'));
      final stage = Directory('${b.dir.path}/sync_blobs');
      if (stage.existsSync()) {
        expect(stage.listSync().where((f) => f.path.endsWith('.part')), isEmpty, reason: 'cut $cut: a half file was left');
      }
      for (final e in pdfs.entries) {
        final got = await b.repo.loadNote(e.key);
        if (got == null) continue;
        expect(got.pdfPath, isNotNull, reason: 'cut $cut: a note without its PDF');
        expect(File(got.pdfPath!).readAsBytesSync(), e.value, reason: 'cut $cut: a half PDF');
      }
    }
    expect(finished, isTrue);
    for (final e in pdfs.entries) {
      expect(File((await b.repo.loadNote(e.key))!.pdfPath!).readAsBytesSync(), e.value);
    }
    expect(lastPieces, lessThan(2 * (900 * 1024 / (256 * 1024)).ceil()), reason: 'a file that came before the cut was not sent again');
  });
}
