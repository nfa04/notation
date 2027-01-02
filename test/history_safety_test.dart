// Ways work could be lost. Each of these failed once, or guards against one that did.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notes/data/app_database.dart';

import 'support/history_fixture.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Bench bench;
  late String id;

  setUp(() async {
    bench = await Bench.open();
    id = await bench.notes.createNote(title: 'Plan');
  });
  tearDown(() => bench.close());

  test('a picture that is missing from the store is an error, not a picture to take out of the note', () async {
    final v = await bench.commit(id, (n) => n.images = {0: [bench.image('i', [1, 2, 3])]});
    for (final f in Directory('${bench.support}/versions/blobs').listSync()) {
      f.deleteSync();
    }
    await expectLater(bench.history.restoreChanges(v, await bench.load(id)), throwsA(anything));
    await expectLater(bench.history.prepareCherryPick(v), throwsA(anything));
  });

  test('a branch from an old version keeps that version, however old it is', () async {
    await bench.commit(id, (n) => n.strokes = {0: [line('a', 10)]});
    final old = await bench.commit(id, (n) => n.strokes = {0: [line('a', 10), line('b', 40)]});
    bench.clock = bench.clock.add(const Duration(days: 90));
    await bench.change(id, (n) => n.strokes = {0: [line('c', 70)]});
    await bench.history.createBranch(id, 'back then', from: old);
    final head = await bench.history.head(id, 'back then');
    expect(head?.id, old.id);
    await bench.checkGraph(id);
  });

  test('deleting a version while another is being made leaves the graph whole', () async {
    await bench.commit(id, (n) => n.strokes = {0: [line('a', 10)]});
    final second = await bench.commit(id, (n) => n.strokes = {0: [line('a', 10), line('b', 40)]});
    await bench.change(id, (n) => n.strokes = {0: [line('a', 10), line('c', 70)]});
    final release = Completer<void>();
    bench.gate = () => release.future; // (the snapshot stops with what it is made from already looked up)
    final making = bench.history.snapshot(id);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final deleting = bench.history.delete(second);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    release.complete();
    await Future.wait<void>([making, deleting]);
    await bench.checkGraph(id);
  });

  test('a note that is put away while a version is being made leaves no copy behind', () async {
    await bench.change(id, (n) => n.strokes = {0: [line('a', 10)]});
    final release = Completer<void>();
    bench.gate = () => release.future;
    final making = bench.history.snapshot(id);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final forgetting = bench.history.forgetNote(id);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    release.complete();
    await Future.wait<void>([making, forgetting]);
    expect(await bench.db.query('note_versions'), isEmpty);
  });

  test('a picture bigger than what a peer may send is still restored', () async {
    final big = Uint8List(26 << 20);
    final v = await bench.commit(id, (n) => n.images = {0: [bench.image('big', big)]});
    await bench.change(id, (n) => n.images = {});
    await bench.becomes(v);
    expect((await bench.load(id)).images[0]?.single.id, 'big');
  });

  test('the version a stash was set aside as is not where its branch is', () async {
    final saved = await bench.commit(id, (n) => n.strokes = {0: [line('a', 10)]});
    await bench.history.keep(saved, 'mine');
    await bench.change(id, (n) => n.strokes = {0: [line('a', 10), line('draft', 40)]});
    await bench.history.stash(id, 's');
    await bench.db.delete('note_branches'); // (a note from before branches had rows)
    expect((await bench.history.head(id, 'main'))?.id, saved.id);
  });

  test('replica: a change from a peer keeps its limit', () async {
    final note = await bench.load(id);
    final huge = CollabOp(ElementKind.image, 'x', const Version(1, 'peer'), data: {'p': 0, 'bytes': 'A' * (maxPeerImageBase64 + 4)});
    Replica('peer').apply(note, huge, makeBox: (_) => throw StateError('none'), saveImage: (_, _, _) => 'p', onNoteField: (_, _) {});
    expect(note.images, isEmpty);
    expect(await bench.history.list(id), isEmpty);
  });

  test('deleting a branch leaves the versions another branch is at', () async {
    await bench.commit(id, (n) => n.strokes = {0: [line('a', 10)]});
    await bench.history.createBranch(id, 'idea');
    final on = await bench.commit(id, (n) => n.strokes = {0: [line('a', 10), line('i', 40)]});
    await bench.history.switchTo(id, 'main');
    await bench.history.createBranch(id, 'other');
    await bench.history.switchTo(id, 'main');
    await bench.db.update('note_branches', {'head': on.id}, where: "name = 'other'");
    await bench.history.deleteBranch(id, 'idea');
    expect((await bench.history.head(id, 'other'))?.id, on.id);
    await bench.checkGraph(id);
  });

  test('a version made while a picture was not there does not pass for the note without it', () async {
    final picture = bench.image('late', [1, 2, 3]);
    final file = File(picture.path)..deleteSync(); // (named by the note, not arrived yet)
    final early = await bench.commit(id, (n) => n.images = {0: [picture]});
    expect(early.complete, isFalse);
    await expectLater(bench.history.safetySnapshot(id, reason: early.reason), throwsA(anything));
    await expectLater(bench.history.createBranch(id, 'idea'), throwsA(anything));
    expect((await bench.history.snapshot(id))!.id, early.id, reason: 'still missing: not a new version every time');

    file.writeAsBytesSync([1, 2, 3]);
    final whole = (await bench.history.snapshot(id))!;
    expect(whole.id, isNot(early.id));
    expect(whole.complete, isTrue);
    expect((await bench.history.read(whole)).note.images[0]!.single.id, 'late');
    // going back to the early one is refused: it would take the picture out
    await expectLater(bench.history.restoreChanges(early, await bench.load(id)), throwsA(anything));
  });

  test('a version made while the PDF was not there says so', () async {
    final v = await bench.commit(id, (n) {
      n.pdfName = 'a.pdf';
      n.pdfPath = '${bench.support}/not-there.pdf';
      n.pdfPageCount = 1;
    });
    expect(v.complete, isFalse);
    await expectLater(bench.history.restoreChanges(v, await bench.load(id)), throwsA(anything));
  });
}
