import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/l10n/language.dart';
import 'package:notes/review/study_generate.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/screens/study_now.dart';
import 'package:notes/screens/study_plan_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _document = '# Cells\nA cell is the unit of life and has a membrane around it.\n\n# Genetics\nGenes are made of DNA and are passed on to children.\n\n# Evolution\nSpecies change over many generations by selection.\n';

void main() {
  setUpAll(AppDatabase.initFfi);
  tearDown(() => AppLanguage.instance = AppLanguage.inMemory());

  late NoteRepository notes;
  late CardRepository cards;
  late StudyPlanner planner;
  late String noteId, lockedId;
  var now = DateTime(2026, 6, 1, 8);

  Future<void> real(WidgetTester tester, [int times = 6]) async {
    for (var i = 0; i < times; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Finder key(String k) => find.byKey(ValueKey(k));
  String? shown(WidgetTester tester, String k) => tester.widget<Text>(find.descendant(of: key(k), matching: find.byType(Text), matchRoot: true).first).data;
  bool has(String k) => key(k).evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await real(tester, 1);
    }
    expect(done(), isTrue, reason: 'waited too long');
    await real(tester, 2);
  }

  /// Two notes (one locked) and a screen with a button that opens Study now for both.
  Future<void> setUpScreen(WidgetTester tester, {Size size = const Size(900, 1000), int pdfPages = 0, bool withPlanSummary = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    now = DateTime(2026, 6, 1, 8);
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      for (final t in ['settings', 'tasks', 'review_cards', 'notes', 'learning_items']) {
        await db.delete(t);
      }
      notes = NoteRepository(db);
      cards = CardRepository(db);
      noteId = await notes.createNote(title: 'Biology notes');
      await notes.saveNote(NoteData(id: noteId, title: 'Biology notes', documentText: pdfPages > 0 ? '' : _document));
      lockedId = await notes.createNote(title: 'Secret diary');
      await notes.saveNote(NoteData(id: lockedId, title: 'Secret diary', documentText: _document));
      await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [lockedId]);
      await cards.addAll(noteId, [for (var i = 0; i < 4; i++) Flashcard('Question $i?', 'Answer $i')], now: now);
      planner = StudyPlanner(SettingsRepository(db), cards, TaskRepository(db),
          readNote: (id) async => NoteShape(
                noteId: id,
                title: id == noteId ? 'Biology notes' : 'Secret diary',
                documentText: pdfPages > 0 ? '' : _document,
                pdfPages: id == noteId ? pdfPages : 0,
              ),
          now: () => now)
        ..noteRepository = notes;
      await planner.load();
      if (withPlanSummary) {
        final units = await planner.unitsOf(noteId);
        final draft = planner.draft(name: 'Existing Bio plan', exam: DateTime(2026, 6, 15)).copyWith(
          units: units,
          material: {
            for (final u in units) u.id: UnitMaterial(points: ['Shared summary point for ${u.title}.'], cards: 1),
          },
        );
        await planner.approve(await planner.propose(draft));
      }
    });
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => openStudyNow(context, planner: planner, repository: notes, cards: cards, noteIds: [noteId, lockedId], clock: () => now),
            child: const Text('go'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    await tester.pump();
    await until(tester, () => has('study-now-start'));
    await tester.pumpAndSettle();
  }

  Future<void> goThrough(WidgetTester tester) async {
    await tester.tap(key('study-now-start'));
    await tester.pump();
    await until(tester, () => has('guided-next'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 8 && has('guided-next'); i++) {
      await tester.tap(key('guided-next'));
      await tester.pump();
      await real(tester, 3);
      await tester.pumpAndSettle();
    }
    await until(tester, () => has('study-now-done'));
  }

  testWidgets('the parts of the note are ticked, the minutes follow the ticks, and a locked note is not offered', (tester) async {
    await setUpScreen(tester);
    expect(key('study-now-note-$noteId'), findsOneWidget);
    expect(key('study-now-note-$lockedId'), findsNothing);
    expect(find.text('Secret diary'), findsNothing);
    final units = await tester.runAsync(() => planner.unitsOf(noteId)) ?? [];
    expect(units.length, 3);
    for (final u in units) {
      expect(tester.widget<CheckboxListTile>(key('study-now-unit-${u.id}')).value, isTrue);
    }
    final all = shown(tester, 'study-now-minutes')!;
    await tester.tap(key('study-now-unit-${units.first.id}'));
    await tester.pump();
    expect(shown(tester, 'study-now-minutes'), isNot(all));
    for (final u in units.skip(1)) {
      await tester.tap(key('study-now-unit-${u.id}'));
    }
    await tester.pump();
    expect(tester.widget<FilledButton>(key('study-now-start')).onPressed, isNull, reason: 'nothing ticked: nothing to start');
    expect(planner.plans, isEmpty);

    // the note picker offers the notes that are not locked
    await tester.tap(key('study-now-remove-$noteId'));
    await tester.pump();
    await tester.tap(key('study-now-add'));
    await tester.pumpAndSettle();
    expect(key('pick-note-$noteId'), findsOneWidget);
    expect(key('pick-note-$lockedId'), findsNothing);
    await tester.tap(key('pick-note-$noteId'));
    await until(tester, () => has('study-now-note-$noteId'));
    await tester.pumpAndSettle();
    expect(key('study-now-note-$noteId'), findsOneWidget);
  });

  testWidgets('a whole session from Study now ends with minutes and what was gone through, and stores nothing', (tester) async {
    await setUpScreen(tester);
    await tester.tap(key('study-now-start'));
    await tester.pump();
    await until(tester, () => has('guided-next'));
    await tester.pumpAndSettle();
    expect(planner.running, isNull, reason: 'no plan: the planner keeps nothing of it');
    await tester.tap(key('guided-next'));
    await tester.pump();
    await real(tester, 3);
    await tester.pumpAndSettle();
    now = now.add(const Duration(minutes: 3));
    await tester.pump(const Duration(seconds: 1));
    for (var i = 0; i < 8 && has('guided-next'); i++) {
      await tester.tap(key('guided-next'));
      await tester.pump();
      await real(tester, 3);
      await tester.pumpAndSettle();
    }
    await until(tester, () => has('study-now-done'));
    expect(shown(tester, 'study-now-done-minutes'), contains('3 minutes'));
    expect(find.text('• Cells'), findsOneWidget);
    expect(planner.plans, isEmpty);
    expect(planner.running, isNull);
    await tester.tap(key('study-now-done-close'));
    await tester.pumpAndSettle();
    expect(find.text('go'), findsOneWidget, reason: 'back where it began');
  });

  testWidgets('the set-up and the end fit a screen 320 wide', (tester) async {
    await setUpScreen(tester, size: const Size(320, 640));
    expect(tester.takeException(), isNull);
    await goThrough(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('selecting a non-default routine passes it to GuidedSession', (tester) async {
    await setUpScreen(tester);
    await tester.ensureVisible(key('study-routine'));
    await tester.tap(key('study-routine'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Quick review').last);
    await tester.pumpAndSettle();

    await tester.tap(key('study-now-start'));
    await tester.pump();
    await until(tester, () => has('guided-step-name'));
    await tester.pumpAndSettle();
    expect(shown(tester, 'guided-step-name'), endsWith('Flashcards'));
  });

  testWidgets('changing the pace slider updates study-now-minutes live on a PDF note', (tester) async {
    await setUpScreen(tester, pdfPages: 6);
    expect(key('study-now-pace'), findsOneWidget);
    final before = shown(tester, 'study-now-minutes')!;
    final slider = tester.widget<Slider>(key('study-now-pace-slider'));
    slider.onChanged!(4.0);
    await tester.pump();
    final after = shown(tester, 'study-now-minutes')!;
    expect(after, isNot(before));
    expect(after, contains('24 minutes'));
    await real(tester, 3);
    final saved = await tester.runAsync(() => notes.settings.get('study_minutes_per_page'));
    expect(saved, '4.0');
  });

  testWidgets('a time given for a note is shared over its parts and stays when the pace changes', (tester) async {
    await setUpScreen(tester, size: const Size(320, 640), pdfPages: 40); // (three parts)
    await tester.ensureVisible(key('study-now-time-$noteId'));
    await tester.tap(key('study-now-time-$noteId'));
    await tester.pumpAndSettle();
    await tester.tap(key('total-quick-60'));
    await tester.pump();
    await tester.tap(key('total-save'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(shown(tester, 'study-now-minutes'), contains('60 minutes'));
    // a part left out takes its 20 minutes with it
    await tester.ensureVisible(key('study-now-unit-$noteId#0'));
    await tester.tap(key('study-now-unit-$noteId#0'));
    await tester.pump();
    expect(shown(tester, 'study-now-minutes'), contains('40 minutes'));
    await tester.scrollUntilVisible(key('study-now-pace-slider'), 100, scrollable: find.descendant(of: key('study-now-list'), matching: find.byType(Scrollable)).first);
    tester.widget<Slider>(key('study-now-pace-slider')).onChanged!(4.0);
    await real(tester, 3);
    expect(shown(tester, 'study-now-minutes'), contains('40 minutes'));
  });

  testWidgets('a summary from an existing study plan is visible in Overview', (tester) async {
    await setUpScreen(tester, withPlanSummary: true);
    await tester.tap(key('study-now-start'));
    await tester.pump();
    await until(tester, () => has('guided-next'));
    await tester.pumpAndSettle();
    await tester.tap(key('guided-next'));
    await tester.pump();
    await until(tester, () => has('guided-step-name') && shown(tester, 'guided-step-name')!.endsWith('Overview'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Shared summary point for Cells.'), findsOneWidget);
  });

  testWidgets('tapping study-now-bundle opens StudyPlanSetup', (tester) async {
    await setUpScreen(tester);
    await tester.ensureVisible(key('study-now-bundle'));
    await tester.tap(key('study-now-bundle'));
    await tester.pump();
    await until(tester, () => find.byType(StudyPlanSetup).evaluate().isNotEmpty);
    expect(find.byType(StudyPlanSetup), findsOneWidget);
  });
}
