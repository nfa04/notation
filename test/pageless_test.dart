import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/block_editor/block_editor.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/document_sheet.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('pageless paper is as wide as the window and follows it', (tester) async {
    tester.view.physicalSize = const Size(1800, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
    late Directory dir;
    await tester.runAsync(() async {
      dir = Directory.systemTemp.createTempSync('pageless_');
      repo = NoteRepository(await AppDatabase.open(path: '${dir.path}/n.db'));
      id = await repo.createNote(title: 'Pageless');
    });
    addTearDown(() => deleteTreeSync(dir));
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    Future<void> settle() async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump(const Duration(milliseconds: 300));
    }

    await settle();
    await tester.tap(find.text('Document'));
    await settle();
    double sheetWidth() => tester.getSize(find.byType(DocumentSheet)).width;
    expect(sheetWidth(), closeTo(800, 1));

    await tester.tap(find.byTooltip('Page size'));
    await settle();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Pageless').last, warnIfMissed: false);
    await settle();
    expect(sheetWidth(), greaterThan(1500), reason: 'the paper takes the width of the window');
    expect(sheetWidth(), lessThanOrEqualTo(1800));

    // a long text makes one long page, not sheets: the page is as tall as the text
    final c = tester.widget<BlockEditor>(find.byType(BlockEditor)).controller;
    c.value = TextEditingValue(text: List.generate(120, (i) => 'Line $i of a text that is long enough to need the room.\n').join());
    for (var i = 0; i < 4; i++) {
      await settle(); // (the height is told after a frame, and more lines are measured as they come)
    }
    expect(tester.getSize(find.byType(DocumentSheet)).height, greaterThan(2500));
    expect(find.byKey(const ValueKey('document-sheet-1')), findsNothing);

    tester.view.physicalSize = const Size(1200, 1100);
    await settle();
    expect(sheetWidth(), lessThan(1250));
    expect(sheetWidth(), greaterThan(900));
  });
}
