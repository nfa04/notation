// A note given away as a file carries no history unless that was chosen, and one that does brings it along, checked.
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/screens/note_file_actions.dart';

import 'support/history_fixture.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Bench from, to;
  setUp(() async {
    from = await Bench.open();
    to = await Bench.open();
  });
  tearDown(() async {
    await from.close();
    await to.close();
  });

  NoteFileService files(Bench b) => NoteFileService(b.notes, supportDirectory: () async => Directory(b.support))..history = b.history;

  test('without history a file holds only the note; with it, every version arrives', () async {
    final id = await from.notes.createNote(title: 'Plan');
    final first = await from.commit(id, (n) => n.strokes = {0: [line('secret', 10)]});
    await from.history.addTag(first, 'draft');
    await from.commit(id, (n) => n.strokes = {0: [line('a', 40)]});

    final flat = (await files(from).exportBytes(id))!;
    expect(ZipDecoder().decodeBytes(flat).files.where((f) => f.name.startsWith('history/')), isEmpty);
    final plain = await files(to).importBytes(flat);
    expect(await to.history.list(plain.noteId), isEmpty);

    final whole = (await files(from).exportBytes(id, withHistory: true))!;
    final got = await files(to).importBytes(whole);
    expect(got.warnings, isEmpty);
    expect({for (final v in await to.history.list(got.noteId)) v.commit}, {for (final v in await from.history.list(id)) v.commit});
    expect((await to.history.tags(got.noteId)).values.single, ['draft']);
    expect((await to.load(got.noteId)).strokes[0]!.single.id, 'a');
    await to.checkGraph(got.noteId);
  });

  test('a shared copy without history leaves out what was read from erased writing and made from earlier text', () async {
    final id = await from.notes.createNote(title: 'Notes');
    await from.commit(id, (n) => n.strokes = {0: [line('kept', 10)]});
    await from.notes.text.saveInkText(id, [InkText(key: 'gone', page: 0, text: 'erasedword', bounds: Rect.zero)], {'gone'});
    for (final (key, model, hash) in [('old', 'qwen', 1), ('mine', NoteAiRow.handModel, 1)]) {
      await from.notes.ai.put(NoteAiRow(noteId: id, kind: 'summary', key: key, content: key, sourceHash: hash, model: model, createdAt: DateTime(2026)));
    }
    final shared = decodeNoteFile((await files(from).exportBytes(id, shared: true))!);
    expect(shared.ink.texts, isEmpty);
    expect(shared.ai.map((r) => r.key), ['mine']);
    // what goes to the person's own devices and backups is all of it
    final own = decodeNoteFile((await files(from).exportBytes(id))!);
    expect(own.ink.texts, hasLength(1));
    expect(own.ai, hasLength(2));
  });

  test('a locked note has no history to put in a file', () async {
    final id = await from.notes.createNote(title: 'Secret');
    await from.commit(id, (n) => n.strokes = {0: [line('a', 10)]});
    await from.db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [id]);
    from.notes.locks.unlocked.add(id);
    final bytes = (await files(from).exportBytes(id, withHistory: true))!;
    expect(ZipDecoder().decodeBytes(bytes).files.where((f) => f.name.startsWith('history/')), isEmpty);
  });

  testWidgets('the question offers leaving the history out first', (tester) async {
    bool? answer;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => TextButton(onPressed: () async => answer = await askAboutHistory(context), child: const Text('go')))));
    for (final (key, expected) in [('share-without-history', false), ('share-with-history', true)]) {
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
      expect(answer, expected);
    }
  });
}
