import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/link_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/ink_link.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

DrawingStroke stroke(String id, Offset at, {InkLink? link}) =>
    DrawingStroke(id: id, color: Colors.black, width: 3, points: [for (var i = 0; i < 6; i++) at + Offset(i * 6.0, i.isEven ? 0 : 10)], inkLink: link);

void main() {
  setUpAll(AppDatabase.initFfi);

  group('the link', () {
    test('every kind survives its text, and a text that is not a link is none', () {
      for (final l in [const InkLink.note('n1'), const InkLink.note('n1', page: 3), const InkLink.web('https://example.org/a?b=1'), const InkLink.page(4)]) {
        expect(InkLink.decode(l.encode()), l);
      }
      for (final bad in [null, '', 'x', '[]', '{"k":"z"}', '{"k":"n"}', '{"k":"p"}', '{"k":"u","u":""}']) {
        expect(InkLink.decode(bad), isNull, reason: '$bad');
      }
      expect(const InkLink.web('javascript:alert(1)').webAddress, isNull);
      expect(const InkLink.web('https://example.org').webAddress, isNotNull);
    });

    test('strokes with one link are marked together, and the link is found under the writing', () {
      const link = InkLink.note('n1');
      final a = stroke('a', const Offset(100, 100), link: link), b = stroke('b', const Offset(135, 100), link: link);
      final far = stroke('c', const Offset(100, 400), link: link), plain = stroke('d', const Offset(300, 100));
      final rects = inkLinkRects([a, b, far, plain]);
      expect(rects.length, 2);
      expect(inkLinkAt([a, b, far, plain], const Offset(130, 105)), link);
      expect(inkLinkAt([a, b, far, plain], const Offset(310, 105)), isNull);
    });

    test('a copy of linked ink is linked, and setting the link changes the stamp', () {
      final s = stroke('a', Offset.zero, link: const InkLink.page(1));
      expect(s.copyAt(const Offset(5, 5)).inkLink, const InkLink.page(1));
      final before = s.stamp;
      s.inkLink = null;
      expect(s.stamp, isNot(before));
    });
  });

  group('saving', () {
    test('the database keeps links, and ink without one stays without', () async {
      final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      final id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [stroke('a', Offset.zero, link: const InkLink.note('other', page: 2)), stroke('b', const Offset(0, 50)), stroke('c', const Offset(0, 90), link: const InkLink.web('https://example.org'))];
      await repo.saveNote(note);
      final back = (await repo.loadNote(id))!.strokes[0]!;
      expect(back.map((s) => s.inkLink), [const InkLink.note('other', page: 2), null, const InkLink.web('https://example.org')]);
      final again = (await repo.loadNote(id))!;
      again.strokes[0]!.first.inkLink = null;
      await repo.saveNote(again);
      expect((await repo.loadNote(id))!.strokes[0]!.first.inkLink, isNull);
    });

    test('the note file keeps links; a file from before them opens without any', () {
      final n = NoteData(id: 'n1', title: 'T');
      n.strokes[0] = [stroke('a', Offset.zero, link: const InkLink.page(2)), stroke('b', const Offset(0, 50))];
      final bytes = encodeNoteFile(NoteFileParts(n));
      final back = decodeNoteFile(bytes).note;
      expect(back.strokes[0]!.map((s) => s.inkLink), [const InkLink.page(2), null]);

      // a note without any link writes no `inkLinks` at all: what older versions of the app write and read is unchanged
      final plain = NoteData(id: 'n2', title: 'T');
      plain.strokes[0] = [stroke('a', Offset.zero)];
      final entries = noteFileEntries(NoteFileParts(plain));
      expect(entries.any((e) => utf8.decode(e.$2, allowMalformed: true).contains('inkLinks')), isFalse);
      expect(decodeNoteFileEntries(entries).note.strokes[0]!.single.inkLink, isNull);
    });

    test('a link travels to the other editors of a live session', () {
      final a = Replica('a'), b = Replica('b');
      final na = NoteData(id: 'n'), nb = NoteData(id: 'n');
      na.strokes[0] = [stroke('a', Offset.zero, link: const InkLink.note('x', page: 1))];
      for (final op in a.localChanges(na)) {
        b.apply(nb, op, makeBox: (i) => TextBoxWidgetModel(id: i, position: Offset.zero), saveImage: (i, bytes, e) => '', onNoteField: (f, d) => Replica.applyNoteField(nb, f, d));
      }
      expect(nb.strokes[0]!.single.inkLink, const InkLink.note('x', page: 1));
      // and taken off again
      na.strokes[0]!.single.inkLink = null;
      for (final op in a.localChanges(na)) {
        b.apply(nb, op, makeBox: (i) => TextBoxWidgetModel(id: i, position: Offset.zero), saveImage: (i, bytes, e) => '', onNoteField: (f, d) => Replica.applyNoteField(nb, f, d));
      }
      expect(nb.strokes[0]!.single.inkLink, isNull);
    });
  });

  test('a note that ink links to lists that ink among its backlinks, once for each page', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    final repo = NoteRepository(db);
    final target = await repo.createNote(title: 'Algebra');
    final other = await repo.createNote(title: 'Lecture');
    final unrelated = await repo.createNote(title: 'Diary');
    final lecture = (await repo.loadNote(other))!;
    lecture.strokes[1] = [stroke('a', Offset.zero, link: InkLink.note(target)), stroke('b', const Offset(80, 0), link: InkLink.note(target, page: 2))];
    lecture.strokes[0] = [stroke('c', Offset.zero, link: InkLink.note(unrelated)), stroke('d', const Offset(0, 80), link: const InkLink.web('https://example.org'))];
    await repo.saveNote(lecture);
    final found = await LinkRepository(db).linksTo(target);
    expect(found.map((l) => (l.noteId, l.page, l.linked)), [(other, 1, true)]);
    expect(found.single.title, 'Lecture');
    expect((await LinkRepository(db).linksTo(unrelated)).map((l) => (l.noteId, l.page)), [(other, 0)]);
    expect(await LinkRepository(db).linksTo(other), isEmpty);
    await db.close();
  });
}
