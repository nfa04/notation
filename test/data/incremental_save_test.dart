import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

/// A save writes only the text box, picture and highlight rows that differ from what is stored.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Database db;
  late NoteRepository notes;
  late String id;

  TextBoxWidgetModel box(String boxId, [String? text]) => TextBoxWidgetModel(id: boxId, position: const Offset(10, 20), initialText: text ?? 'text of $boxId');
  ImageItem image(String imageId) => ImageItem(id: imageId, path: '/tmp/$imageId.png', position: const Offset(1, 2), size: const Size(30, 40));
  PdfHighlight mark(String markId) => PdfHighlight(id: markId, rect: const Rect.fromLTWH(10, 10, 50, 12), color: Colors.yellow);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('incremental_save_');
    db = await AppDatabase.open(path: '${root.path}/notes.db');
    notes = NoteRepository(db);
    id = await notes.createNote(title: 'Rows');
    final n = (await notes.loadNote(id))!;
    n.textBoxes[0] = [box('a'), box('b'), box('c')];
    n.images[0] = [image('i1'), image('i2')];
    n.highlights[0] = [mark('h1'), mark('h2'), mark('h3')];
    await notes.saveNote(n);
    // every write to a row of these tables is noted from here on
    await db.execute('CREATE TABLE written (what TEXT)');
    for (final (table, key) in const [('text_boxes', 'id'), ('images', 'id'), ('highlights', 'uid')]) {
      for (final (op, row) in const [('INSERT', 'NEW'), ('UPDATE', 'NEW'), ('DELETE', 'OLD')]) {
        await db.execute("CREATE TRIGGER written_${table}_$op AFTER $op ON $table BEGIN INSERT INTO written VALUES('$op ' || $row.$key); END");
      }
    }
  });

  tearDown(() async {
    await db.close();
    await deleteTree(root);
  });

  Future<List<String>> written() async => [for (final r in await db.query('written')) r['what'] as String]..sort();

  Future<List<int>> rowIds(String table) async => [for (final r in await db.rawQuery('SELECT rowid AS r FROM $table ORDER BY rowid')) r['r'] as int];

  Future<NoteData> save(void Function(NoteData n) change) async {
    final n = (await notes.loadNote(id))!;
    change(n);
    await notes.saveNote(n);
    return (await notes.loadNote(id))!;
  }

  test('a new stroke leaves the boxes, pictures and highlights untouched', () async {
    final before = [await rowIds('text_boxes'), await rowIds('images'), await rowIds('highlights')];
    await save((n) => n.strokes[0] = [DrawingStroke(color: Colors.black, width: 2, points: [const Offset(1, 1), const Offset(9, 9)])]);
    expect(await written(), isEmpty);
    expect([await rowIds('text_boxes'), await rowIds('images'), await rowIds('highlights')], before);
  });

  test('an edit writes that row only', () async {
    final n = await save((n) {
      n.textBoxes[0]![1] = box('b', 'changed');
      n.images[0]![0].position = const Offset(5, 6);
    });
    expect(await written(), ['UPDATE b', 'UPDATE i1']);
    expect(n.textBoxes[0]!.map((b) => b.text), ['text of a', 'changed', 'text of c']);
    expect(n.images[0]!.first.position, const Offset(5, 6));
  });

  test('added and removed elements are the only rows written, apart from those whose place changed', () async {
    final n = await save((n) {
      n.textBoxes[0]!.add(box('d'));
      n.images[0]!.removeLast();
      n.highlights[0]!.add(mark('h4'));
      n.highlights[0]!.removeWhere((h) => h.id == 'h2');
    });
    expect(await written(), ['DELETE h2', 'DELETE i2', 'INSERT d', 'INSERT h4']);
    expect(n.textBoxes[0]!.map((b) => b.id), ['a', 'b', 'c', 'd']);
    expect(n.highlights[0]!.map((h) => h.id), ['h1', 'h3', 'h4']);
  });

  test('a changed order is kept, for highlights too', () async {
    final n = await save((n) {
      n.textBoxes[0] = n.textBoxes[0]!.reversed.toList();
      n.highlights[0] = n.highlights[0]!.reversed.toList();
    });
    expect(n.textBoxes[0]!.map((b) => b.id), ['c', 'b', 'a']);
    expect(n.highlights[0]!.map((h) => h.id), ['h3', 'h2', 'h1']);
    expect(n.images[0]!.map((i) => i.id), ['i1', 'i2']);
    expect((await written()).where((w) => w.contains(' i')), isEmpty);
  });

  test('a box that moves to another page keeps its row', () async {
    final before = await rowIds('text_boxes');
    final n = await save((n) => n.textBoxes[1] = [n.textBoxes[0]!.removeLast()]);
    expect(n.textBoxes[1]!.single.id, 'c');
    expect(await rowIds('text_boxes'), before);
    expect(await written(), ['UPDATE c']);
  });

  test('rows another writer changed between load and save are written back as the note holds them', () async {
    final n = (await notes.loadNote(id))!;
    await db.update('text_boxes', {'text': 'by someone else'}, where: 'note_id = ? AND id = ?', whereArgs: [id, 'a']);
    await db.delete('images', where: 'note_id = ? AND id = ?', whereArgs: [id, 'i2']);
    await db.insert('highlights', {'uid': 'theirs', 'note_id': id, 'page_index': 0, 'left': 0, 'top': 0, 'right': 1, 'bottom': 1, 'color': 0});
    await db.delete('written');
    await notes.saveNote(n);
    final after = (await notes.loadNote(id))!;
    expect(after.textBoxes[0]!.map((b) => b.text), ['text of a', 'text of b', 'text of c']);
    expect(after.images[0]!.map((i) => i.id), ['i1', 'i2']);
    expect(after.highlights[0]!.map((h) => h.id), ['h1', 'h2', 'h3']);
    expect(await written(), ['DELETE theirs', 'INSERT i2', 'UPDATE a']);
  });
}
