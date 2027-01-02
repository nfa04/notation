import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/ink/glm_adapter_trainer.dart' show GlmTrainingPair;
import 'package:notes/ink/ink_training.dart';
import 'package:notation_content/models/authorship.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/models/stroke_cut.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

DrawingStroke line(String id, {bool synthetic = false, String? author}) => DrawingStroke(
      id: id,
      color: const Color(0xFF000000),
      width: 2,
      points: [for (var i = 0; i < 20; i++) Offset(10.0 + i * 5, 10 + (i.isEven ? 0 : 3))],
      author: author,
      synthetic: synthetic,
    );

void main() {
  setUpAll(AppDatabase.initFfi);

  test('the note file keeps the flag; a note with none writes no key, and the old mark is still read', () {
    final n = NoteData(id: 'n1', title: 'T');
    n.strokes[0] = [line('a', synthetic: true, author: 'Ana'), line('b', author: 'Ana'), line('c', author: Author.markSynthetic('Ana'))];
    final back = decodeNoteFile(encodeNoteFile(NoteFileParts(n))).note.strokes[0]!;
    expect(back.map((s) => s.synthetic), [true, false, true]);
    expect(back.map((s) => s.author), ['Ana', 'Ana', 'Ana']);

    final plain = NoteData(id: 'n2', title: 'T')..strokes[0] = [line('a')];
    final entries = noteFileEntries(NoteFileParts(plain));
    expect(entries.any((e) => String.fromCharCodes(e.$2).contains('"synthetic"')), isFalse);
    expect(decodeNoteFileEntries(entries).note.strokes[0]!.single.synthetic, isFalse);
  });

  test('the database keeps the flag, and a flag cleared stays cleared', () async {
    final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    final id = await repo.createNote();
    final note = (await repo.loadNote(id))!;
    note.strokes[0] = [line('a', synthetic: true), line('b'), line('c', author: Author.markSynthetic('Ana'))];
    await repo.saveNote(note);
    final back = (await repo.loadNote(id))!;
    expect(back.strokes[0]!.map((s) => s.synthetic), [true, false, true]);
    back.strokes[0]!.first.synthetic = false;
    await repo.saveNote(back);
    expect((await repo.loadNote(id))!.strokes[0]!.map((s) => s.synthetic), [false, false, true]);
  });

  test('the flag travels to the other editors of a live session, and is taken off again', () {
    final a = Replica('a'), b = Replica('b');
    final na = NoteData(id: 'n'), nb = NoteData(id: 'n');
    na.strokes[0] = [line('a', synthetic: true), line('b')];
    void send() {
      for (final op in a.localChanges(na)) {
        b.apply(nb, op, makeBox: (i) => TextBoxWidgetModel(id: i, position: Offset.zero), saveImage: (i, bytes, e) => '', onNoteField: (f, d) => Replica.applyNoteField(nb, f, d));
      }
    }

    send();
    expect(nb.strokes[0]!.map((s) => s.synthetic), [true, false]);
    na.strokes[0]!.first.synthetic = false;
    send();
    expect(nb.strokes[0]!.first.synthetic, isFalse);
  });

  test('the pieces an eraser leaves, a copy and a moved copy of a synthetic line are synthetic; a written line stays written', () {
    final s = line('a', synthetic: true);
    final pieces = s.cutBy(const Offset(50, 11), 6)!;
    expect(pieces.length, 2);
    expect(pieces.every((p) => p.synthetic), isTrue);
    expect(s.copyAt(const Offset(30, 30)).synthetic, isTrue);
    final own = line('b');
    expect(own.cutBy(const Offset(50, 11), 6)!.any((p) => p.synthetic), isFalse);
    expect(own.copyAt(Offset.zero).synthetic, isFalse);
  });

  test('a line with the flag is no training line, however it was stored', () async {
    final repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    final id = await repo.createNote();
    final note = (await repo.loadNote(id))!;
    note.strokes[0] = [line('a', synthetic: true), line('b'), line('c', author: Author.markSynthetic('Ana'))];
    await repo.saveNote(note);
    for (final (sid, want) in [('a', true), ('b', false), ('c', true)]) {
      final pair = (key: 'k$sid', noteId: id, strokeIds: [sid], text: 'Hallo');
      final strokes = await strokesOfTrainingPair(repo.text, pair);
      expect(strokes.single.synthetic, want, reason: sid);
      final lines = inkTrainingLines(pair, strokes);
      expect(GlmTrainingPair(key: pair.key, strokes: lines.single.strokes, text: lines.single.text, synthetic: lines.single.strokes.any((x) => x.synthetic)).usable, !want, reason: sid);
    }
  });
}
