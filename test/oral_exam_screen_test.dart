import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/review/quiz_generate.dart' show QuizModel;
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/oral_exam_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  Finder key(String k) => find.byKey(ValueKey(k));

  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(done(), isTrue, reason: 'waited too long');
    await tester.pumpAndSettle();
  }

  /// Scrolls to [k] and taps it.
  Future<void> tap(WidgetTester tester, String k) async {
    if (key(k).evaluate().isEmpty) await tester.scrollUntilVisible(key(k), 150, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(key(k));
    await tester.pumpAndSettle();
    await tester.tap(key(k));
    await tester.pump();
  }

  /// A note with one definition, and the exam on it, begun, on a narrow phone with large text.
  Future<({Database db, CardRepository cards})> begin(WidgetTester tester, {QuizModel? model}) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('oral_screen_');
    addTearDown(() => deleteTreeSync(dir));
    late Database db;
    late NoteRepository repository;
    late CardRepository cards;
    await tester.runAsync(() async {
      db = await AppDatabase.open(path: '${dir.path}/notes.db');
      repository = NoteRepository(db);
      cards = CardRepository(db);
      await repository.createNote(title: 'Linear algebra', id: 'n1');
      await repository.saveNote(NoteData(id: 'n1', title: 'Linear algebra', textBoxes: {
        0: [TextBoxWidgetModel(id: 't', position: Offset.zero, size: const Size(300, 100), initialText: 'Rank: the number of independent columns of a matrix.')],
      }));
    });
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.6)), child: child!),
      home: OralExamScreen(host: OralExamHost(repository: repository, cards: cards, model: model), notes: const [(id: 'n1', title: 'Linear algebra')]),
    ));
    await tap(tester, 'oral-start');
    await until(tester, () => key('oral-prompt').evaluate().isNotEmpty);
    return (db: db, cards: cards);
  }

  Future<void> close(WidgetTester tester, Database db) async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => db.close());
  }

  testWidgets('with a model: answer, points, a follow-up, the summary and a card of what was missed', (tester) async {
    final replies = ['SAID: columns\nMISSING: independence\nFOLLOWUP: Which columns count?', 'SAID: columns\nMISSING: independence'];
    final s = await begin(tester, model: (p, {maxTokens = 900, cancel}) async => replies.removeAt(0));

    await tester.enterText(key('oral-field'), 'The number of columns.');
    await tester.pump();
    await tap(tester, 'oral-check');
    await until(tester, () => key('oral-follow-up').evaluate().isNotEmpty);
    expect(find.textContaining('Missing: independence'), findsWidgets);
    await tap(tester, 'oral-field');
    await tester.enterText(key('oral-field'), 'All of them.');
    await tester.pump();
    await tap(tester, 'oral-check');
    await until(tester, () => replies.isEmpty && key('oral-stop').evaluate().isEmpty && key('oral-field').evaluate().isEmpty);
    await tap(tester, 'oral-next');
    await until(tester, () => key('oral-summary').evaluate().isNotEmpty);
    await tap(tester, 'oral-make-cards');
    await until(tester, () => key('oral-cards-made').evaluate().isNotEmpty);
    expect((await tester.runAsync(() => s.cards.all()))!.length, 1);
    await close(tester, s.db);
  });

  testWidgets('without a model: compare with the note, mark, and go on', (tester) async {
    final s = await begin(tester);
    await tap(tester, 'oral-check');
    await until(tester, () => key('oral-check').evaluate().isEmpty);
    await tap(tester, 'oral-self-half');
    await tester.pumpAndSettle();
    await tap(tester, 'oral-next');
    await until(tester, () => key('oral-summary').evaluate().isNotEmpty);
    expect(find.text('You marked it half right.'), findsOneWidget);
    await close(tester, s.db);
  });

  testWidgets('an exam without a model, on a narrow phone with large text', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('oral_screen_');
    addTearDown(() => deleteTreeSync(dir));
    late Database db;
    late NoteRepository repository;
    await tester.runAsync(() async {
      db = await AppDatabase.open(path: '${dir.path}/notes.db');
      repository = NoteRepository(db);
      await repository.createNote(title: 'Linear algebra: rank of a matrix', id: 'n1');
    });
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.8)), child: child!),
      home: OralExamScreen(host: OralExamHost(repository: repository), notes: const [(id: 'n1', title: 'Linear algebra: rank of a matrix')]),
    ));
    await tester.scrollUntilVisible(find.byKey(const ValueKey('oral-minutes-5')), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.byKey(const ValueKey('oral-minutes-5')));
    await tester.pump();
    await tester.scrollUntilVisible(find.byKey(const ValueKey('oral-start')), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.byKey(const ValueKey('oral-start')));
    for (var i = 0; i < 50 && find.byKey(const ValueKey('oral-problem')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    // (an empty note gives nothing to ask)
    expect(find.byKey(const ValueKey('oral-problem')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => db.close());
  });
}
