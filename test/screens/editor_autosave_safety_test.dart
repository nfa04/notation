import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/file_gc.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/extensions/extension_host.dart' show ExtensionError;
import 'package:notes/mcp/agent_editable.dart';
import 'package:notes/models/editor_handles.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/widgets/save_state_label.dart' show NoteSaveState;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

class _SafetyRepository extends NoteRepository {
  _SafetyRepository(super.db);

  bool failNoteTimesAfterLoad = false;
  bool throwOnSave = false;
  Completer<void>? onEnterLoad;
  Completer<void>? loadGate;
  String? overrideLoadedTitle;
  int noteTimesCalls = 0;
  final List<int?> recordedExpectedUpdatedAt = [];

  @override
  Future<({DateTime created, DateTime edited})?> noteTimes(String id) async {
    noteTimesCalls++;
    if (failNoteTimesAfterLoad && noteTimesCalls > 1) {
      throw StateError('noteTimes boom');
    }
    return super.noteTimes(id);
  }

  @override
  Future<NoteData?> loadNote(String id) async {
    final enter = onEnterLoad;
    if (enter != null && !enter.isCompleted) {
      enter.complete();
    }
    final gate = loadGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    final note = await super.loadNote(id);
    if (note != null && overrideLoadedTitle != null) {
      note.title = overrideLoadedTitle!;
    }
    return note;
  }

