import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/editor/text_box_editing.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:notation_content/models/rich_text.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _RecordingRepository extends NoteRepository {
  final List<NoteData> recordedSaves = [];
  Completer<void>? gate;

  _RecordingRepository(super.db);

  @override
  Future<void> saveNote(NoteData n, {int? expectedUpdatedAt, void Function()? onConflict}) async {
    recordedSaves.add(n);
    if (gate != null) await gate!.future;
    // Iterate every collection to verify no ConcurrentModificationError occurs.
    for (final e in n.strokes.entries) {
      for (final _ in e.value) {}
    }
    for (final e in n.textBoxes.entries) {
      for (final b in e.value) {
        b.text;
        for (final _ in b.attributes) {}
      }
    }
    for (final e in n.highlights.entries) {
      for (final _ in e.value) {}
    }
    for (final e in n.images.entries) {
      for (final _ in e.value) {}
    }
    for (final e in n.formValues.entries) {
      for (final _ in e.value) {}
    }
    await super.saveNote(n, expectedUpdatedAt: expectedUpdatedAt, onConflict: onConflict);
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('snapshot isolates collections and text boxes from concurrent edits while preserving stroke identity', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late _RecordingRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = _RecordingRepository(db);
      id = await repo.createNote(title: 'Initial');
      final note = (await repo.loadNote(id))!;
      note.strokes[0] = [
        DrawingStroke(id: 's1', color: Colors.black, width: 2, points: [const Offset(10, 10), const Offset(40, 40)]),
      ];
      note.textBoxes[0] = [
        TextBoxWidgetModel(
          id: 'b1',
          position: const Offset(20, 20),
          size: const Size(200, 40),
          initialText: 'before',
          author: 'alice',
          chainId: 'chain-1',
          chainOrder: 0,
        )..attributes.add(TextSpanAttribute(start: 0, end: 6, type: AttributeType.bold)),
      ];
      note.highlights[0] = [
        PdfHighlight(id: 'hl-1', rect: const Rect.fromLTWH(5, 5, 20, 10), color: Colors.yellow, author: 'alice'),
      ];
      note.images[0] = [
        ImageItem(id: 'img-1', path: '/tmp/one.png', position: const Offset(10, 50), size: const Size(80, 60), author: 'alice'),
      ];
      await repo.saveNote(note);
    });
    repo.recordedSaves.clear();

    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pumpAndSettle();

    final state = tester.state(find.byType(FixedPageNoteEditor)) as dynamic;
    await tester.runAsync(() => state.ready as Future<void>);

    final liveStroke = (state.debugStrokesPerPage as Map<int, List<DrawingStroke>>)[0]!.single;
    final liveBox = (state.debugTextBoxesPerPage as Map<int, List<TextBoxWidgetModel>>)[0]!.single;

    final gate = Completer<void>();
    repo.gate = gate;

    state.setNoteTitle('Snapshot Title');
    late Future<void> saveFuture;
    await tester.runAsync(() async {
      saveFuture = state.saveNow() as Future<void>;
      // Let saveNote enter and block on gate.
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    expect(repo.recordedSaves, hasLength(1));

    // Mutate every live collection and the live text box while saveNote is in-flight.
    state.setNoteTitle('Concurrent Title');
    (state.debugStrokesPerPage as Map<int, List<DrawingStroke>>)[0]!.add(
      DrawingStroke(id: 's2', color: Colors.red, width: 3, points: [const Offset(1, 1), const Offset(5, 5)]),
    );
    (state.debugStrokesPerPage as Map<int, List<DrawingStroke>>)[1] = [
      DrawingStroke(id: 's3', color: Colors.blue, width: 3, points: [const Offset(2, 2), const Offset(6, 6)]),
    ];
    liveBox.controller.text = 'after';
    liveBox.controller.attributes.clear();
    liveBox.chainId = 'chain-2';
    liveBox.chainOrder = 3;
    (state.debugTextBoxesPerPage as Map<int, List<TextBoxWidgetModel>>)[0]!.add(
      TextBoxWidgetModel(id: 'b2', position: const Offset(50, 50), initialText: 'extra'),
    );
    (state.debugHighlightsPerPage as Map<int, List<PdfHighlight>>)[0]!.add(
      PdfHighlight(id: 'hl-2', rect: const Rect.fromLTWH(30, 30, 15, 15), color: Colors.green),
    );
    (state.debugImagesPerPage as Map<int, List<ImageItem>>)[0]!.add(
      ImageItem(id: 'img-2', path: '/tmp/two.png', position: Offset.zero, size: const Size(20, 20)),
    );

    await tester.runAsync(() async {
      gate.complete();
      await saveFuture;
    });

    final snapped = repo.recordedSaves.first;
    expect(snapped.title, 'Snapshot Title');
    expect(snapped.strokes[0], hasLength(1));
    expect(identical(snapped.strokes[0]!.single, liveStroke), isTrue, reason: 'stroke identity must stay intact for Expando diffing');
    expect(snapped.strokes.containsKey(1), isFalse);
    expect(snapped.highlights[0], hasLength(1));
    expect(snapped.images[0], hasLength(1));

    expect(snapped.textBoxes[0], hasLength(1));
    final snappedBox = snapped.textBoxes[0]!.single;
    expect(identical(snappedBox, liveBox), isFalse);
    expect(snappedBox.binding, isNull);
    expect(snappedBox.hasController, isFalse);
    expect(snappedBox.text, 'before');
    expect(snappedBox.attributes, hasLength(1));
    expect(snappedBox.attributes.single.type, AttributeType.bold);
    expect(snappedBox.chainId, 'chain-1');
    expect(snappedBox.chainOrder, 0);
    expect(snappedBox.author, 'alice');

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  });

  testWidgets('signature and dirty detection cover chainId, chainOrder, ImageItem.path, PdfHighlight.id, and author', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late _RecordingRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = _RecordingRepository(db);
      id = await repo.createNote(title: 'Sig');
      final note = (await repo.loadNote(id))!;
      note.textBoxes[0] = [
        TextBoxWidgetModel(id: 'b1', position: const Offset(20, 20), size: const Size(200, 40), initialText: 'hello'),
      ];
      note.highlights[0] = [
        PdfHighlight(id: 'hl-1', rect: const Rect.fromLTWH(5, 5, 20, 10), color: Colors.yellow),
      ];
      note.images[0] = [
        ImageItem(id: 'img-1', path: '/tmp/a.png', position: const Offset(10, 50), size: const Size(80, 60)),
      ];
      await repo.saveNote(note);
    });
    repo.recordedSaves.clear();

    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pumpAndSettle();

    final state = tester.state(find.byType(FixedPageNoteEditor)) as dynamic;
    await tester.runAsync(() => state.ready as Future<void>);

    // No changes yet: saveNow should be a no-op.
    await tester.runAsync(() => state.saveNow() as Future<void>);
    expect(repo.recordedSaves, isEmpty);

    final boxes = (state.debugTextBoxesPerPage as Map<int, List<TextBoxWidgetModel>>)[0]!;
    final images = (state.debugImagesPerPage as Map<int, List<ImageItem>>)[0]!;
    final highlights = (state.debugHighlightsPerPage as Map<int, List<PdfHighlight>>)[0]!;

    final sig0 = state.debugSignature() as int;
    boxes.single.chainId = 'chain-a';
    final sigChainId = state.debugSignature() as int;
    expect(sigChainId, isNot(sig0));

    boxes.single.chainOrder = 2;
    final sigChainOrder = state.debugSignature() as int;
    expect(sigChainOrder, isNot(sigChainId));

    boxes.single.author = 'bob';
    final sigAuthor = state.debugSignature() as int;
    expect(sigAuthor, isNot(sigChainOrder));

    // Replace ImageItem with identical id/rect/layer/group/author but a new path.
    images[0] = ImageItem(id: 'img-1', path: '/tmp/b.png', position: const Offset(10, 50), size: const Size(80, 60));
    final sigPath = state.debugSignature() as int;
    expect(sigPath, isNot(sigAuthor));

    // Replace PdfHighlight with identical geometry/color/commentBox but a new id.
    highlights[0] = PdfHighlight(id: 'hl-2', rect: const Rect.fromLTWH(5, 5, 20, 10), color: Colors.yellow);
    final sigHlId = state.debugSignature() as int;
    expect(sigHlId, isNot(sigPath));

    await tester.runAsync(() => state.saveNow() as Future<void>);
    expect(repo.recordedSaves, hasLength(1));
    expect(repo.recordedSaves.single.images[0]!.single.path, '/tmp/b.png');
    expect(repo.recordedSaves.single.textBoxes[0]!.single.chainId, 'chain-a');
    expect(repo.recordedSaves.single.textBoxes[0]!.single.chainOrder, 2);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  });

  testWidgets('disposing while a save is in flight does not throw on _saveState or _forms', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late _RecordingRepository repo;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      repo = _RecordingRepository(db);
      id = await repo.createNote(title: 'Dispose Test');
    });

    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pumpAndSettle();

    final state = tester.state(find.byType(FixedPageNoteEditor)) as dynamic;
    await tester.runAsync(() => state.ready as Future<void>);

    final gate = Completer<void>();
    repo.gate = gate;
    state.setNoteTitle('Edited before dispose');
    unawaited(state.saveNow() as Future<void>);

    // Dispose editor while save is still pending.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    await tester.runAsync(() async {
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
