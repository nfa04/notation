import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_data.dart';
import 'package:notes/data/note_file.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/diagram/advanced.dart';
import 'package:notes/diagram/diagram_source.dart';
import 'package:notes/diagram/graph_layout.dart';
import 'package:notes/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  group('the source kept with a diagram', () {
    test('it comes back from the group id: kind, text, options and root title', () {
      const source = DiagramSource(DiagramMode.graph, 'A - B\nB - C: 4 ünï', options: AdvancedOptions(highlight: GraphHighlight.shortest, balance: true), rootTitle: 'Physics');
      final id = source.toGroupId();
      final back = DiagramSource.fromGroupId(id)!;
      expect(back.mode, DiagramMode.graph);
      expect(back.text, 'A - B\nB - C: 4 ünï');
      expect(back.options.highlight, GraphHighlight.shortest);
      expect(back.options.balance, isTrue);
      expect(back.rootTitle, 'Physics');
      // two diagrams of one text are two groups
      expect(source.toGroupId(), isNot(id));
    });

    test('an ordinary group, no group and damaged data are no diagram', () {
      expect(DiagramSource.fromGroupId(noGroup), isNull);
      expect(DiagramSource.fromGroupId('a1b2c3d4e5f6'), isNull);
      expect(DiagramSource.fromGroupId('diagram1.abc'), isNull);
      expect(DiagramSource.fromGroupId('diagram1.abc.%%%%'), isNull);
      expect(DiagramSource.fromGroupId('diagram1.abc.e30='), isNull); // {}
    });

    test('a very long source is not kept', () {
      expect(DiagramSource(DiagramMode.simple, 'x' * (DiagramSource.maxChars + 1)).keepable, isFalse);
      expect(DiagramSource(DiagramMode.simple, 'x' * DiagramSource.maxChars).keepable, isTrue);
    });

    test('it survives the note file, and a note without it is as before', () {
      final group = const DiagramSource(DiagramMode.simple, 'Start -> End').toGroupId();
      final n = NoteData(id: 'x');
      n.strokes[0] = [
        DrawingStroke(id: 's1', color: const Color(0xFF000000), width: 2, points: const [Offset(0, 0), Offset(10, 10)], group: group),
        DrawingStroke(id: 's2', color: const Color(0xFF000000), width: 2, points: const [Offset(0, 0), Offset(10, 10)]),
      ];
      n.textBoxes[0] = [TextBoxWidgetModel(id: 'b1', position: Offset.zero, initialText: 'Start', group: group)];
      final back = decodeNoteFile(encodeNoteFile(NoteFileParts(n))).note;
      expect(DiagramSource.fromGroupId(back.strokes[0]![0].group)?.text, 'Start -> End');
      expect(back.strokes[0]![1].group, noGroup);
      expect(back.textBoxes[0]!.single.group, group);

      final bare = NoteData(id: 'y');
      bare.strokes[0] = [DrawingStroke(id: 's', color: const Color(0xFF000000), width: 2, points: const [Offset(0, 0), Offset(10, 10)])];
      final text = String.fromCharCodes(encodeNoteFile(NoteFileParts(bare)));
      expect(text.contains('diagram1'), isFalse);
      expect(text.contains('"groups"'), isFalse);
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
      expect(DiagramSource.fromGroupId(groups.single)?.text, 'Start -> Check?\nCheck? -> Done');
      final left = n.textBoxes[0]!.map((b) => b.position.dx).reduce((a, b) => a < b ? a : b);
      final top = n.textBoxes[0]!.map((b) => b.position.dy).reduce((a, b) => a < b ? a : b);

      // it is still selected: edit it
      await tester.tap(find.byKey(const ValueKey('edit-diagram')));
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
      expect(DiagramSource.fromGroupId(newGroups.single)?.text, contains('Check? -> Start'));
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
      expect(DiagramSource.fromGroupId(n.textBoxes[0]!.single.group), isNull);
    });
  });
}
