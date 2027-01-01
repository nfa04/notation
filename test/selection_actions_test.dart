import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/selection_reading.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/ink/ink_recognizer.dart';
import 'package:notes/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/selection_actions.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/fake_model.dart';
import 'support/selection_more.dart';
import 'close_editor.dart';
import 'pick_mode.dart';

class _Reader extends InkRecognizer {
  @override
  Future<String> recognize(List<DrawingStroke> strokes) async => 'lambda equals 2 or 3';
  @override
  HandwritingStatus get status => HandwritingStatus.installed;
  @override
  double get progress => 0;
  @override
  String? get error => null;
  @override
  int get sizeMb => 1;
  @override
  Future<void> load() async {}
  @override
  Future<void> install() async {}
  @override
  Future<void> remove() async {}
}


void main() {
  setUpAll(AppDatabase.initFfi);

  void nothing() {}
  final handlers = SharedHandlers(ask: nothing, explain: nothing, makeCards: nothing, link: nothing, copy: nothing);

  group('the shared actions', () {
    test('are the same, in the same order, for every kind of selection', () {
      final orders = {
        for (final kind in SelectionKind.values) kind: [for (final (a, i) in sharedItems(SelectionReading(kind: kind, text: 'x'), handlers)) (a, i.label)],
      };
      final first = orders[SelectionKind.ink]!;
      expect(first.map((e) => e.$1), [SharedAction.ask, SharedAction.explain, SharedAction.makeCards, SharedAction.link, SharedAction.copy]);
      for (final e in orders.entries) {
        expect(e.value, first, reason: '${e.key}');
      }
    });

    test('Show as text is only for handwriting, and only with a handler', () {
      final withShow = SharedHandlers(ask: nothing, copy: nothing, showAsText: nothing);
      expect(sharedItems(const SelectionReading(kind: SelectionKind.ink, text: 'x'), withShow).map((e) => e.$1).last, SharedAction.showAsText);
      expect(sharedItems(const SelectionReading(kind: SelectionKind.documentText, text: 'x'), withShow).map((e) => e.$1), isNot(contains(SharedAction.showAsText)));
      expect(sharedItems(const SelectionReading(kind: SelectionKind.ink, text: 'x'), handlers).map((e) => e.$1), isNot(contains(SharedAction.showAsText)));
    });

    test('copy says LaTeX for a formula', () {
      final shared = sharedItems(const SelectionReading(kind: SelectionKind.ink, text: '', latex: r'\lambda = 2'), handlers);
      expect(shared.last.$2.label, 'Copy as LaTeX');
      expect(const SelectionReading(kind: SelectionKind.ink, text: '', latex: r'\lambda = 2').copyable, r'\lambda = 2');
    });
  });

  testWidgets('the pill has the shared actions, a 1 px rule, then the own ones', (tester) async {
    final shared = sharedItems(const SelectionReading(kind: SelectionKind.ink, text: 'x'), handlers);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: SelectionPill(shared: shared, own: [IconButton(key: const ValueKey('own'), icon: const Icon(Icons.edit), onPressed: () {})])))));
    final rule = tester.getRect(find.byKey(const ValueKey('selection-rule')));
    expect(rule.width, 1);
    for (final (_, i) in shared) {
      expect(tester.getCenter(find.byKey(i.key!)).dx, lessThan(rule.left));
    }
    expect(tester.getCenter(find.byKey(const ValueKey('own'))).dx, greaterThan(rule.right));
  });

  testWidgets('on a phone the sheet has 44 dp rows, the reading as its header and "More for handwriting" leads to the own actions', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const reading = SelectionReading(kind: SelectionKind.ink, text: 'lambda = 2 or lambda = 3');
    final shared = sharedItems(reading, handlers);
    var tidied = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showSelectionSheet(context,
                title: 'Handwriting', reading: reading, shared: shared, moreLabel: 'More for handwriting', own: [SelectionItem(key: const ValueKey('own-neaten'), icon: const Icon(Icons.edit), label: 'Neaten', onPressed: () => tidied = true)]),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('selection-sheet')), findsOneWidget);
    expect(find.text('Handwriting'), findsOneWidget);
    expect(find.byKey(const ValueKey('selection-sheet-reading')), findsOneWidget);
    for (final (_, i) in shared) {
      expect(tester.getSize(find.byKey(i.key!)).height, 44);
    }
    expect(tester.getSize(find.byKey(const ValueKey('selection-sheet-more'))).height, 44);
    expect(find.text('Neaten'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('selection-sheet-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('own-neaten')));
    await tester.pumpAndSettle();
    expect(tidied, isTrue);
  });

  group('in the editor', () {
    late NoteRepository repo;
    late CardRepository cards;
    late String id;
    late FakeModel model;

    Future<void> open(WidgetTester tester, {required bool ink, double width = 1600}) async {
      tester.view.physicalSize = Size(width, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        for (final t in ['review_cards', 'review_log', 'card_pictures']) {
          await db.delete(t);
        }
        repo = NoteRepository(db);
        cards = CardRepository(db);
        await repo.settings.set('index_handwriting', '0');
        await repo.settings.set('pdf_handwriting_text', '0');
        id = await repo.createNote();
        final note = (await repo.loadNote(id))!;
        if (ink) {
          note.strokes[0] = [DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i <= 20; i++) Offset(150 + i * 12.0, 300 + (i.isEven ? 0 : 8))])];
        } else {
          note.textBoxes[0] = [TextBoxWidgetModel(id: 'b', position: const Offset(100, 100), initialText: 'The cat sat on the mat.')];
        }
        await repo.saveNote(note);
      });
      model = FakeModel()..respond = (_) => 'It is about a cat.';
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, cards: cards, handwriting: _Reader(), ai: AiService(providers: [model]))));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
    }

    Future<void> lasso(WidgetTester tester) async {
      await pickMode(tester, 'Draw');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Lasso: draw around drawings, text boxes and pictures to select them'));
      await tester.pumpAndSettle();
      final pageTop = tester.getTopLeft(find.byType(CustomScrollView));
      final left = (1600 - 57 - 800) / 2;
      Offset at(double x, double y) => Offset(left + x, pageTop.dy + 16 + y);
      final g = await tester.startGesture(at(100, 250), kind: PointerDeviceKind.touch);
      for (final p in [at(100, 250), at(520, 250), at(520, 420), at(100, 420), at(100, 255)]) {
        await g.moveTo(p);
        await tester.pump();
      }
      await g.up();
      await tester.pumpAndSettle();
    }

    testWidgets('a lasso on handwriting offers the shared actions first, and Ask about this puts its reading in the assistant', (tester) async {
      await open(tester, ink: true);
      await lasso(tester);
      final pill = tester.widget<SelectionPill>(find.byType(SelectionPill));
      // the first three helpers by name, then copy, style and delete
      expect([for (final i in pill.words) i.label], ['Explain', 'Simplify', 'Quiz me']);
      expect(find.byKey(const ValueKey('selection-copy')), findsOneWidget);
      expect(find.byKey(const ValueKey('style-selection')), findsOneWidget);
      expect(find.byKey(const ValueKey('delete-selection')), findsOneWidget);
      // the old keys of what moved under "More" are still there
      await openSelectionMore(tester);
      for (final key in ['selection-ask', 'make-cards-from-selection', 'link-from-ink', 'selection-showAsText', 'duplicate-selection']) {
        expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
      }

      await tester.tap(find.byKey(const ValueKey('selection-ask')));
      await tester.pumpAndSettle();
      for (var i = 0; i < 20 && find.byKey(const ValueKey('assistant-quote')).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pumpAndSettle();
      }
      expect(find.byKey(const ValueKey('assistant-panel')), findsOneWidget);
      expect(find.byKey(const ValueKey('assistant-quote')), findsOneWidget);
      expect(find.text('lambda equals 2 or 3'), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('assistant-input')), 'What is this?');
      await tester.tap(find.byKey(const ValueKey('assistant-send')));
      for (var i = 0; i < 50 && model.prompts.isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump();
      }
      expect(model.prompts.first.user, contains('lambda equals 2 or 3'));
      expect(model.prompts.first.user, contains('What is this?'));
      expect(find.byKey(const ValueKey('assistant-quote')), findsNothing, reason: 'it was sent with the question');
      expect(find.byKey(const ValueKey('assistant-question-quote-0')), findsOneWidget);
      await closeEditor(tester); // (the stroke is handwriting: what was read of it is saved as the editor closes)
    });

    testWidgets('a selected text box has the same shared actions, in the same order', (tester) async {
      await open(tester, ink: false);
      final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
      await tester.tapAt(origin + const Offset(150, 130));
      await tester.pumpAndSettle();
      final pill = tester.widget<SelectionPill>(find.byType(SelectionPill));
      expect(pill.shared.map((e) => e.$1), [SharedAction.ask, SharedAction.explain, SharedAction.makeCards, SharedAction.link, SharedAction.copy]);
      expect(find.byKey(const ValueKey('delete-text-box')), findsOneWidget);
    });

    testWidgets('selected text in a text box offers them first in its menu', (tester) async {
      await open(tester, ink: false);
      final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
      await tester.tapAt(origin + const Offset(150, 130));
      await tester.pumpAndSettle();
      final field = tester.state<EditableTextState>(find.byType(EditableText).first);
      field.widget.controller.selection = const TextSelection(baseOffset: 0, extentOffset: 7);
      await tester.pump();
      field.showToolbar();
      await tester.pumpAndSettle();
      // (the menu is a compact SelectionPill with icon buttons and tooltips inside TextSelectionToolbar)
      final menu = find.byType(TextSelectionToolbar);
      expect(find.descendant(of: menu, matching: find.byTooltip('Ask about this')), findsOneWidget);
      expect(find.descendant(of: menu, matching: find.byTooltip('Explain')), findsOneWidget);
      expect(
        tester.getTopLeft(find.descendant(of: menu, matching: find.byTooltip('Ask about this'))).dx,
        lessThan(tester.getTopLeft(find.descendant(of: menu, matching: find.byTooltip('Explain'))).dx),
      );
    });

    testWidgets('on a phone a selected text box gets a button that opens the sheet', (tester) async {
      await open(tester, ink: false, width: 500);
      final page = find.byKey(const ValueKey('page-0'));
      final scale = tester.getSize(page).width / 800;
      await tester.tapAt(tester.getTopLeft(page) + Offset(150, 130) * scale);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('selection-sheet-open')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('selection-sheet-open')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('selection-sheet')), findsOneWidget);
      expect(find.text('Text'), findsOneWidget);
      expect(tester.getSize(find.byKey(const ValueKey('selection-explain'))).height, 44);
    });
  });
}
