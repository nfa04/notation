import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notation_content/audio/sound_marks.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/search/search_query.dart' show InkText;
import 'package:notes/ink/ink_clusters.dart';
import 'package:notes/ink/ink_recognizer.dart';
import 'package:notes/margin/margin_echo_recall.dart';
import 'package:notes/margin/margin_marks.dart';
import 'package:notes/margin/margin_overlay.dart';
import 'package:notes/margin/margin_prefs.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/models/editor_handles.dart';
import 'package:notes/review/mastery.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/quiz.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/margin_settings.dart';
import 'package:notes/screens/practise_page.dart';
import 'package:notes/screens/quiz_runner.dart';
import 'package:notes/screens/review_view.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'question_mark_test.dart' show writtenWord;
import 'support/temp_dir.dart';

/// A reader that is installed and is never needed: what the writing says was read before.
class _Reader extends InkRecognizer {
  @override
  Future<String> recognize(List<DrawingStroke> strokes) async => 'Osmosis: water moves through a membrane';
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

const _typed = 'Osmosis: water moves through a membrane\n\nMeeting at 14:30: bring the printed notes\n\nHomework: read the second chapter again\n\n\$\$E = mc^2\$\$';

void main() {
  setUpAll(AppDatabase.initFfi);

  final at = DateTime.now().subtract(const Duration(days: 2));
  MasteryEntry entry(int page, double score) => MasteryEntry(id: 'm$page$score', noteId: 'n', page: page, at: at, score: score, kind: MasteryEntry.quiz);

  group('recall on the page', () {
    final card = ReviewCard(id: 'c', source: 'n', card: const Flashcard('q', 'a', page: 2), schedule: const CardSchedule().review(Recall.easy, at));
    final index = MasteryIndex.of([card], [entry(0, 0.1), entry(1, 1), entry(2, 0.1)]);

    test('the weakest thing of a page is below the mean of the page', () {
      final now = DateTime.now();
      expect(index.weakestAt(const [Place('n', 2)], now)!, lessThan(index.recallAt(const [Place('n', 2)], now).recall!));
      expect(index.weakestAt(const [Place('n', 9)], now), isNull);
      expect(index.hasEvidence('n'), isTrue);
      expect(index.hasEvidence('other'), isFalse);
    });

    RecallMarks marks({String note = 'n'}) => RecallMarks(noteId: note, pageCount: () => 4, index: () => index, practise: null);

    test('marks and bands match the index; a note with no evidence has neither', () {
      expect(marks().marks().map((m) => m.page), [0, 1, 2]);
      expect(marks().bands().map((b) => (b.page, b.level)).toList()..removeWhere((b) => b.$1 == 1), [(0, 0), (2, 0)]);
      expect(marks().bands().first.label, startsWith('Page 1, weakest spot: '));
      expect(marks(note: 'other').marks(), isEmpty);
      expect(marks(note: 'other').bands(), isEmpty);
    });

    test('the band is off until turned on, goes with the kind, and the quiet preset keeps the weak ones', () {
      final registry = MarginRegistry()..register(marks());
      expect(registry.bands(MarginPrefs.standard), isEmpty);
      expect(registry.bands(const MarginPrefs(band: true)), hasLength(3));
      expect(registry.bands(const MarginPrefs(band: true, off: {'recall'})), isEmpty);
      expect(registry.bands(const MarginPrefs(band: true, quiet: true)).map((b) => b.level).toSet(), {0});
      const p = MarginPrefs(band: true);
      expect(MarginPrefs.parse(p.encode()), p);
      expect(MarginPrefs.parse(MarginPrefs.standard.encode()).band, isFalse);
    });

    testWidgets('the band is drawn at the left edge of its page with a label for a screen reader, and the dots differ in shape', (tester) async {
      final model = MarginModel(MarginRegistry()..register(marks()), prefs: const MarginPrefs(band: true));
      addTearDown(model.dispose);
      model.refresh();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MarginOverlay(
            model: model,
            view: ValueNotifier(0),
            snapshot: () => MarginSnapshot(area: const Size(800, 600), scale: 0.5, pageRect: (p) => p < 3 ? Rect.fromLTWH(100, p * 180.0, 400, 170) : null, pages: const [0, 1, 2], rightLimit: 760),
            onLens: () {},
          ),
        ),
      ));
      final band = find.byKey(const ValueKey('margin-band-0'));
      expect(tester.getTopLeft(band).dx, 92);
      expect(tester.getSize(band), const Size(6, 170));
      expect(tester.widget<Semantics>(band).properties.label, contains('weak'));
      expect(find.byKey(const ValueKey('recall-dot-0')), findsWidgets);
      expect(const RecallBandPainter(0, Color(0xFF000000)).shouldRepaint(const RecallBandPainter(1, Color(0xFF000000))), isTrue);
    });

