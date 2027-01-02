import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/layers.dart';
import 'package:notes/models/stroke_cut.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

DrawingStroke across(String id, double y, {Color color = Colors.black, double width = 4, String layer = baseLayerId}) =>
    DrawingStroke(id: id, color: color, width: width, points: [for (var i = 0; i <= 20; i++) Offset(100.0 + i * 20, y)], layer: layer);

void main() {
  setUpAll(AppDatabase.initFfi);

  group('cutting a line', () {
    test('the eraser takes the middle and leaves two pieces with the look of the line, a pressure for each point', () {
      final s = DrawingStroke(id: 'a', color: Colors.red, width: 4, points: [for (var i = 0; i <= 20; i++) Offset(i * 10.0, 0)], pressures: [for (var i = 0; i <= 20; i++) i * 10], group: 'g1');
      final pieces = s.cutBy(const Offset(100, 0), 10)!;
      expect(pieces, hasLength(2));
      expect(pieces.first.points.last.dx, lessThan(100 - 10));
      expect(pieces.last.points.first.dx, greaterThan(100 + 10));
      for (final p in pieces) {
        expect(p.id, isNot('a'));
        expect(p.color, Colors.red);
        expect(p.width, 4);
        expect(p.group, 'g1');
        expect(p.pressures!.length, p.points.length);
      }
      expect(pieces.first.points.first, Offset.zero);
      expect(pieces.last.points.last, const Offset(200, 0));
    });

    test('a quick sweep that jumps over the points of a sparse line still cuts it; one that misses gives null; one that takes all gives none', () {
      final sparse = DrawingStroke(color: Colors.black, width: 2, points: const [Offset(0, 0), Offset(200, 0)]);
      final pieces = sparse.cutBy(const Offset(100, 20), 10, from: const Offset(100, -20))!;
      expect(pieces, hasLength(2), reason: 'the single long step is cut into short ones first, then the bite is taken');
      expect(sparse.cutBy(const Offset(100, 80), 10), isNull);
      final short = DrawingStroke(color: Colors.black, width: 2, points: const [Offset(0, 0), Offset(6, 0)]);
      expect(short.cutBy(const Offset(3, 0), 10), isEmpty);
    });

    test('only plain lines are cut; a connector, a filled shape and a labelled line go whole', () {
      expect(DrawingStroke(color: Colors.black, width: 2, points: const [Offset(0, 0), Offset(50, 0)]).canBeCut, isTrue);
      expect(DrawingStroke(color: Colors.black, width: 2, points: const [Offset(0, 0), Offset(50, 0)], fill: Colors.red).canBeCut, isFalse);
    });

    test('the highlighter is told from the pen by the see-through colour of its lines', () {
      expect(DrawingStroke(color: Colors.yellow.withValues(alpha: highlighterOpacity), width: 18, points: const [Offset(0, 0), Offset(50, 0)]).isHighlighterLine, isTrue);
      expect(DrawingStroke(color: Colors.yellow, width: 18, points: const [Offset(0, 0), Offset(50, 0)]).isHighlighterLine, isFalse);
      expect(DrawingStroke(color: Colors.black, width: 3, points: const [Offset(0, 0), Offset(50, 0)]).isHighlighterLine, isFalse);
    });
  });

  group('in the editor', () {
    late NoteRepository repo;
    late String id;

    Future<void> open(WidgetTester tester, List<DrawingStroke> strokes, {LayerStack? layers}) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
        id = await repo.createNote();
        final note = (await repo.loadNote(id))!;
        if (layers != null) note.layers = layers;
        note.strokes[0] = strokes;
        await repo.saveNote(note);
      });
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Draw'));
      await tester.pumpAndSettle();
      final eraser = find.byIcon(Symbols.auto_fix_normal);
      await tester.ensureVisible(eraser.first);
      await tester.pumpAndSettle();
      await tester.tap(eraser.first);
      await tester.pumpAndSettle();
    }

    List<DrawingStroke> held(WidgetTester tester) => List.of((tester.state<State>(find.byType(FixedPageNoteEditor)) as dynamic).debugStrokesPerPage[0] as List<DrawingStroke>);

    Future<void> sweep(WidgetTester tester, Offset from, Offset to) async {
      final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
      final g = await tester.createGesture();
      await g.down(origin + from);
      for (var i = 1; i <= 12; i++) {
        await g.moveTo(origin + Offset.lerp(from, to, i / 12)!);
        await tester.pump();
      }
      await g.up();
      await tester.pumpAndSettle();
    }

    Future<void> choose(WidgetTester tester, Finder item) async {
      await tester.ensureVisible(find.byKey(const ValueKey('stroke-size')));
      await tester.tap(find.byKey(const ValueKey('stroke-size')));
      await tester.pumpAndSettle();
      await tester.tap(item);
      await tester.pumpAndSettle();
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 900)));
    }

    testWidgets('the eraser takes a whole line by default, in one undo step for the whole sweep, and a bigger eraser reaches further', (tester) async {
      await open(tester, [across('a', 200), across('b', 230), across('c', 300)]);
      await sweep(tester, const Offset(200, 160), const Offset(200, 215));
      expect({for (final s in held(tester)) s.id}, {'b', 'c'}, reason: 'the normal eraser reaches 10 points: line a only');
      await tester.tap(find.byKey(const ValueKey('undo-any')));
      await tester.pumpAndSettle();
      expect(held(tester), hasLength(3));
      await choose(tester, find.text('Broad (35pt)'));
      await sweep(tester, const Offset(300, 190), const Offset(300, 255));
      expect({for (final s in held(tester)) s.id}, {'c'}, reason: 'at 35 points one sweep takes a and b (and they come back together)');
      await tester.tap(find.byKey(const ValueKey('undo-any')));
      await tester.pumpAndSettle();
      expect(held(tester), hasLength(3));
      await close(tester);
    });

    testWidgets('"only the highlighter" leaves the pen alone, and takes the highlighter under it', (tester) async {
      final pen = across('pen', 200);
      final mark = across('mark', 200, color: Colors.yellow.withValues(alpha: highlighterOpacity), width: 18);
      await open(tester, [pen, mark]);
      await choose(tester, find.byKey(const ValueKey('erase-highlighter')));
      await sweep(tester, const Offset(300, 170), const Offset(300, 230));
      expect({for (final s in held(tester)) s.id}, {'pen'});
      await tester.tap(find.byKey(const ValueKey('undo-any')));
      await tester.pumpAndSettle();
      expect({for (final s in held(tester)) s.id}, {'pen', 'mark'});
      await close(tester);
    });

    testWidgets('the partial eraser cuts a line in two, each gesture is one undo step that brings the line back whole, and the pieces are what is saved', (tester) async {
      await open(tester, [across('a', 200), across('b', 300)]);
      await choose(tester, find.byKey(const ValueKey('erase-partly')));
      await sweep(tester, const Offset(300, 170), const Offset(300, 230)); // across the first line, going down: one bite
      expect(held(tester), hasLength(3), reason: 'a became two pieces, b stayed');
      expect(held(tester).where((s) => s.id == 'a'), isEmpty);
      // another pass over the same line (a second gesture) is a second step
      await sweep(tester, const Offset(400, 170), const Offset(400, 230));
      expect(held(tester), hasLength(4));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1500)));
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1500)));
      expect((await tester.runAsync(() => repo.loadNote(id)))!.strokes[0], hasLength(4), reason: 'the pieces are what is saved');
      await tester.tap(find.byKey(const ValueKey('undo-any')));
      await tester.pumpAndSettle();
      expect(held(tester), hasLength(3));
      await tester.tap(find.byKey(const ValueKey('undo-any')));
      await tester.pumpAndSettle();
      expect({for (final s in held(tester)) s.id}, {'a', 'b'}, reason: 'two steps took everything back; the pieces are gone');
      await close(tester);
    });

    testWidgets('one sweep over the same line twice (down and up again) is still one step', (tester) async {
      await open(tester, [across('a', 200)]);
      await choose(tester, find.byKey(const ValueKey('erase-partly')));
      final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
      final g = await tester.createGesture();
      await g.down(origin + const Offset(300, 170));
      for (var i = 1; i <= 8; i++) {
        await g.moveTo(origin + Offset(300, 170.0 + i * 8));
        await tester.pump();
      }
      for (var i = 1; i <= 8; i++) {
        await g.moveTo(origin + Offset(380, 234.0 - i * 8));
        await tester.pump();
      }
      await g.up();
      await tester.pumpAndSettle();
      expect(held(tester), hasLength(3), reason: 'two bites: three pieces');
      await tester.tap(find.byKey(const ValueKey('undo-any')));
      await tester.pumpAndSettle();
      expect({for (final s in held(tester)) s.id}, {'a'});
      await close(tester);
    });

    testWidgets('the partial eraser leaves a line on a locked layer alone', (tester) async {
      const sky = NoteLayer('sky', 'Sky');
      await open(tester, [across('open', 200), across('locked', 300, layer: 'sky')], layers: LayerStack(const [sky]).replaced(sky.copyWith(locked: true)));
      await choose(tester, find.byKey(const ValueKey('erase-partly')));
      await sweep(tester, const Offset(300, 170), const Offset(300, 330));
      expect(held(tester).where((s) => s.id == 'locked'), hasLength(1));
      expect(held(tester).where((s) => s.layer == 'sky'), hasLength(1));
      expect(held(tester).where((s) => s.layer == baseLayerId), hasLength(2), reason: 'the open line was cut');
      await close(tester);
    });
  });
}