  @override
  Future<void> saveNote(NoteData n, {int? expectedUpdatedAt, void Function()? onConflict}) async {
    recordedExpectedUpdatedAt.add(expectedUpdatedAt);
    if (throwOnSave) throw StateError('save boom');
    return super.saveNote(n, expectedUpdatedAt: expectedUpdatedAt, onConflict: onConflict);
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Database db;
  late _SafetyRepository repo;
  late CardRepository cards;
  late String noteId;

  Future<void> openEditor(WidgetTester tester, {bool withCards = false}) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('editor_autosave_safety_');
      db = await AppDatabase.open(path: '${root.path}/notes.db');
      repo = _SafetyRepository(db);
      cards = CardRepository(db);
      noteId = await repo.createNote(title: 'Initial');
    });

    await tester.pumpWidget(MaterialApp(
      home: FixedPageNoteEditor(
        key: ValueKey(noteId),
        noteId: noteId,
        repository: repo,
        cards: withCards ? cards : null,
      ),
    ));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
  }

  tearDown(() async {
    FileGc.activePaths = null;
    if (repo.loadGate != null && !repo.loadGate!.isCompleted) {
      repo.loadGate!.complete();
    }
    if (db.isOpen) await db.close();
    if (root.existsSync()) await deleteTree(root);
  });

  testWidgets('(a) post-save error in noteTimes leaves _writing == 0 and save state saved', (tester) async {
    await openEditor(tester);
    final state = tester.state(find.byType(FixedPageNoteEditor)) as dynamic;

    repo.failNoteTimesAfterLoad = true;
    await tester.enterText(find.byType(TextField).first, 'Committed Title');
    await tester.runAsync(() => (state.debugSaveNow() as Future<void>).timeout(const Duration(seconds: 5)));
    await tester.pump();

    expect(state.debugWriting, 0);
    expect(state.debugSaveState, NoteSaveState.saved);
    expect(find.textContaining('could not be saved'), findsNothing);
    final stored = await tester.runAsync(() => repo.loadNote(noteId).timeout(const Duration(seconds: 5)));
    expect(stored?.title, 'Committed Title');
  });

  testWidgets('(b) _load(reload: true) aborts when user edits during async reload', (tester) async {
    await openEditor(tester);
    final state = tester.state(find.byType(FixedPageNoteEditor)) as dynamic;
    final beforeSig = state.debugSignature() as int;

    // Create Completers and start reload inside runAsync so their completion
    // microtasks run in the real async zone instead of FakeAsync.
    late Completer<void> enteredLoad;
    late Completer<void> gate;
    repo.overrideLoadedTitle = 'Remote Copy';

    late Future<bool> reloadFuture;
    await tester.runAsync(() async {
      enteredLoad = Completer<void>();
      gate = Completer<void>();
      repo.onEnterLoad = enteredLoad;
      repo.loadGate = gate;
      reloadFuture = state.debugReload(expectedSignature: beforeSig) as Future<bool>;
      await enteredLoad.future.timeout(const Duration(seconds: 5));
    });

    await tester.enterText(find.byType(TextField).first, 'Local Edit');
    await tester.pump();

    final reloaded = await tester.runAsync(() {
      gate.complete();
      return reloadFuture.timeout(const Duration(seconds: 5));
    });
    await tester.pump();

    expect(reloaded, isFalse);
    final titleField = tester.widget<TextField>(find.byType(TextField).first);
    expect(titleField.controller?.text, 'Local Edit');

    // Flush the pending save and unmount inside runAsync so dispose()'s save
    // transaction does not hold the sqflite lock in FakeAsync during tearDown.
    await tester.runAsync(() => (state.debugSaveNow() as Future<void>).timeout(const Duration(seconds: 5)));
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
  });

  testWidgets('(c) dispose() does not delete a PDF shared by another note', (tester) async {
    await openEditor(tester);
    final state = tester.state(find.byType(FixedPageNoteEditor)) as dynamic;

    final pdfDir = Directory('${root.path}/pdfs')..createSync(recursive: true);
    final sharedPdf = File('${pdfDir.path}/shared.pdf')..writeAsBytesSync([1, 2, 3]);
    final orphanPdf = File('${pdfDir.path}/orphan.pdf')..writeAsBytesSync([4, 5, 6]);

    await tester.runAsync(() async {
      final otherId = await repo.createNote(title: 'Other');
      await db.update(
        'notes',
        {'pdf_path': sharedPdf.path, 'pdf_name': 'shared.pdf'},
        where: 'id = ?',
        whereArgs: [otherId],
      );
    });

    (state.debugPdfShaped as Set<String>).addAll([sharedPdf.path, orphanPdf.path]);
    await tester.enterText(find.byType(TextField).first, 'Trigger Save');
    await tester.runAsync(() => (state.debugSaveNow() as Future<void>).timeout(const Duration(seconds: 5)));

    // Dispose the editor, flush both fake-async microtasks and real-async DB/file work.
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (orphanPdf.existsSync() && DateTime.now().isBefore(deadline)) {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    }

    expect(sharedPdf.existsSync(), isTrue);
    expect(orphanPdf.existsSync(), isFalse);
  });

  testWidgets('(d) activeFilePaths() includes undo images and edited PDFs and FileGc spares them', (tester) async {
    await openEditor(tester);
    final state = tester.state(find.byType(FixedPageNoteEditor));
    final dyn = state as dynamic;
    final reporter = state as ActiveFileReporter;

    final imagesDir = Directory('${root.path}/images')..createSync(recursive: true);
    final pdfsDir = Directory('${root.path}/pdfs')..createSync(recursive: true);

    final undoImg = File('${imagesDir.path}/undo_img.png')..writeAsBytesSync([1, 2, 3]);
    final orphanImg = File('${imagesDir.path}/orphan_img.png')..writeAsBytesSync([4, 5, 6]);
    final oldEditedPdf = File('${pdfsDir.path}/edited_old.pdf')..writeAsBytesSync([7, 8]);
    final newEditedPdf = File('${pdfsDir.path}/edited_new.pdf')..writeAsBytesSync([9, 10]);
    final shapedPdf = File('${pdfsDir.path}/shaped.pdf')..writeAsBytesSync([11, 12]);

    dyn.debugRecordImagePath(undoImg.path);
    (dyn.debugPdfEditUndo as List<(String, String?, String)>).add((oldEditedPdf.path, 'sha-old', newEditedPdf.path));
    (dyn.debugPdfShaped as Set<String>).add(shapedPdf.path);

    final active = reporter.activeFilePaths();
    expect(active, containsAll([undoImg.path, oldEditedPdf.path, newEditedPdf.path, shapedPdf.path]));

    FileGc.activePaths = reporter.activeFilePaths;
    final res = await tester.runAsync(() => FileGc.run(
          db,
          root,
          now: DateTime.now().add(const Duration(hours: 2)),
          web: false,
        ).timeout(const Duration(seconds: 5)));
    expect(res?.skipped, isNull);
    expect(res?.deleted, 1);
    expect(orphanImg.existsSync(), isFalse);
    expect(undoImg.existsSync(), isTrue);
    expect(oldEditedPdf.existsSync(), isTrue);
    expect(newEditedPdf.existsSync(), isTrue);
    expect(shapedPdf.existsSync(), isTrue);
  });

  testWidgets('(e) addCards validates front/back and _inkLooks undo handles missing entry safely', (tester) async {
    await openEditor(tester, withCards: true);
    final state = tester.state(find.byType(FixedPageNoteEditor));
    final agent = (state as AgentEditable).agentApi;
    final dyn = state as dynamic;

    await expectLater(
      agent.addCards([{'front': 'Missing back'}]),
      throwsA(isA<ExtensionError>()),
    );
    await expectLater(
      agent.addCards([{'back': 'Missing front'}]),
      throwsA(isA<ExtensionError>()),
    );
    final added = await tester.runAsync(() => agent.addCards([{'front': 'Q', 'back': 'A'}]).timeout(const Duration(seconds: 5)));
    expect(added, 1);

    // _inkLooks null safety when an entry is removed before undo runs.
    final look = InkLook(ids: ['s1'], print: 'p1', text: 'hello', at: 100);
    dyn.debugSetLooks({look.id: look});
    (dyn.debugInkLooks as Map<String, InkLook>).remove(look.id);
    expect(() => dyn.debugUndo(), returnsNormally);

    // Let the async _loadUsedIn query triggered by cards.changes finish and
    // unmount the editor before tearDown closes db so no sqflite timer remains.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
  });

  testWidgets('(f) normal saves pass expectedUpdatedAt matching _dbStamp and advance it', (tester) async {
    await openEditor(tester);
    final state = tester.state(find.byType(FixedPageNoteEditor)) as dynamic;
    final initialStamp = (state.debugDbStamp as DateTime).millisecondsSinceEpoch;

    repo.recordedExpectedUpdatedAt.clear();
    await tester.enterText(find.byType(TextField).first, 'First Edit');
    await tester.runAsync(() => (state.debugSaveNow() as Future<void>).timeout(const Duration(seconds: 5)));
    await tester.pump();

    expect(repo.recordedExpectedUpdatedAt, [initialStamp]);
    final afterFirst = (state.debugDbStamp as DateTime).millisecondsSinceEpoch;
    final dbAfterFirst = (await tester.runAsync(() => repo.noteTimes(noteId)))!.edited.millisecondsSinceEpoch;
    expect(afterFirst, dbAfterFirst);

    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    await tester.enterText(find.byType(TextField).first, 'Second Edit');
    await tester.runAsync(() => (state.debugSaveNow() as Future<void>).timeout(const Duration(seconds: 5)));
    await tester.pump();

    expect(repo.recordedExpectedUpdatedAt, [initialStamp, afterFirst]);
    final dbAfterSecond = (await tester.runAsync(() => repo.noteTimes(noteId)))!.edited.millisecondsSinceEpoch;
    expect((state.debugDbStamp as DateTime).millisecondsSinceEpoch, dbAfterSecond);
    expect(await tester.runAsync(() => repo.listNotes()), hasLength(1));
  });

  testWidgets('(g) refreshing _dbStamp after auxiliary writes avoids spurious conflict copies', (tester) async {
    await openEditor(tester);
    final state = tester.state(find.byType(FixedPageNoteEditor)) as dynamic;

    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 15));
      await repo.setNoteThemeImage(noteId, '/tmp/banner.png');
      await (state.debugRefreshDbStamp() as Future<void>);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      await repo.keepAi(NoteAiRow(
        noteId: noteId,
        kind: 'saved',
        key: 'k1',
        content: 'Kept answer',
        createdAt: DateTime.now(),
      ));
      await (state.debugRefreshDbStamp() as Future<void>);
    });

    final expectedStamp = (state.debugDbStamp as DateTime).millisecondsSinceEpoch;
    repo.recordedExpectedUpdatedAt.clear();

    await tester.enterText(find.byType(TextField).first, 'After Aux Writes');
    await tester.runAsync(() => (state.debugSaveNow() as Future<void>).timeout(const Duration(seconds: 5)));
    await tester.pump();

    expect(repo.recordedExpectedUpdatedAt, [expectedStamp]);
    expect(await tester.runAsync(() => repo.listNotes()), hasLength(1));
    expect(find.textContaining('kept as a copy'), findsNothing);
    expect((await tester.runAsync(() => repo.loadNote(noteId)))!.title, 'After Aux Writes');
  });

  testWidgets('(h) concurrent external edit preserves conflict copy in same folder, saves local edits, and notifies user', (tester) async {
    await openEditor(tester);
    final state = tester.state(find.byType(FixedPageNoteEditor)) as dynamic;

    late String folderId;
    await tester.runAsync(() async {
      folderId = await repo.createFolder('Lectures');
      await repo.moveNote(noteId, folderId);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      final external = (await repo.loadNote(noteId))!;
      external.title = 'External Title';
      external.documentText = 'External body';
      await repo.saveNote(external);
    });

    await tester.enterText(find.byType(TextField).first, 'Local Title');
    await tester.runAsync(() => (state.debugSaveNow() as Future<void>).timeout(const Duration(seconds: 5)));
    await tester.pump();

    // Local edit won on the original note.
    final mainNote = await tester.runAsync(() => repo.loadNote(noteId));
    expect(mainNote?.title, 'Local Title');

    // External version was preserved as a conflict copy in the same folder.
    final allNotes = (await tester.runAsync(() => repo.listNotes()))!;
    expect(allNotes, hasLength(2));
    final copySummary = allNotes.singleWhere((n) => n.id != noteId);
    expect(copySummary.title, 'External Title (conflict copy)');
    expect(copySummary.folderId, folderId);
    final copyNote = await tester.runAsync(() => repo.loadNote(copySummary.id));
    expect(copyNote?.documentText, 'External body');

    // SnackBar notified the user.
    expect(find.text('This note was changed elsewhere; the other version was kept as a copy.'), findsOneWidget);
    expect(state.debugSaveState, NoteSaveState.saved);
  });

  testWidgets('(i) external hard deletion does not resurrect note and shows deletion SnackBar', (tester) async {
    await openEditor(tester);
    final state = tester.state(find.byType(FixedPageNoteEditor)) as dynamic;

    // First save succeeds so lastSavedUpdatedAt is populated before deletion.
    await tester.enterText(find.byType(TextField).first, 'Saved Once');
    await tester.runAsync(() => (state.debugSaveNow() as Future<void>).timeout(const Duration(seconds: 5)));
    await tester.pump();

    // Delete the note row externally.
    await tester.runAsync(() => db.delete('notes', where: 'id = ?', whereArgs: [noteId]).timeout(const Duration(seconds: 5)));

    await tester.enterText(find.byType(TextField).first, 'After Delete');
    await tester.runAsync(() => (state.debugSaveNow() as Future<void>).timeout(const Duration(seconds: 5)));
    await tester.pump();

    expect(await tester.runAsync(() => repo.loadNote(noteId).timeout(const Duration(seconds: 5))), isNull);
    expect(state.debugSaveState, NoteSaveState.failed);
    expect(find.text('This note was deleted elsewhere.'), findsOneWidget);

    // Unmount and drain dispose()'s save attempt in runAsync so tearDown's
    // db.close() cannot deadlock against a FakeAsync sqflite transaction.
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
  });
}
