import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/note_agent.dart';
import 'package:notes/ai/scoped_api.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/editor/text_box_editing.dart';
import 'package:notes/extensions/command_api.dart';
import 'package:notes/extensions/extension_host.dart';
import 'package:notes/extensions/extension_manifest.dart';
import 'package:notes/history/note_history.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// The assistant writes into a note that is not open: with a version kept, never into the open or a locked one, and only after asking.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Database db;
  late NoteRepository notes;
  late NoteHistory history;
  late CommandApi api;
  late String open, other;
  AgentTool tool(String name) => agentTools.firstWhere((t) => t.name == name);

  setUp(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    notes = NoteRepository(db);
    final dir = await Directory.systemTemp.createTemp('other_note');
    addTearDown(() => dir.delete(recursive: true));
    history = NoteHistory(db, notes, supportDirectory: () async => dir);
    open = await notes.createNote(title: 'Open');
    other = await notes.createNote(title: 'Exercises');
    final note = (await notes.loadNote(other))!;
    note.textBoxes[0] = [TextBoxWidgetModel(id: 'b', position: const Offset(60, 60), initialText: '- Exercise 4: draw a cell')];
    await notes.saveNote(note);
    api = CommandApi(notes, isOpen: (id) => id == open, noteId: open, history: history);
  });
  tearDown(() => db.close());

  Future<String> text(String id) async => (await notes.loadNote(id))!.textBoxes[0]!.map((b) => b.controller.text).join('|');

  test('text is added and replaced in the other note, which keeps a version of how it was', () async {
    final said = await tool('notes.addText').run(api, {'id': other, 'text': '- Exercise 5: label it', 'after': 'Exercise 4'});
    expect(said, startsWith('In the note "Exercises".'));
    expect(await text(other), '- Exercise 4: draw a cell\n- Exercise 5: label it');
    await tool('notes.addText').run(api, {'id': other, 'text': '- Exercise 6'});
    await tool('notes.replaceText').run(api, {'id': other, 'find': 'label it', 'replacement': 'label all of it'});
    expect(await text(other), '- Exercise 4: draw a cell\n- Exercise 5: label all of it\n- Exercise 6');
    expect(await history.list(other), isNotEmpty);
  });

  test('not into the open note, one that is not there or is no source of the conversation; a line that is not there changes nothing', () async {
    await expectLater(tool('notes.addText').run(api, {'id': open, 'text': 'x'}), throwsA(isA<ToldError>().having((e) => e.forModel, 'forModel', contains('note.insertText'))));
    await expectLater(tool('notes.addText').run(api, {'id': 'nowhere', 'text': 'x'}), throwsA(isA<ExtensionError>()));
    await expectLater(tool('notes.addText').run(ScopedNotesApi(api, {open}), {'id': other, 'text': 'x'}), throwsA(isA<ExtensionError>()));
    await expectLater(tool('notes.replaceText').run(api, {'id': other, 'find': 'Exercise 9', 'replacement': 'x'}), throwsA(isA<ExtensionError>()));
    expect(await text(other), '- Exercise 4: draw a cell');
  });

  test('each asks first', () {
    for (final name in ['notes.addText', 'notes.replaceText']) {
      expect((tool(name).permission, tool(name).onlyReads, tool(name).changesNote), (ExtensionPermission.notesManage, false, false));
    }
  });

  test('a star is not taken off a note that has none', () async {
    await notes.setFavorite(other, true);
    await expectLater(tool('notes.favorite').run(api, {'id': open, 'on': false}), throwsA(isA<ToldError>().having((e) => e.forModel, 'forModel', contains('"Exercises" (id $other)'))));
    await tool('notes.favorite').run(api, {'id': other, 'on': false});
    expect((await notes.listNotes()).any((n) => n.favorite), isFalse);
  });
}
