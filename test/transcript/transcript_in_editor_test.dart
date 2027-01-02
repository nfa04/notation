import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/shortcuts/shortcut_action.dart';
import 'package:notes/shortcuts/shortcut_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _srt = '1\n00:00:01,000 --> 00:00:03,000\nHello everyone\n\n2\n00:01:10,000 --> 00:01:12,000\nA minute later\n';

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late String id;

  Future<void> open(WidgetTester tester, {bool locked = false, ShortcutService? shortcuts}) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    NoteLockService? locks;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote(title: 'Lecture');
      final n = (await repo.loadNote(id))!;
      n.documentText = 'My own words';
      await repo.saveNote(n);
      if (locked) {
        // a note that is locked and has been opened: the editor knows the mode
        await repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [id]);
        repo.locks.unlocked.add(id);
        final dir = await Directory.systemTemp.createTemp('transcript_lock');
        addTearDown(() => dir.delete(recursive: true));
        locks = NoteLockService(repo, NoteFileService(repo, supportDirectory: () async => dir), iterations: 1000);
      }
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, locks: locks, shortcuts: shortcuts)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
  }

  testWidgets('a transcript is added to the note from inside the editor, as one step that can be taken back', (tester) async {
    await open(tester);
    expect(find.byKey(const ValueKey('add-transcript')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('add-transcript')));
    await tester.pumpAndSettle();
    expect(find.text('Add a transcript to this note'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('transcript-title')), 'Lecture 3');
    await tester.enterText(find.byKey(const ValueKey('transcript-source')), 'https://youtu.be/dQw4w9WgXcQ');
    await tester.enterText(find.byKey(const ValueKey('transcript-captions')), _srt);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('transcript-create')));
    await tester.pumpAndSettle();
    expect(find.text('Add a transcript to this note'), findsNothing); // the dialog closed, the note stays open

    // it went into the written document of the open note (not behind the editor's back), and the editor saves it
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    var note = (await tester.runAsync<NoteData?>(() => repo.loadNote(id)))!;
    expect(note.documentText, startsWith('My own words'));
    expect(note.documentText, contains('## Lecture 3'));
    expect(note.documentText, contains('[0:01](https://youtu.be/dQw4w9WgXcQ?t=1) Hello everyone'));

    await tester.tap(find.byKey(const ValueKey('undo-any')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    note = (await tester.runAsync<NoteData?>(() => repo.loadNote(id)))!;
    expect(note.documentText.trim(), 'My own words');
  });

  testWidgets('a locked note does not offer it, and the command palette command does nothing there', (tester) async {
    final shortcuts = ShortcutService.inMemory(mac: false);
    await open(tester, locked: true, shortcuts: shortcuts);
    expect(find.byKey(const ValueKey('add-transcript')), findsNothing);
    expect(shortcuts.perform('note.transcript'), isFalse);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('transcript-captions')), findsNothing);
  });

  testWidgets('the command palette lists "Add a transcript..." and it opens the dialog in the open note', (tester) async {
    expect(shortcutActions(mac: false).any((a) => a.id == 'note.transcript' && a.label == 'Add a transcript...'), isTrue);
    final shortcuts = ShortcutService.inMemory(mac: false);
    await open(tester, shortcuts: shortcuts);
    expect(shortcuts.perform('note.transcript'), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('transcript-captions')), findsOneWidget);
  });
}
