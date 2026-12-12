import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/features/feature.dart';
import 'package:notes/ink/ink_recognizer.dart';
import 'package:notes/screens/first_win_screen.dart';
import 'package:notes/l10n/text.dart' as app;
import 'package:notes/templates/first_win.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Model extends DownloadableModel {
  HandwritingStatus _status = HandwritingStatus.notInstalled;
  @override
  HandwritingStatus get status => _status;
  @override
  double get progress => 0;
  @override
  String? get error => null;
  @override
  int get sizeMb => 40;
  @override
  Future<void> load() async {}
  @override
  Future<void> install() async {
    _status = HandwritingStatus.installed;
    notifyListeners();
  }

  @override
  Future<void> remove() async {}
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository notes;
  late CardRepository cards;
  late SettingsRepository settings;
  late FeatureSettings features;
  final opened = <String>[];
  var hubs = 0;

  Future<FirstWinDeps> deps(WidgetTester tester, Set<UseArea> areas, {_Model? handwriting, _Model? math, bool withCards = true}) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    opened.clear();
    hubs = 0;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      for (final t in ['settings', 'review_cards', 'review_log', 'notes', 'folders']) {
        await db.delete(t);
      }
      notes = NoteRepository(db);
      settings = SettingsRepository(db);
      cards = CardRepository(db, settings: settings);
      features = FeatureSettings((k) async => null, (k, v) async {});
      await features.apply(FeaturePresets.basics, areas: areas);
    });
    return FirstWinDeps(features: features, repository: notes, cards: withCards ? cards : null, handwriting: handwriting, math: math, onOpenNote: opened.add, onOpenLearning: () => hubs++);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  test('every use has its example note and three steps', () async {
    for (final area in UseArea.values) {
      final win = firstWinFor(area);
      expect(win.steps, hasLength(3), reason: area.name);
      expect({for (final s in win.steps) s.id}, hasLength(3), reason: 'the steps of ${area.name} are told apart');
      expect(win.noteTitle, contains(area.shortTitle));
      expect(win.steps.first.action, FirstWinAction.openNote, reason: area.name);
    }
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    final repo = NoteRepository(db);
    for (final area in UseArea.values) {
      final win = firstWinFor(area);
      final id = await repo.createNote(title: win.noteTitle);
      final note = (await repo.loadNote(id))!;
      fillFirstWinNote(note, win);
      expect(note.documentText, contains(win.noteTitle));
      expect(note.documentText, contains(win.intro));
      final line = win.exampleLine;
      if (line != null) expect(note.documentText, contains(line), reason: area.name);
    }
    // the maths note shows what the checker makes of the lines
    final maths = firstWinFor(UseArea.maths);
    final note = (await repo.loadNote(await repo.createNote(title: 'm')))!;
    fillFirstWinNote(note, maths);
    expect(note.documentText, contains('> 3x = 9'));
  });

  testWidgets('the offer comes once for each chosen use, and skipping it is final', (tester) async {
    final d = await deps(tester, {UseArea.maths, UseArea.sciences});
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: FirstWinOffer(deps: d))));
    await settle(tester);
    expect(find.byKey(const ValueKey('first-win-offer')), findsOneWidget);
    expect(find.textContaining('Maths'), findsWidgets, reason: 'the first use of the list is offered first');

    await tester.tap(find.byKey(const ValueKey('first-win-skip')));
    await settle(tester);
    // (the next chosen use is offered; maths never again)
    expect(find.byKey(const ValueKey('first-win-offer')), findsOneWidget);
    expect(find.textContaining('Sciences'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('first-win-skip')));
    await settle(tester);
    expect(find.byKey(const ValueKey('first-win-offer')), findsNothing);

    // a new start of the screen offers nothing: both were seen
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: FirstWinOffer(deps: d))));
    await settle(tester);
    expect(find.byKey(const ValueKey('first-win-offer')), findsNothing);
    final done = await tester.runAsync(() => d.store.done());
    expect(done, {UseArea.maths, UseArea.sciences});
  });

  testWidgets('no use chosen: nothing is offered', (tester) async {
    final d = await deps(tester, {});
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: FirstWinOffer(deps: d))));
    await settle(tester);
    expect(find.byKey(const ValueKey('first-win-offer')), findsNothing);
  });

  testWidgets('study steps: the line becomes a card, the review opens the hub, finishing ends the offer', (tester) async {
    final d = await deps(tester, {UseArea.sciences});
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: FirstWinOffer(deps: d))));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('first-win-start')));
    await settle(tester);
    expect(find.byKey(const ValueKey('first-win-step-write')), findsOneWidget);
    expect(find.byKey(const ValueKey('first-win-step-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('first-win-step-review')), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('first-win-action-card')));
    await tester.tap(find.byKey(const ValueKey('first-win-action-card')));
    await settle(tester);
    final made = await tester.runAsync(() => cards.all());
    expect(made, hasLength(1));
    expect(made!.single.card.back, contains('Mitochondria'));

    await tester.ensureVisible(find.byKey(const ValueKey('first-win-action-review')));
    await tester.tap(find.byKey(const ValueKey('first-win-action-review')));
    await settle(tester);
    expect(hubs, 1);
    // (the screen closed on the way to the hub; the offer says Continue, as the note is made)
    expect(find.byKey(const ValueKey('first-win-offer')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('first-win-start')));
    await settle(tester);
    expect((await tester.runAsync(() => notes.listNotes()))!, hasLength(1), reason: 'the example note is made once');
    await tester.ensureVisible(find.byKey(const ValueKey('first-win-finish')));
    await tester.tap(find.byKey(const ValueKey('first-win-finish')));
    await settle(tester);
    expect(find.byKey(const ValueKey('first-win-offer')), findsNothing);
  });

  testWidgets('maths: the checker marks the example, and a missing model gets the needs-a-model card', (tester) async {
    final model = _Model();
    final d = await deps(tester, {UseArea.maths}, math: model);
    await tester.pumpWidget(MaterialApp(home: FirstWinScreen(deps: d, area: UseArea.maths)));
    await settle(tester);
    expect(find.byKey(const ValueKey('needs-model')), findsOneWidget);
    expect(find.text('Marking handwritten maths needs the formula model.'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('first-win-action-check')));
    await tester.tap(find.byKey(const ValueKey('first-win-action-check')));
    await settle(tester);
    expect(find.byKey(const ValueKey('first-win-mark-3x = 9')), findsOneWidget);
    expect(tester.widget<app.Text>(find.byKey(const ValueKey('first-win-mark-3x = 9'))).data, contains('✓'));
    expect(tester.widget<app.Text>(find.byKey(const ValueKey('first-win-mark-x = 4'))).data, contains('✗'));

    // the model arrives: the card goes away
    await tester.runAsync(model.install);
    await settle(tester);
    expect(find.byKey(const ValueKey('needs-model')), findsNothing);
  });

  testWidgets('everyday: handwriting search needs its model; with it there is no card', (tester) async {
    final d = await deps(tester, {UseArea.everyday}, handwriting: _Model());
    await tester.pumpWidget(MaterialApp(home: FirstWinScreen(deps: d, area: UseArea.everyday)));
    await settle(tester);
    expect(find.text('Reading handwriting needs the handwriting model.'), findsOneWidget);
    // the favourite step does it for the person
    await tester.tap(find.byKey(const ValueKey('first-win-action-favourite')));
    await settle(tester);
    final id = await tester.runAsync(() => d.store.noteOf(UseArea.everyday));
    expect((await tester.runAsync(() => notes.listNotes()))!.singleWhere((n) => n.id == id).favorite, isTrue);
  });

  testWidgets('without cards the card step is ticked by hand, and the help lists every use', (tester) async {
    final d = await deps(tester, {UseArea.languages}, withCards: false);
    await tester.pumpWidget(MaterialApp(home: FirstWinScreen(deps: d, area: UseArea.languages)));
    await settle(tester);
    expect(find.text('I did this'), findsWidgets);

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: FirstWinHelp(deps: d)))));
    await tester.tap(find.byKey(const ValueKey('first-win-help')));
    await tester.pumpAndSettle();
    for (final a in UseArea.values) {
      expect(find.byKey(ValueKey('first-win-help-${a.name}')), findsOneWidget, reason: a.name);
    }
    // finished or not, a use can be opened again from the help
    await tester.tap(find.byKey(const ValueKey('first-win-help-arts')));
    await settle(tester);
    expect(find.byKey(const ValueKey('first-win-step-brush')), findsOneWidget);
  });
}
