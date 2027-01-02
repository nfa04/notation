import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/margin/margin_used.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('a cited summary gives a "Used in" mark beside the writing it cites, and the mark opens it', (tester) async {
    late Directory dir;
    late Database db;
    late NoteRepository repo;
    late String id;
    final stroke = DrawingStroke(color: const Color(0xFF000000), width: 3, points: const [Offset(100, 100), Offset(200, 120)]);
    late List<UsedIn> used, after;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('used_in');
      db = await AppDatabase.open(path: '${dir.path}/notes.db');
      repo = NoteRepository(db);
      id = await repo.createNote(title: 'N');
      await repo.ai.put(NoteAiRow(noteId: id, kind: 'summary', content: 'A summary.', createdAt: DateTime(2026), cites: [CitedPlace(id, page: 0, anchor: stroke.id)]));
      used = await usedInOf(repo, id);
      await repo.ai.delete(id, 'summary');
      after = await usedInOf(repo, id);
    });
    addTearDown(() async {
      await tester.runAsync(() async {
        await db.close();
        await deleteTree(dir);
      });
    });
    expect(after, isEmpty);

    final opened = <UsedIn>[];
    final marks = UsedMarks(entries: () => used, blocks: () => const [], strokes: (p) => [stroke], pageCount: () => 1, open: opened.add).marks();
    expect(marks, hasLength(1));
    expect((marks.single.kind, marks.single.page, marks.single.bounds), ('used', 0, const Rect.fromLTRB(100, 100, 200, 120)));
    // (with the reader's block of that writing, the mark stands in its row)
    final inRow = UsedMarks(entries: () => used, blocks: () => [(key: 'b', page: 0, bounds: const Rect.fromLTRB(90, 90, 210, 130), ids: {stroke.id})], strokes: (p) => [stroke], pageCount: () => 1, open: opened.add).marks();
    expect(inRow.single.block, 'b');

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => marks.single.body!(context, () {})))));
    await tester.tap(find.byKey(const ValueKey('margin-used-0')));
    expect(opened.single.content, 'A summary.');
  });
}
