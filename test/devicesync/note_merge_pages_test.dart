import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/devicesync/note_merge.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_library.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/ink_link.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:notation_content/search/search_query.dart';

import '../cloudsync/memory_cloud_folder.dart';
import '../support/temp_dir.dart';
import 'harness.dart';

/// A library whose editor saves the note just as the sync reads it.
class _SavedWhileRead extends SyncLibrary {
  Future<void> Function()? save;

  _SavedWhileRead(super.base) : super.sharing();

  @override
  Future<Uint8List?> noteBytes(String id, {bool withRecordings = false}) async {
    final now = save;
    save = null;
    await now?.call();
    return super.noteBytes(id, withRecordings: withRecordings);
  }
}

/// A notebook whose pages were put in, taken out or moved on one device while another wrote on it: what is merged lies on the page it
/// was written on.
void main() {
  setUpAll(AppDatabase.initFfi);

  test('a save while a note counts as agreed: the mark has the version of the content it keeps', () async {
    final root = await Directory.systemTemp.createTemp('merge_mark_');
    final d = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    addTearDown(() async {
      await d.db.close();
      await deleteTree(root);
    });
    final id = await d.repo.createNote(title: 'Saved');
    final library = _SavedWhileRead(d.library)
      ..save = () async {
        await Future<void>.delayed(const Duration(milliseconds: 3));
        await d.repo.saveNote((await d.repo.loadNote(id))!);
      };
    await library.markNoteAgreed(id, ['peer']);
    final mark = (await d.db.query('sync_marks', where: 'peer = ? AND id = ?', whereArgs: ['peer', id])).single;
    expect(mark['version'], await d.repo.noteHlc(id));
    expect(mark['base'], isNotNull);
  });

  DrawingStroke stroke(String id, [double y = 0]) {
    // (each has its own place on the page)
    final at = y != 0 ? y : (id.codeUnits.fold(0, (a, b) => (a * 31 + b) % 900)).toDouble();
    return DrawingStroke(id: id, color: const Color(0xff000000), width: 2, points: [Offset(10, at), Offset(30, at + 5)]);
  }

  NoteData note(List<List<String>> pages) {
    final n = NoteData(id: 'n');
    n.strokes = {
      for (var i = 0; i < pages.length; i++)
        if (pages[i].isNotEmpty) i: [for (final id in pages[i]) stroke(id)],
    };
    return n;
  }

  Uint8List file(NoteData n) => encodeNoteFile(NoteFileParts(n));
  Map<String, int> placed(NoteData n) => {for (final e in n.strokes.entries) for (final s in e.value) s.id: e.key};

  /// The pages of the merge of [a] and [b], which grew from [base]: the same whichever of the two is here.
  Map<String, int> merged(List<List<String>> base, List<List<String>> a, List<List<String>> b, {int conflicts = 0}) {
    final slim = NoteMerge.slim(file(note(base)))!;
    final one = NoteMerge.merge(base: slim, local: file(note(a)), theirs: file(note(b)))!;
    final two = NoteMerge.merge(base: slim, local: file(note(b)), theirs: file(note(a)))!;
    expect((one.conflicts, two.conflicts), (conflicts, conflicts));
    final here = placed(decodeNoteFile(one.bytes).note);
    if (conflicts == 0) expect(placed(decodeNoteFile(two.bytes).note), here);
    return here;
  }

  const base = [
    ['p0'],
    ['p1'],
    ['p2'],
  ];

  test('a page put in on one side: what the other wrote on a later page stays on that page', () {
    expect(
      merged(base, [['p0'], [], ['p1'], ['p2']], [['p0'], ['p1'], ['p2', 'new']]),
      {'p0': 0, 'p1': 2, 'p2': 3, 'new': 3},
    );
  });

  test('both put a page in at the same place', () {
    final got = merged(base, [['p0'], ['a'], ['p1'], ['p2']], [['p0'], ['b'], ['p1'], ['p2', 'more']]);
    expect(got.keys, unorderedEquals(['p0', 'p1', 'p2', 'a', 'b', 'more']));
    expect(got['more'], got['p2']);
    expect(got['p1'], greaterThan(got['a']!));
    expect(got['p1'], greaterThan(got['b']!));
  });

  test('a page taken out on one side goes, unless the other wrote on it', () {
    expect(merged(base, [['p0'], ['p2']], [['p0'], ['p1'], ['p2', 'new']]), {'p0': 0, 'p2': 1, 'new': 1});
    expect(merged(base, [['p0'], ['p2']], [['p0'], ['p1', 'new'], ['p2']]), {'p0': 0, 'new': 1, 'p2': 2});
  });

  test('pages in a new order on one side', () {
    expect(merged(base, [['p2'], ['p0'], ['p1']], [['p0', 'x'], ['p1'], ['p2', 'y']]), {'p2': 0, 'y': 0, 'p0': 1, 'x': 1, 'p1': 2});
  });

  test('a thing erased on one side and moved off a page the other took out is changed on both: a copy is kept', () {
    final slim = NoteMerge.slim(file(note([['p0', 'q'], ['p1'], ['p2']])))!;
    final erased = file(note([['p0'], ['p1'], ['p2']]));
    // the first page is taken out, after q was dragged from it to the next
    final dragged = note([['p1'], ['p2']]);
    dragged.strokes[0]!.add(stroke('q', 800));
    for (final (local, theirs) in [(erased, file(dragged)), (file(dragged), erased)]) {
      expect(NoteMerge.merge(base: slim, local: local, theirs: theirs)!.conflicts, 1);
    }
  });

  test('what names a page beside the strokes goes along', () {
    NoteFileParts parts(List<List<String>> pages, {int? about}) {
      final n = note(pages);
      if (about != null) {
        n.textBoxes[about] = [TextBoxWidgetModel(id: 'box', position: const Offset(5, 5), initialText: 'text')];
        n.highlights[about] = [PdfHighlight(id: 'mark', rect: const Rect.fromLTRB(0, 0, 5, 5), color: const Color(0x55ffff00))];
        n.strokes[about]!.first.inkLink = InkLink.page(about);
      }
      return NoteFileParts(
        n,
        ink: about == null ? InkReadingParts.none : InkReadingParts(texts: [InkText(key: 'k', page: about, text: 'word', bounds: const Rect.fromLTRB(0, 0, 10, 10))]),
        ai: about == null ? const [] : [NoteAiRow(noteId: 'n', kind: 'answer', key: '1', content: 'c', createdAt: DateTime(2026), cites: [CitedPlace('n', page: about), const CitedPlace('other', page: 1)])],
      );
    }

    final slim = NoteMerge.slim(file(note(base)))!;
    final out = NoteMerge.merge(base: slim, local: file(note([[], ['p0'], ['p1'], ['p2']])), theirs: encodeNoteFile(parts(base, about: 1)))!;
    final got = decodeNoteFile(out.bytes);
    expect(got.note.textBoxes.keys, [2]);
    expect(got.note.highlights.keys, [2]);
    expect(got.note.strokes[2]!.first.inkLink!.page, 2);
    expect(got.ink.texts.single.page, 2);
    expect([for (final c in got.ai.single.cites) (c.noteId, c.page)], [('n', 2), ('other', 1)]);
  });

  test('any changes of pages and any writing, on two or three devices: nothing is lost and nothing strays', () {
    var next = 0;
    // (`o`: what was there before; a page is a list of what is on it)
    List<List<String>> edit(Random r, List<List<String>> from, String who, Set<String> erased) {
      final pages = [for (final p in from) [...p]];
      final ops = 1 + r.nextInt(5);
      for (var k = 0; k < ops; k++) {
        final i = r.nextInt(pages.length + 1);
        final kind = r.nextInt(7);
        if (kind == 0) {
          pages.insert(i, [if (r.nextBool()) '$who${next++}']);
        } else if (i >= pages.length) {
          continue;
        } else if (kind == 1 && pages.length > 1) {
          erased.addAll(pages.removeAt(i));
        } else if (kind == 2) {
          final page = pages.removeAt(i);
          pages.insert(r.nextInt(pages.length + 1), page);
        } else if (kind == 3 && pages[i].length > 1) {
          erased.add(pages[i].removeAt(r.nextInt(pages[i].length)));
        } else {
          pages[i].add('$who${next++}');
        }
      }
      return pages;
    }

    for (var seed = 0; seed < 300; seed++) {
      final r = Random(seed);
      next = 0;
      final from = [for (var i = 0; i < 2 + r.nextInt(4); i++) [for (var j = 0; j < 1 + r.nextInt(3); j++) 'o${next++}']];
      final erased = <String>{};
      final sides = [for (final who in ['a', 'b', 'c']) edit(r, from, who, erased)];
      final slim = NoteMerge.slim(file(note(from)))!;
      Uint8List merge(Uint8List local, Uint8List theirs) => NoteMerge.merge(base: slim, local: local, theirs: theirs)!.bytes;
      final [a, b, c] = [for (final s in sides) file(note(s))];
      final two = placed(decodeNoteFile(merge(a, b)).note);
      expect(placed(decodeNoteFile(merge(b, a)).note), two, reason: 'seed $seed');
      for (final (pages, devices) in [(two, sides.sublist(0, 2)), (placed(decodeNoteFile(merge(merge(a, b), c)).note), sides)]) {
        for (final side in devices) {
          for (final page in side) {
            for (final id in page) {
              if (!erased.contains(id)) expect(pages.keys, contains(id), reason: 'seed $seed');
            }
            if (devices.length == 2 || pages.keys.isNotEmpty) {
              final there = {for (final id in page) if (id.startsWith('o') && pages.containsKey(id)) pages[id]!};
              expect(there.length, lessThanOrEqualTo(1), reason: 'seed $seed: one page became two');
              if (there.length == 1) {
                for (final id in page) {
                  if (pages.containsKey(id)) expect(pages[id], there.single, reason: 'seed $seed: $id left its page');
                }
              }
            }
          }
        }
      }
    }
  });

  group('through a cloud folder', () {
    late Directory root;
    late Device a, b;
    late MemoryCloudFolder cloud;
    late SyncSecret secret;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('merge_pages_');
      secret = SyncSecret.create(Random(9));
      cloud = MemoryCloudFolder();
      a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
      b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
      for (final d in [a, b]) {
        for (final other in [a, b]) {
          await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
        }
      }
    });
    tearDown(() async {
      NoteMerge.alignsPages = true;
      await a.db.close();
      await b.db.close();
      await deleteTree(root);
    });

    // [old]: the tablet merges by the numbers alone, as a version that does not align pages does
    Future<void> run(Device d, {bool old = false}) async {
      NoteMerge.alignsPages = !(old && d == b);
      final r = await FolderSync(folder: cloud, library: d.library, book: d.book, settings: d.settings, deviceId: d.identity.id, deviceName: d.name, key: secret.cloudKey, encrypted: true).run();
      expect(r.problems, isEmpty);
    }

    Future<void> change(Device d, String id, void Function(NoteData n) f) async {
      await Future<void>.delayed(const Duration(milliseconds: 3));
      final n = (await d.repo.loadNote(id))!;
      f(n);
      await d.repo.saveNote(n);
    }

    for (final old in [false, true]) {
      for (final first in ['the one that wrote', 'the one that put a page in']) {
        test('both changed, ${old ? 'an older version on the tablet, ' : ''}$first syncs first: the devices settle', () async {
          final id = await a.repo.createNote(title: 'Pages');
          await change(a, id, (n) => n.strokes = {0: [stroke('p0', 100)], 1: [stroke('p1', 200)]});
          for (var i = 0; i < 2; i++) {
            await run(a, old: old);
            await run(b, old: old);
          }
          await change(a, id, (n) => n.strokes = {0: n.strokes[0]!, 2: n.strokes[1]!});
          await change(b, id, (n) => n.strokes[1]!.add(stroke('new', 300)));
          final order = first == 'the one that wrote' ? [b, a] : [a, b];
          for (var i = 0; i < 4; i++) {
            for (final d in order) {
              await run(d, old: old);
            }
          }
          Future<Object> state() async => [for (final d in [a, b]) [for (final n in await d.db.query('notes', columns: ['id', 'hlc'], orderBy: 'id')) '${n['id']} ${n['hlc']}']];
          final settled = await state();
          for (final d in order) {
            await run(d, old: old);
          }
          expect(await state(), settled);
          expect(placed((await a.repo.loadNote(id))!), placed((await b.repo.loadNote(id))!));
          if (!old) {
            expect(placed((await a.repo.loadNote(id))!), {'p0': 0, 'p1': 2, 'new': 2});
          }
        });
      }
    }
  });

  // two devices that each had a note from a third one and changed it before they ever met about it: no agreement of their own, so no
  // base of one, but both grew from what the third gave them
  test('without an agreement between the two, what both grew from is merged: no copy', () async {
    final root = await Directory.systemTemp.createTemp('merge_third_');
    final secret = SyncSecret.create(Random(4));
    final room = (await secret.roomKeys()).room;
    final devices = [for (final name in ['Laptop', 'Tablet', 'Phone']) await Device.create(name, root, profileId: 'aaaaaaaaaaaaaaaa')];
    final [a, b, c] = devices;
    addTearDown(() async {
      for (final d in devices) {
        await d.db.close();
      }
      await deleteTree(root);
    });
    for (final d in devices) {
      for (final other in devices) {
        await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
      }
    }
    Future<void> meet(Device x, Device y) async {
      final (c1, c2) = await pipe();
      final r = await Future.wait([x.session(c1, secret, room).run(), y.session(c2, secret, room).run()]);
      expect(r[0].ok && r[1].ok, isTrue, reason: '${r[0].problem} ${r[1].problem}');
    }

    Future<void> write(Device d, String id, String what, double y) async {
      await Future<void>.delayed(const Duration(milliseconds: 3));
      final n = (await d.repo.loadNote(id))!;
      (n.strokes[0] ??= []).add(stroke(what, y));
      await d.repo.saveNote(n);
    }

    final id = await c.repo.createNote(title: 'Pages');
    await write(c, id, 'p0', 100);
    await meet(c, a);
    await meet(c, b);
    await write(a, id, 'from-a', 200);
    await write(b, id, 'from-b', 300);
    await meet(a, b);
    await meet(a, b);
    for (final d in [a, b]) {
      expect(placed((await d.repo.loadNote(id))!).keys, unorderedEquals(['p0', 'from-a', 'from-b']));
      expect((await d.repo.listNotes()).length, 1);
    }
  });
}
