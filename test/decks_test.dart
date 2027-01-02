import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/review/course.dart';
import 'package:notes/screens/learning_hub.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'devicesync/harness.dart';
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  final now = DateTime(2030, 6, 1, 8);

  group('decks', () {
    late Database db;
    late CardRepository cards;

    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      for (final t in ['review_cards', 'review_log', 'card_meta', 'learning_items', 'sync_tombstones']) {
        await db.delete(t);
      }
      cards = CardRepository(db);
    });

    Future<List<String>> make(String source, int n) async => [for (var i = 0; i < n; i++) await cards.createCard(source, '$source $i', 'a', now: now)];

    test('cards move between a note, a deck made by hand and back, and keep their source', () async {
      final note = await make('note1', 3);
      final deck = 'hand:${await cards.handDeck('Mine')}';
      await cards.moveCards(note.take(2), deck);
      expect(await cards.deckCounts(), {'note1': 1, deck: 2});
      expect((await cards.all(source: 'note1')).length, 3, reason: 'mastery and plans still see them under the note');
      expect((await cards.due(now: now, decks: {deck})).map((c) => c.id), unorderedEquals(note.take(2)));
      await cards.moveCards([note.first], 'note1');
      expect(await cards.deckCounts(), {'note1': 2, deck: 1});
      expect((await cards.learning.cardMeta(note.first))!.deckId, isNull);
      // a card of a deck made by hand goes into the deck of a note
      final own = await make(deck, 1);
      await cards.moveCards(own, 'note1');
      expect((await cards.deckCounts())['note1'], 3);
      expect((await cards.due(now: now, sources: {deck})).map((c) => c.id), own);
    });

    test('the new cards of a day are counted per deck, also when its cards come from several sources', () async {
      await cards.createCard('note1', 'x', 'a', now: now);
      final a = await make('a', 20), b = await make('b', 20);
      final deck = 'hand:${await cards.handDeck('Both')}';
      await cards.moveCards([...a, ...b], deck);
      final limited = CardRepository(db, settings: SettingsRepository(db));
      await limited.setNewPerDay(10);
      expect((await limited.due(now: now, decks: {deck})).length, 10);
      expect((await limited.due(now: now, sources: {'a', 'b'})).length, 10, reason: 'one deck, one share');
      expect(await limited.dueCount(now: now), 11);
      expect(await limited.newWaiting(now: now, decks: {deck}), 30);
      for (final c in await limited.due(now: now, decks: {deck}, limit: 4)) {
        await limited.review(c, Recall.good, now: now);
      }
      expect(await limited.dueCount(now: now, decks: {deck}), 6);
    });

    test('merging leaves one deck; deleting a deck takes what is in it now, with tombstones', () async {
      final note = await make('note1', 2);
      final one = 'hand:${await cards.handDeck('One')}';
      final two = 'hand:${await cards.handDeck('Two')}';
      final own = await make(one, 2);
      await cards.mergeDecks(one, two);
      expect(await cards.handDecks(), {two.substring(5): 'Two'});
      expect(await cards.deckCounts(), {'note1': 2, two: 2});
      await cards.moveCards([note.first], two);
      await cards.deleteDeck(two);
      expect((await cards.all()).map((c) => c.id), [note.last]);
      expect((await db.query('sync_tombstones')).map((r) => r['id']), unorderedEquals([...own, note.first]));
      expect(await cards.handDecks(), isEmpty);
    });

    test('the deck of a note gets a row only when it is renamed or given a course', () async {
      await make('note1', 1);
      expect(await cards.decks(), isEmpty);
      await cards.renameDeck('note1', 'Cells');
      await cards.setDeckCourse('note1', 'folder1');
      var info = (await cards.decks())['note1']!;
      expect([info.name, info.course], ['Cells', 'folder1']);
      await cards.setDeckCourse('note1', null);
      info = (await cards.decks())['note1']!;
      expect([info.name, info.course], ['Cells', null]);
      expect(await cards.handDecks(), isEmpty);
    });

    test('a card whose deck row was removed shows under its source again', () async {
      final note = await make('note1', 1);
      final deck = await cards.handDeck('Gone');
      await cards.moveCards(note, 'hand:$deck');
      await cards.learning.remove(deck);
      expect(await cards.deckCounts(), {'note1': 1});
      expect(await cards.dueCount(now: now, source: 'note1'), 1);
    });
  });

  test('moves, renames and a deck deleted while a card is moved into it reach the other device, losing none', () async {
    final root = await Directory.systemTemp.createTemp('decksync_');
    final secret = SyncSecret.create(Random(7));
    final room = (await secret.roomKeys()).room;
    final a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    final b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
    addTearDown(() async {
      await a.db.close();
      await b.db.close();
      await deleteTree(root);
    });
    for (final d in [a, b]) {
      for (final other in [a, b]) {
        await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
      }
    }
    Future<void> meet() async {
      final (c1, c2) = await pipe();
      final r = await Future.wait([a.session(c1, secret, room).run(), b.session(c2, secret, room).run()]);
      expect(r[0].ok && r[1].ok, isTrue, reason: '${r[0].problem} ${r[1].problem}');
    }

    final ca = CardRepository(a.db), cb = CardRepository(b.db);
    final one = await ca.createCard('note1', 'one', 'a');
    final two = await ca.createCard('note1', 'two', 'b');
    final deck = 'hand:${await ca.handDeck('Exam')}';
    await ca.moveCards([one], deck);
    await ca.renameDeck('note1', 'Cells');
    await meet();
    expect(await cb.deckCounts(), {'note1': 1, deck: 1});
    expect((await cb.decks())['note1']!.name, 'Cells');
    expect((await cb.handDecks()).values, ['Exam']);

    // one device deletes the deck while the other moves a card into it
    await ca.deleteDeck(deck);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await cb.moveCards([two], deck);
    await meet();
    await meet();
    for (final c in [ca, cb]) {
      expect((await c.all()).map((x) => x.id), [two]);
      expect(await c.deckCounts(), {'note1': 1}, reason: 'the card falls back to the deck of its note');
    }
  });

  group('the hub', () {
    late NoteRepository notes;
    late CardRepository cards;
    late CourseRepository courses;
    late String folder, note;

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

    for (final width in [320.0, 400.0]) {
      testWidgets('a deck is made, filled, renamed, given to a course, merged and deleted at $width px', (tester) async {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.runAsync(() async {
          final db = await AppDatabase.open(path: inMemoryDatabasePath);
          for (final t in ['review_cards', 'review_log', 'card_meta', 'learning_items', 'notes', 'folders', 'settings']) {
            await db.delete(t);
          }
          notes = NoteRepository(db);
          cards = CardRepository(db);
          courses = CourseRepository(SettingsRepository(db));
          folder = await notes.createFolder('Biology');
          await courses.save(Course(folderId: folder));
          note = await notes.createNote(title: 'Lecture');
          await cards.createCard(note, 'q', 'a', now: now);
        });
        await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, courses: courses, clock: () => now)));
        await settle(tester);
        await tap(tester, 'hub-tab-cards');

        await tap(tester, 'hub-new-cards');
        await tap(tester, 'hub-new-deck');
        await write(tester, 'deck-name', 'Terms');
        await tap(tester, 'deck-name-confirm');
        final id = (await tester.runAsync(cards.handDecks))!.keys.single;
        final deck = 'hand:$id';
        expect(find.byKey(ValueKey('deck-$deck')), findsOneWidget, reason: 'an empty deck is listed');

        // the card of the note moves into it, from the browser, which says where it counts
        await tap(tester, 'deck-menu-$note');
        await tap(tester, 'deck-browse-$note');
        final card = (await tester.runAsync(cards.all))!.single;
        await tap(tester, 'card-select-${card.id}');
        await tap(tester, 'browser-move');
        await tap(tester, 'move-deck-Terms');
        expect((await tester.runAsync(cards.deckCounts))!, {deck: 1});
        await tester.pageBack();
        await settle(tester);
        await tap(tester, 'hub-browse-cards');
        expect((tester.widget(find.byKey(ValueKey('card-line-${card.id}'))) as dynamic).data, contains('From Lecture'));
        expect(tester.takeException(), isNull);
        await tester.pageBack();
        await settle(tester);

        await tap(tester, 'deck-menu-$deck');
        await tap(tester, 'deck-rename-$deck');
        await write(tester, 'deck-name', 'Words');
        await tap(tester, 'deck-name-confirm');
        expect(find.text('Words'), findsOneWidget);

        await tap(tester, 'deck-menu-$deck');
        await tap(tester, 'deck-course-$deck');
        await tap(tester, 'deck-course-$folder');
        await tap(tester, 'hub-course-filter');
        await tap(tester, 'hub-filter-$folder');
        expect(find.byKey(ValueKey('deck-$deck')), findsOneWidget, reason: 'a deck made by hand shows under its course');
        await tap(tester, 'hub-tab-today');
        expect(find.byKey(const ValueKey('hub-due')), findsOneWidget);
        await tap(tester, 'hub-tab-cards');
        await tap(tester, 'hub-course-filter');
        await tap(tester, 'hub-filter-all');

        await tap(tester, 'hub-new-cards');
        await tap(tester, 'hub-new-deck');
        await write(tester, 'deck-name', 'words');
        expect(find.text('There is a deck with this name already'), findsOneWidget);
        await write(tester, 'deck-name', 'Rest');
        await tap(tester, 'deck-name-confirm');
        await tap(tester, 'deck-menu-$deck');
        await tap(tester, 'deck-merge-$deck');
        expect(tester.takeException(), isNull);
        await tap(tester, 'move-deck-Rest');
        final rest = 'hand:${(await tester.runAsync(cards.handDecks))!.keys.single}';
        expect((await tester.runAsync(cards.deckCounts))!, {rest: 1});

        await tap(tester, 'deck-menu-$rest');
        await tap(tester, 'deck-delete-$rest');
        await tap(tester, 'deck-delete-confirm');
        expect((await tester.runAsync(cards.all))!, isEmpty);
        expect((await tester.runAsync(cards.handDecks))!, isEmpty);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