    testWidgets('the band moves with its page when the page is scrolled sideways, without a jump', (tester) async {
      final model = MarginModel(MarginRegistry()..register(marks()), prefs: const MarginPrefs(band: true));
      addTearDown(model.dispose);
      model.refresh();
      final left = ValueNotifier<double>(0);
      addTearDown(left.dispose);
      var room = 40.0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MarginOverlay(
            model: model,
            view: left,
            snapshot: () => MarginSnapshot(area: const Size(800, 600), scale: 1, pageRect: (p) => Rect.fromLTWH(left.value, 0, 1200, 170), pages: const [0], rightLimit: 760, leftRoom: room),
            onLens: () {},
          ),
        ),
      ));
      // room beside the page, none (zoomed wider than the screen), and less than the band hangs out
      for (final (space, out) in [(40.0, 8.0), (0.0, 0.0), (5.0, 5.0)]) {
        room = space;
        for (final x in [40.0, 8.0, 7.0, 0.0, -3.0]) {
          left.value = x;
          await tester.pump();
          expect(tester.getTopLeft(find.byKey(const ValueKey('margin-band-0'), skipOffstage: false)).dx, x - out, reason: 'room $space, page at $x');
        }
      }
    });

    testWidgets('the band follows its page when a bar takes room beside the pages, without a scroll', (tester) async {
      final model = MarginModel(MarginRegistry()..register(marks()), prefs: const MarginPrefs(band: true));
      addTearDown(model.dispose);
      model.refresh();
      final view = ValueNotifier(0), bar = ValueNotifier<double>(0);
      addTearDown(view.dispose);
      addTearDown(bar.dispose);
      var width = 0.0; // measured by the pages at layout, as the editor does
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<double>(
            valueListenable: bar,
            builder: (context, taken, _) => Row(children: [
              SizedBox(width: taken),
              Expanded(
                child: Stack(children: [
                  LayoutBuilder(builder: (context, box) {
                    width = box.maxWidth;
                    return const SizedBox.expand();
                  }),
                  Positioned.fill(
                    child: MarginOverlay(
                      model: model,
                      view: view,
                      snapshot: () => MarginSnapshot(area: Size(width, 600), scale: 0.5, pageRect: (p) => p == 0 ? Rect.fromLTWH((width - 400) / 2, 0, 400, 170) : null, pages: const [0], rightLimit: width - 40),
                      onLens: () {},
                    ),
                  ),
                ]),
              ),
            ]),
          ),
        ),
      ));
      for (final taken in [0.0, 100.0, 0.0]) {
        bar.value = taken;
        await tester.pump();
        await tester.pump(); // (the frame after the one the pages were laid out in)
        expect(tester.getTopLeft(find.byKey(const ValueKey('margin-band-0'))).dx, taken + (800 - taken - 400) / 2 - 8);
      }
    });

    testWidgets('the band is turned on in the settings of the margin', (tester) async {
      late NoteRepository repo;
      await tester.runAsync(() async {
        repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
        await repo.database.delete('settings');
      });
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: MarginSettings(repository: repo)))));
      await tester.pump();
      final switch_ = find.byKey(const ValueKey('margin-setting-band'));
      expect(tester.widget<SwitchListTile>(switch_).value, isFalse);
      await tester.ensureVisible(switch_);
      await tester.pumpAndSettle();
      await tester.tap(switch_);
      await tester.pump();
      final saved = await tester.runAsync(() => repo.settings.get(MarginPrefs.settingKey));
      expect(MarginPrefs.parse(saved).band, isTrue);
    });
  });

  group('in the editor', () {
    late NoteRepository repo;
    late CardRepository cards;
    late AudioRepository audio;
    late QuizRepository quizzes;
    late String id;

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    /// A note with [text] as its written document (or [strokes] that were read as [said]); [lecture]: written while its sound was recorded.
    Future<void> data(WidgetTester tester, {String? text, List<DrawingStroke> strokes = const [], String? said, bool lecture = false}) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('study_pages_')))!;
      addTearDown(() => deleteTree(dir));
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        for (final t in ['settings', 'review_cards', 'review_log', 'card_pictures', 'cited_places', 'learning_items', 'note_audio', 'audio_marks', 'notes']) {
          await db.delete(t);
        }
        repo = NoteRepository(db);
        cards = CardRepository(db, settings: repo.settings);
        audio = AudioRepository(db, root: () async => dir);
        quizzes = QuizRepository(LearningRepository(db));
        await repo.settings.set('index_handwriting', '0');
        await repo.settings.set('pdf_handwriting_text', '0');
        id = await repo.createNote(title: 'Cells');
        final note = (await repo.loadNote(id))!;
        if (strokes.isNotEmpty) note.strokes[0] = [...strokes];
        if (text != null) note.documentText = text;
        await repo.saveNote(note);
        if (said != null) {
          final block = clusterStrokes(0, strokes).first;
          await repo.text.saveInkText(id, [InkText(key: block.key, page: 0, text: said, bounds: block.bounds)], {block.key});
        }
        if (lecture) {
          final sound = await audio.add(id, Uint8List(64), duration: const Duration(seconds: 1));
          await audio.saveMarks(id, sound.id, const [SoundMark('a', 0, 0)]);
        }
      });
    }

    Future<void> open(WidgetTester tester, {bool reader = false}) async {
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, cards: cards, audio: audio, handwriting: reader ? _Reader() : null)));
      await settleEditor(tester);
      await settle(tester);
    }

    final mark = find.byKey(const ValueKey('margin-mark-cards:0'));
    Future<List<ReviewCard>> kept(WidgetTester tester) async => (await tester.runAsync(() => cards.all(source: id)))!;

    Future<void> choose(WidgetTester tester) async {
      await tester.tap(mark);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('margin-cards-choose')));
      await tester.pumpAndSettle();
    }

    testWidgets('a lecture note offers cards; nothing is made without a tap; one taken out does not come back', (tester) async {
      await data(tester, text: _typed, lecture: true);
      await open(tester);
      expect(mark, findsOneWidget);
      expect(await kept(tester), isEmpty);
      await choose(tester);
      expect(find.byKey(const ValueKey('card-offer')), findsOneWidget);
      expect(find.text('1 definition and 1 formula look worth a card'), findsWidgets);
      expect(find.byKey(const ValueKey('card-offer-2')), findsNothing, reason: 'the time and the homework are no definitions');
      expect(await kept(tester), isEmpty);
      await tester.tap(find.byKey(const ValueKey('card-offer-1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('card-offer-make')));
      await settle(tester);
      final made = await kept(tester);
      expect(made.map((c) => (c.card.front, c.card.page)), [('Osmosis', 0)]);
      expect(mark, findsNothing);
      await closeEditor(tester);
      await open(tester);
      expect(mark, findsNothing);
      await closeEditor(tester);
    });

    testWidgets('an offer put away stays away, but "Cards from definitions and formulas" still lists it', (tester) async {
      await data(tester, text: _typed, lecture: true);
      await open(tester);
      await tester.tap(mark);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('margin-cards-away')));
      await settle(tester);
      expect(mark, findsNothing);
      await closeEditor(tester);
      await open(tester);
      expect(mark, findsNothing);
      await tester.tap(find.byKey(const ValueKey('pages-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cards-from-note')));
      await settle(tester);
      expect(find.byKey(const ValueKey('card-offer')), findsOneWidget);
      expect(await kept(tester), isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await closeEditor(tester);
    });

    testWidgets('a note that is no lecture note has no offer, and nothing to say when it is left', (tester) async {
      await data(tester, text: _typed);
      await open(tester);
      expect(mark, findsNothing);
      expect((tester.state(find.byType(FixedPageNoteEditor)) as CardOfferOnLeave).cardOfferOnLeave(), isNull);
      await closeEditor(tester);
    });

    testWidgets('leaving a lecture note says what looks worth a card, once', (tester) async {
      await data(tester, text: _typed, lecture: true);
      await open(tester);
      final editor = tester.state(find.byType(FixedPageNoteEditor)) as CardOfferOnLeave;
      expect(await tester.runAsync(() => editor.cardOfferOnLeave()!), '1 definition and 1 formula look worth a card');
      expect(await tester.runAsync(() => editor.cardOfferOnLeave()!), isNull);
      await closeEditor(tester);
    });

    testWidgets('a definition written by hand becomes a picture card of the ink, linked to its place', (tester) async {
      await data(tester, strokes: writtenWord(const Offset(150, 300)), said: 'Osmosis: water moves through a membrane', lecture: true);
      await open(tester, reader: true);
      expect(mark, findsOneWidget);
      await choose(tester);
      await tester.tap(find.byKey(const ValueKey('card-offer-make')));
      for (var i = 0; i < 20 && find.byKey(const ValueKey('cards-made')).evaluate().isEmpty; i++) {
        await settle(tester);
      }
      final card = (await kept(tester)).single.card;
      final region = RegionCard.of(card)!;
      expect((card.front, region.reverse, region.note, region.page), ('Osmosis', true, id, 0));
      expect(await tester.runAsync(() => cards.picture(region.picture)), isNotNull);
      expect((await tester.runAsync(() => repo.cited.citing(id)))!.single.place.strokeIds, isNotEmpty);
      await settle(tester);
      expect(mark, findsNothing, reason: 'it has a card now');
      await closeEditor(tester);
    });

    Future<void> practise(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('pages-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('practise-page')));
      await settle(tester);
    }

    testWidgets('"Practise this page" with nothing says so', (tester) async {
      await data(tester, text: 'Some text');
      await open(tester);
      await practise(tester);
      expect(find.byKey(const ValueKey('practise-nothing')), findsOneWidget);
      expect(find.byType(ReviewScreen), findsNothing);
      await closeEditor(tester);
    });

    testWidgets('"Practise this page" reviews the cards of the page', (tester) async {
      await data(tester, text: 'Some text');
      await tester.runAsync(() => cards.addAll(id, const [Flashcard('Q here', 'A', page: 0), Flashcard('Q there', 'A', page: 5)]));
      await open(tester);
      await practise(tester);
      final review = tester.widget<ReviewScreen>(find.byType(ReviewScreen));
      expect(review.cardIds, {CardRepository.idOf(id, 'Q here')});
      await closeEditor(tester);
    });

    testWidgets('"Practise this page" asks the saved questions of the page, each once', (tester) async {
      await data(tester, text: 'Some text');
      await tester.runAsync(() async {
        final here = QuizItem(type: QuizType.trueFalse, prompt: 'Water is wet', correct: const [0], noteId: id, page: 0);
        await quizzes.create(name: 'a', questions: [here, QuizItem(type: QuizType.trueFalse, prompt: 'Elsewhere', correct: const [0], noteId: id, page: 3)]);
        await quizzes.create(name: 'b', wrongToCards: false, questions: [here]);
      });
      final found = (await tester.runAsync(() => pageQuestions(quizzes, id, 0)))!;
      expect(found.questions.map((q) => q.prompt), ['Water is wet']);
      await open(tester);
      await practise(tester);
      expect(find.byType(QuizRunnerScreen), findsOneWidget);
      expect(find.text('Question 1 of 1'), findsOneWidget);
      await closeEditor(tester);
    });
  });
}
