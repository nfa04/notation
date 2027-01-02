import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:notes/ai/note_ai.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/diagram/advanced.dart';
import 'package:notes/diagram/diagram_source.dart';
import 'package:notes/diagram/graph_layout.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/selection_more.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  group('the source kept with a diagram', () {
    test('the group id is short and names the row; the row holds kind, text, options and root title', () {
      final source = DiagramSource(DiagramMode.graph, 'A - B\nB - C: 4 ünï ${'x' * 6000}', options: AdvancedOptions(highlight: GraphHighlight.shortest, balance: true), rootTitle: 'Physics');
      final id = DiagramSource.newGroupId();
      expect(id.length, lessThan(30), reason: 'no text in the id, however long the source');
      expect(DiagramSource.keyOf(id), id.substring('diagram1.'.length));
      expect(DiagramSource.newGroupId(), isNot(id));
      final back = DiagramSource.fromJson(source.toJson())!;
      expect(back.mode, DiagramMode.graph);
      expect(back.text, source.text);
      expect(back.options.highlight, GraphHighlight.shortest);
      expect(back.options.balance, isTrue);
      expect(back.rootTitle, 'Physics');
      expect(DiagramSource.fromGroupId(id), isNull, reason: 'the text is in the store, not in the id');
    });

    test('an older note, with the text inside the group id, is still read', () {
      final json = const DiagramSource(DiagramMode.simple, 'Start -> End', rootTitle: 'T').toJson();
      final old = 'diagram1.abc123.${base64Url.encode(utf8.encode(json))}';
      expect(DiagramSource.fromGroupId(old)?.text, 'Start -> End');
      expect(DiagramSource.keyOf(old), 'abc123');
    });

    test('an ordinary group, no group and damaged data are no diagram', () {
      expect(DiagramSource.keyOf(noGroup), isNull);
      expect(DiagramSource.keyOf('a1b2c3d4e5f6'), isNull);
      expect(DiagramSource.fromGroupId(noGroup), isNull);
      expect(DiagramSource.fromGroupId('a1b2c3d4e5f6'), isNull);
      expect(DiagramSource.fromGroupId('diagram1.abc'), isNull);
      expect(DiagramSource.fromGroupId('diagram1.abc.%%%%'), isNull);
      expect(DiagramSource.fromGroupId('diagram1.abc.e30='), isNull); // {}
      expect(DiagramSource.fromJson('not json'), isNull);
    });

    test('the row is not one of what the AI made (the panel lists known kinds only) and is the person\'s, so that the sync carries it', () {
      expect(NoteAiKind.byId(DiagramSource.kind), isNull);
      final row = NoteAiRow(noteId: 'n', kind: DiagramSource.kind, key: 'k', content: '{}', model: NoteAiRow.handModel, createdAt: DateTime(2026));
      expect(row.userMade, isTrue);
    });

    test('it survives the note file, and a note without it is as before', () {
      final group = DiagramSource.newGroupId();
      final row = NoteAiRow(noteId: 'x', kind: DiagramSource.kind, key: DiagramSource.keyOf(group)!, content: const DiagramSource(DiagramMode.simple, 'Start -> End').toJson(), model: NoteAiRow.handModel, createdAt: DateTime(2026));
      final n = NoteData(id: 'x');
      n.strokes[0] = [
        DrawingStroke(id: 's1', color: const Color(0xFF000000), width: 2, points: const [Offset(0, 0), Offset(10, 10)], group: group),
        DrawingStroke(id: 's2', color: const Color(0xFF000000), width: 2, points: const [Offset(0, 0), Offset(10, 10)]),
      ];
      n.textBoxes[0] = [TextBoxWidgetModel(id: 'b1', position: Offset.zero, initialText: 'Start', group: group)];
      final parsed = decodeNoteFile(encodeNoteFile(NoteFileParts(n, ai: [row])));
      final back = parsed.note;
      expect(back.strokes[0]![0].group, group);
      expect(back.strokes[0]![1].group, noGroup);
      expect(back.textBoxes[0]!.single.group, group);
      expect(DiagramSource.fromJson(parsed.ai.single.content)?.text, 'Start -> End');
      expect(parsed.ai.single.key, DiagramSource.keyOf(group));

      final bare = NoteData(id: 'y');
      bare.strokes[0] = [DrawingStroke(id: 's', color: const Color(0xFF000000), width: 2, points: const [Offset(0, 0), Offset(10, 10)])];
      final text = String.fromCharCodes(encodeNoteFile(NoteFileParts(bare)));
      expect(text.contains('diagram1'), isFalse);
      expect(text.contains('"groups"'), isFalse);
      expect(text.contains('"ai"'), isFalse);
    });
  });

  group('in the editor', () {
    late NoteRepository repo;
    late String id;

    Future<void> open(WidgetTester tester, {List<DrawingStroke> strokes = const [], List<TextBoxWidgetModel> boxes = const []}) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
        id = await repo.createNote(title: 'Physics');
        final note = (await repo.loadNote(id))!;
        note.strokes[0] = strokes;
        note.textBoxes[0] = boxes;
        await repo.saveNote(note);
      });
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
    }

    Future<NoteData> saved(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 2));
      return (await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        return repo.loadNote(id);
      }))!;
    }

    Future<void> makeFlowchart(WidgetTester tester, String text) async {
      await tester.tap(find.byKey(const ValueKey('add-diagram')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('diagram-text')), text);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('diagram-insert')));
      await tester.pumpAndSettle();
    }

    testWidgets('a diagram is opened again, changed and put where the old one was, in one step that can be taken back', (tester) async {
      await open(tester);
      await makeFlowchart(tester, 'Start -> Check?\nCheck? -> Done');
      var n = await saved(tester);
      expect(n.strokes[0]!.length, 2);
      expect(n.textBoxes[0]!.map((b) => b.text).toSet(), {'Start', 'Check?', 'Done'});
      final groups = {for (final s in n.strokes[0]!) s.group, for (final b in n.textBoxes[0]!) b.group};
      expect(groups.length, 1, reason: 'the diagram is one group that holds its text');
      expect(groups.single, startsWith('diagram1.'));
      expect(groups.single.length, lessThan(30));
      final row = (await tester.runAsync(() => repo.ai.get(id, DiagramSource.kind, DiagramSource.keyOf(groups.single)!)))!;
      expect(DiagramSource.fromJson(row.content)?.text, 'Start -> Check?\nCheck? -> Done');
      expect(row.userMade, isTrue);
      final left = n.textBoxes[0]!.map((b) => b.position.dx).reduce((a, b) => a < b ? a : b);
      final top = n.textBoxes[0]!.map((b) => b.position.dy).reduce((a, b) => a < b ? a : b);

      // it is still selected: edit it
      await openSelectionMore(tester);
      await tester.tap(find.byKey(const ValueKey('edit-diagram')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300))); // (the text is read from the note's store)
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byKey(const ValueKey('diagram-text'))).controller!.text, 'Start -> Check?\nCheck? -> Done');
      await tester.enterText(find.byKey(const ValueKey('diagram-text')), 'Start -> Check?\nCheck? -> Done\nCheck? -> Start');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('diagram-insert')));
      await tester.pumpAndSettle();
      n = await saved(tester);
      expect(n.strokes[0]!.length, 3);
      expect(n.textBoxes[0]!.length, 3, reason: 'the old boxes are gone, not doubled');
      final newGroups = {for (final s in n.strokes[0]!) s.group, for (final b in n.textBoxes[0]!) b.group};
      expect(newGroups.length, 1);
      expect(newGroups.single, isNot(groups.single));
      final newRow = (await tester.runAsync(() => repo.ai.get(id, DiagramSource.kind, DiagramSource.keyOf(newGroups.single)!)))!;
      expect(DiagramSource.fromJson(newRow.content)?.text, contains('Check? -> Start'));
      // (the old text is still there for the old diagram that undo brings back)
      expect(await tester.runAsync(() => repo.ai.get(id, DiagramSource.kind, DiagramSource.keyOf(groups.single)!)), isNotNull);
      expect(n.textBoxes[0]!.map((b) => b.position.dx).reduce((a, b) => a < b ? a : b), closeTo(left, 1));
      expect(n.textBoxes[0]!.map((b) => b.position.dy).reduce((a, b) => a < b ? a : b), closeTo(top, 1));

      await tester.tap(find.byKey(const ValueKey('undo-any')));
      await tester.pumpAndSettle();
      n = await saved(tester);
      expect(n.strokes[0]!.length, 2);
      expect(n.textBoxes[0]!.map((b) => b.text).toSet(), {'Start', 'Check?', 'Done'});
      expect(n.textBoxes[0]!.length, 3);
      expect({for (final b in n.textBoxes[0]!) b.group}, groups);

      await tester.tap(find.byKey(const ValueKey('redo-any')));
      await tester.pumpAndSettle();
      n = await saved(tester);
      expect(n.strokes[0]!.length, 3);
      expect(n.textBoxes[0]!.length, 3);
    });

    testWidgets('a note from before has no Edit diagram, and what is grouped by hand is not a diagram', (tester) async {
      await open(
        tester,
        strokes: [
          DrawingStroke(id: 's1', color: const Color(0xFF000000), width: 2, points: const [Offset(100, 100), Offset(200, 100), Offset(200, 200)]),
        ],
        boxes: [TextBoxWidgetModel(id: 'b', position: const Offset(300, 300), initialText: 'Old box', group: 'by-hand')],
      );
      final n = await saved(tester);
      expect(n.strokes[0]!.single.group, noGroup);
      expect(n.textBoxes[0]!.single.group, 'by-hand');
      expect(find.byKey(const ValueKey('edit-diagram')), findsNothing);
      expect(DiagramSource.keyOf(n.textBoxes[0]!.single.group), isNull);
    });
  });
}
