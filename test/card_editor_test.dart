import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/learning_hub.dart';
import 'package:notes/screens/review_view.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository notes;
  late CardRepository cards;
  final now = DateTime(2030, 6, 1, 8); // (after the real clock: what the editor writes is due then)

  Future<void> data(WidgetTester tester, Future<void> Function() fill) => tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        for (final t in ['review_cards', 'review_log', 'card_meta', 'learning_items', 'notes', 'folders']) {
          await db.delete(t);
        }
        notes = NoteRepository(db);
        cards = CardRepository(db);
        await fill();
      });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(key)));
    await settle(tester);
  }

  Future<void> write(WidgetTester tester, String key, String text) async {
    await tester.enterText(find.byKey(ValueKey(key)), text);
    await tester.pumpAndSettle();
  }

  void size(WidgetTester tester, double width) {
    tester.view.physicalSize = Size(width, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<List<ReviewCard>> read(WidgetTester tester) async => (await tester.runAsync(() => cards.all()))!;

  Future<void> hubCards(WidgetTester tester, {void Function(String, int?)? onOpen}) async {
    await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, onOpenNoteAt: onOpen, clock: () => now)));
    await settle(tester);
    await tap(tester, 'hub-tab-cards');
  }

  for (final width in [320.0, 400.0]) {
    testWidgets('a card is written into a new deck and edited from the review at $width px', (tester) async {
      size(tester, width);
      await data(tester, () async {});
      await hubCards(tester);
      await tap(tester, 'hub-new-cards');
      await tap(tester, 'hub-new-card');
      await write(tester, 'card-editor-deck-name', 'Biology');
      await write(tester, 'card-editor-front', r'What is $x^2$ with **bold**?');
      await write(tester, 'card-editor-back', 'a square');
      expect(find.byKey(const ValueKey('preview-back-a square')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap(tester, 'card-editor-save');
      var card = (await read(tester)).single;
      expect(card.source, startsWith(CardRepository.handPrefix));
      final deck = card.source;
      expect(find.byKey(ValueKey('deck-$deck')), findsOneWidget);
      expect(find.text('Biology'), findsOneWidget);

      await tap(tester, 'deck-$deck');
      await tap(tester, 'review-edit-card');
      await write(tester, 'card-editor-back', 'the square');
      await tap(tester, 'card-editor-save');
      final edited = (await read(tester)).single;
      expect([edited.id, edited.card.back, edited.card.media!['rev']], [card.id, 'the square', 1]);
      expect(find.byKey(const ValueKey('review-left')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('cloze cards are written, and a hidden part taken away asks first, at $width px', (tester) async {
      size(tester, width);
      await data(tester, () async {});
      await hubCards(tester);
      await tap(tester, 'hub-new-cards');
      await tap(tester, 'hub-new-card');
      await tester.tap(find.text('Hidden words'));
      await settle(tester);
      await write(tester, 'card-editor-deck-name', 'Deck');
      await write(tester, 'card-editor-front', 'one two');
      final field = tester.widget<TextField>(find.byKey(const ValueKey('card-editor-front')));
      field.controller!.selection = const TextSelection(baseOffset: 0, extentOffset: 3);
      await tap(tester, 'card-editor-hide');
      expect(field.controller!.text, '{{c1::one}} two');
      await write(tester, 'card-editor-front', '{{c1::one}} {{c2::two}}');
      expect(find.byKey(const ValueKey('card-editor-number-2')), findsOneWidget);
      await tap(tester, 'card-editor-save');
      final made = await read(tester);
      expect(made.map((c) => c.card.clozeNumber), [1, 2]);

      await tap(tester, 'hub-browse-cards');
      await tap(tester, 'card-${made.first.id}');
      await write(tester, 'card-editor-front', '{{c1::one}} two');
      await tap(tester, 'card-editor-save');
      await tap(tester, 'card-editor-confirm');
      expect((await read(tester)).map((c) => c.id), [made.first.id]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the browser searches, suspends, deletes, opens notes and moves cards of deleted notes at $width px', (tester) async {
      size(tester, width);
      late String lecture;
      await data(tester, () async {
        lecture = await notes.createNote(title: 'A lecture with a title far too long for a narrow phone screen');
        await cards.addAll(lecture, const [Flashcard('Alpha', 'a', page: 2), Flashcard('Beta', 'b')], now: now);
        await cards.addAll('gone', const [Flashcard('Orphan', 'o')], now: now);
      });
      final opened = <(String, int?)>[];
      await hubCards(tester, onOpen: (n, p) => opened.add((n, p)));
      expect(find.byKey(const ValueKey('deck-deleted-notes')), findsOneWidget);
      final all = await read(tester);
      String id(String front) => all.firstWhere((c) => c.card.front == front).id;

      await tap(tester, 'hub-browse-cards');
      expect(find.byType(Checkbox), findsWidgets);
      await write(tester, 'browser-search', 'alp');
      expect(find.byKey(ValueKey('card-${id('Alpha')}')), findsOneWidget);
      expect(find.byKey(ValueKey('card-${id('Beta')}')), findsNothing);
      await write(tester, 'browser-search', '');

      await tap(tester, 'card-select-${id('Alpha')}');
      await tap(tester, 'browser-suspend');
      expect(await tester.runAsync(() => cards.dueCount(now: now, source: lecture)), 1);
      expect(find.textContaining('Suspended'), findsOneWidget);
      await tap(tester, 'browser-suspend');
      expect(await tester.runAsync(() => cards.dueCount(now: now, source: lecture)), 2);
      await tap(tester, 'browser-select-all');
      expect(find.text('3 selected'), findsOneWidget);
      expect(find.byKey(const ValueKey('browser-move')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap(tester, 'browser-unselect');

      await tap(tester, 'card-menu-${id('Orphan')}');
      await tap(tester, 'card-move');
      await write(tester, 'move-deck-name', 'Rescued');
      await tap(tester, 'move-deck-confirm');
      expect(find.textContaining('Rescued'), findsOneWidget);

      await tap(tester, 'card-menu-${id('Beta')}');
      await tap(tester, 'card-delete');
      await tap(tester, 'browser-delete-confirm');
      expect((await read(tester)).map((c) => c.id), isNot(contains(id('Beta'))));

      await tap(tester, 'card-menu-${id('Alpha')}');
      await tap(tester, 'card-open');
      expect(opened, [(lecture, 2)]);
      // the hub shows the moved card under its deck
      expect(find.text('Rescued'), findsOneWidget);
      expect(find.byKey(const ValueKey('deck-deleted-notes')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('thousands of cards: only the lines on screen are built', (tester) async {
    size(tester, 400);
    await data(tester, () async {
      await cards.addAll('gone', [for (var i = 0; i < 5000; i++) Flashcard('Question $i', 'Answer')], now: now);
    });
    await hubCards(tester);
    await tap(tester, 'deck-deleted-notes');
    expect(find.byType(Checkbox).evaluate().length, lessThan(30));
    await tester.drag(find.byKey(const ValueKey('browser-list')), const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a suspended card is left out of a round of review', (tester) async {
    size(tester, 400);
    await data(tester, () async {
      await cards.addAll('n', const [Flashcard('Q', 'A')], now: now);
      await cards.setSuspended([(await cards.all()).single.id], true);
    });
    await tester.pumpWidget(MaterialApp(home: ReviewScreen(cards: cards, clock: () => now)));
    await settle(tester);
    expect(find.byKey(const ValueKey('review-done')), findsOneWidget);
  });
}
