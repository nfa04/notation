import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/selection_reading.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/search_view.dart';
import 'package:notes/screens/selection_actions.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'support/fake_model.dart';

void _screen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// That each of [keys] is on the screen as a whole, where it can be tapped.
void _onScreen(WidgetTester tester, Iterable<String> keys, Size size) {
  for (final k in keys) {
    final f = find.byKey(ValueKey(k));
    expect(f, findsOneWidget, reason: k);
    final r = tester.getRect(f);
    expect(r.left >= 0 && r.right <= size.width, isTrue, reason: '$k is at $r on a screen ${size.width} wide');
    expect(f.hitTestable(), findsOneWidget, reason: k);
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  group('the find bar, opened from a search hit', () {
    for (final (width, scale) in const [(360.0, 1.0), (415.0, 1.0), (650.0, 1.0), (760.0, 1.0), (890.0, 1.0), (360.0, 1.6), (890.0, 1.6)]) {
      testWidgets('fits $width wide, text x$scale', (tester) async {
        final size = Size(width, 900);
        _screen(tester, size);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        late NoteRepository repo;
        late String id;
        await tester.runAsync(() async {
          repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
          id = await repo.createNote();
          final n = (await repo.loadNote(id))!..documentText = 'one cat, two cats, three cats';
          await repo.saveNote(n);
        });
        await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, initialFind: const SearchQuery('cat'))));
        await settleEditor(tester);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
        await tester.pump();
        const bar = ['find-toggle-replace', 'find-field', 'find-case', 'find-word', 'find-regex', 'find-prev', 'find-next', 'find-close'];
        _onScreen(tester, bar, size);
        expect(find.text('1 / 3'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('find-next')));
        await tester.pump();
        expect(find.text('2 / 3'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('find-toggle-replace')));
        await tester.pump();
        _onScreen(tester, [...bar, 'replace-field', 'replace-one', 'replace-all'], size);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('find-close')));
        await tester.pump();
        expect(find.byKey(const ValueKey('find-field')), findsNothing);
        await closeEditor(tester);
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 900)));
      });
    }
  });

  group('the tools over a selection', () {
    void nothing() {}

    testWidgets('one row where there is room, more rows where there is not, with every button on the screen', (tester) async {
      final handlers = SharedHandlers(ask: nothing, explain: nothing, makeCards: nothing, link: nothing, copy: nothing);
      final shared = sharedItems(const SelectionReading(kind: SelectionKind.ink, text: 'x'), handlers);
      var pressed = false;
      Widget pill() => MaterialApp(
            home: Scaffold(
              body: Center(
                child: SelectionPill(
                  shared: shared,
                  own: [
                    for (var i = 0; i < 11; i++) IconButton(key: ValueKey('own-$i'), visualDensity: VisualDensity.compact, icon: const Icon(Icons.edit), onPressed: () => pressed = pressed || i == 10),
                  ],
                ),
              ),
            ),
          );
      const wide = Size(1000, 600), narrow = Size(400, 600);
      final keys = [for (var i = 0; i < 11; i++) 'own-$i'];
      _screen(tester, wide);
      await tester.pumpWidget(pill());
      _onScreen(tester, keys, wide);
      final row = tester.getSize(find.byType(SelectionPill)).height;

      tester.view.physicalSize = narrow;
      await tester.pumpWidget(pill());
      _onScreen(tester, keys, narrow);
      expect(tester.getSize(find.byType(SelectionPill)).height, greaterThan(row));
      await tester.tap(find.byKey(const ValueKey('own-10')));
      expect(pressed, isTrue);
      expect(tester.takeException(), isNull);
    });

    for (final width in const [360.0, 415.0, 610.0, 730.0]) {
      testWidgets('a lasso on handwriting $width wide', (tester) async {
        final size = Size(width, 1100);
        _screen(tester, size);
        late NoteRepository repo;
        late CardRepository cards;
        late String id;
        await tester.runAsync(() async {
          final db = await AppDatabase.open(path: inMemoryDatabasePath);
          repo = NoteRepository(db);
          cards = CardRepository(db);
          await repo.settings.set('index_handwriting', '0');
          await repo.settings.set('pdf_handwriting_text', '0');
          await repo.settings.set('pen_seen', '1'); // (opens in Draw)
          id = await repo.createNote();
          final note = (await repo.loadNote(id))!;
          note.strokes[0] = [
            for (var line = 0; line < 3; line++) DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i <= 20; i++) Offset(150 + i * 12.0, 300 + line * 30 + (i.isEven ? 0 : 8))]),
          ];
          await repo.saveNote(note);
        });
        await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, cards: cards, ai: AiService(providers: [FakeModel()]))));
        await settleEditor(tester);
        await tester.tap(find.byTooltip('Lasso: draw around drawings, text boxes and pictures to select them').hitTestable());
        await tester.pumpAndSettle();
        final page = tester.getRect(find.byKey(const ValueKey('page-0')));
        Offset at(double x, double y) => page.topLeft + Offset(x, y) * (page.width / 800);
        final g = await tester.startGesture(at(100, 250), kind: PointerDeviceKind.touch);
        for (final p in [at(520, 250), at(520, 420), at(100, 420), at(100, 255)]) {
          await g.moveTo(p);
          await tester.pump();
        }
        await g.up();
        await tester.pumpAndSettle();
        expect(find.byType(SelectionPill), findsOneWidget);
        _onScreen(tester, [if (width < 600) 'selection-sheet-open' else ...['selection-explain', 'selection-copy', 'selection-more'], 'delete-selection'], size);
        // the tools stand above what is selected, not over it (a row of full-size buttons reaches 8 into its margin)
        expect(tester.getRect(find.byType(SelectionPill)).bottom, lessThanOrEqualTo(at(0, 300).dy + 8));
        expect(tester.takeException(), isNull);
        await closeEditor(tester);
      });
    }
  });

  group('the search says how many were found', () {
    for (final (texts, said) in const [
      (['a zebra'], '1 match in 1 note'),
      (['a zebra and a zebra'], '2 matches in 1 note'),
      (['a zebra', 'one more zebra'], '2 matches in 2 notes'),
    ]) {
      testWidgets(said, (tester) async {
        _screen(tester, const Size(1200, 1000));
        late NoteRepository repo;
        await tester.runAsync(() async {
          final db = await AppDatabase.open(path: inMemoryDatabasePath);
          repo = NoteRepository(db);
          await db.delete('notes'); // (the tests of a file share the database)
          for (final t in texts) {
            final id = await repo.createNote();
            await repo.saveNote((await repo.loadNote(id))!..documentText = t);
          }
        });
        await tester.pumpWidget(MaterialApp(home: SearchView(repository: repo, onOpen: (_, _, _) {})));
        await tester.enterText(find.byKey(const ValueKey('search-field')), 'zebra');
        await tester.pump(const Duration(milliseconds: 400));
        for (var i = 0; i < 30 && find.text(said).evaluate().isEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
          await tester.pump();
        }
        expect(find.text(said), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    }
  });
}
