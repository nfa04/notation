import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/review/quiz.dart';
import 'package:notes/review/weekly_review_service.dart';
import 'package:notes/screens/learning_hub.dart';
import 'package:notes/screens/quiz_launch.dart';
import 'package:notes/screens/quiz_runner.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Provider extends ChangeNotifier implements TextModelProvider {
  _Provider(this.answer);
  final String answer;
  @override
  String get id => 'fake';
  @override
  ProviderState get state => ProviderState.ready;
  @override
  String? get reason => null;
  @override
  String get label => 'Fake';
  @override
  String get description => 'A stand-in.';
  @override
  Future<void> prepare() async {}
  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async => answer;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository notes;
  late CardRepository cards;
  late TaskRepository tasks;
  late QuizRepository quizzes;
  final now = DateTime(2026, 6, 1, 8);

  Future<void> data(WidgetTester tester, Future<void> Function() fill) => tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        for (final t in ['settings', 'tasks', 'review_cards', 'review_log', 'notes', 'folders', 'note_ai', 'learning_items', 'mastery_log']) {
          await db.delete(t);
        }
        notes = NoteRepository(db);
        cards = CardRepository(db, settings: SettingsRepository(db));
        tasks = TaskRepository(db);
        quizzes = QuizRepository(LearningRepository(db));
        await fill();
      });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final f = find.byKey(ValueKey(key));
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
  }

  void size(WidgetTester tester) {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  WeeklyReviewService review() => WeeklyReviewService(repository: notes, tasks: tasks, clock: () => now);

  group('the weekly review', () {
    testWidgets('is a card of the Today tab that opens the review', (tester) async {
      size(tester);
      await data(tester, () async {});
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, review: review(), onOpenNote: (_) {}, clock: () => now)));
      await settle(tester);
      expect(find.byKey(const ValueKey('hub-week')), findsOneWidget);
      await tap(tester, 'hub-weekly-review');
      expect(find.byKey(const ValueKey('review-week')), findsOneWidget);
    });

    testWidgets('opens at once when the hub is asked to show it, and is not offered without a service', (tester) async {
      size(tester);
      await data(tester, () async {});
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, review: review(), onOpenNote: (_) {}, showReview: true, clock: () => now)));
      await settle(tester);
      expect(find.byKey(const ValueKey('review-week')), findsOneWidget);
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, clock: () => now)));
      await settle(tester);
      expect(find.byKey(const ValueKey('hub-week')), findsNothing);
    });
  });

  group('one quiz path', () {
    testWidgets('the Quizzes tab and the shared launcher open the same runner', (tester) async {
      size(tester);
      late String id;
      await data(tester, () async {
        id = await quizzes.create(name: 'Cells', origin: Quiz.fromNote);
        await quizzes.addQuestion(id, const QuizItem(id: '', type: QuizType.choice, prompt: 'ATP?', options: ['A', 'B'], correct: [0]));
      });
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, clock: () => now)));
      await settle(tester);
      await tap(tester, 'hub-tab-quizzes');
      await tap(tester, 'hub-saved-$id');
      expect(find.byType(QuizRunnerScreen), findsOneWidget);
      Navigator.of(tester.element(find.byType(QuizRunnerScreen))).pop();
      await settle(tester);
      expect(find.byType(QuizRunnerScreen), findsNothing);

      late BuildContext context;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
        context = c;
        return const SizedBox();
      })));
      pushQuizRunner(context, quizzes: quizzes, quizId: id);
      await settle(tester);
      expect(find.byType(QuizRunnerScreen), findsOneWidget);
    });
  });

  group('make cards from a note', () {
    Future<String> note(WidgetTester tester) async {
      late String id;
      await tester.runAsync(() async {
        id = await notes.createNote(title: 'Mitochondria');
        await notes.database.update('notes', {'document_text': 'The mitochondrion makes most of the ATP of a cell. ' * 3}, where: 'id = ?', whereArgs: [id]);
      });
      return id;
    }

    testWidgets('without the assistant it says so and offers the card editor', (tester) async {
      size(tester);
      await data(tester, () async {});
      await note(tester);
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, clock: () => now)));
      await settle(tester);
      await tap(tester, 'hub-tab-cards');
      await tap(tester, 'hub-new-cards');
      await tap(tester, 'hub-cards-from-note');
      expect(find.byKey(const ValueKey('note-picker-search')), findsOneWidget);
      await tester.tap(find.text('Mitochondria'));
      await settle(tester);
      expect(find.text('Making cards needs the assistant'), findsOneWidget);
      await tap(tester, 'make-cards-by-hand');
      expect(find.byKey(const ValueKey('card-editor-kind')), findsOneWidget);
    });

    testWidgets('with the assistant the cards are written and kept for the note', (tester) async {
      size(tester);
      late String id;
      await data(tester, () async {});
      id = await note(tester);
      final ai = AiService(providers: [_Provider('Q: What makes ATP?\nA: The mitochondrion\n\nQ: Where?\nA: In the cell')]);
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, ai: ai, clock: () => now)));
      await settle(tester);
      await tap(tester, 'hub-tab-cards');
      await tap(tester, 'hub-new-cards');
      await tap(tester, 'hub-cards-from-note');
      await tester.tap(find.text('Mitochondria'));
      await settle(tester);
      expect(find.text('Making cards needs the assistant'), findsNothing);
      final kept = await tester.runAsync(() => cards.due(now: DateTime(9999), source: id, allNew: true));
      expect(kept, hasLength(2));
    });
  });
}
