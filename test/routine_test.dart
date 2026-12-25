import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/devicesync/learning_sync.dart';
import 'package:notes/l10n/language.dart';
import 'package:notes/review/routine.dart';
import 'package:notes/screens/hub/common.dart';
import 'package:notes/screens/hub/today_tab.dart';
import 'package:notes/screens/routine_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

const _group = LearningRepository.routinesGroup;

List<StepKind> _kinds(Routine r) => [for (final s in r.steps) s.kind];

void main() {
  setUpAll(AppDatabase.initFfi);

  late Database db;
  late RoutineRepository routines;

  setUp(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('learning_items');
    routines = RoutineRepository(LearningRepository(db));
  });
  tearDown(() => db.close());

  group('the repository', () {
    test('has the built-in routines before anything is written', () async {
      final all = await routines.all();
      expect([for (final r in all) r.id], [Routine.guided, Routine.quick, Routine.drill, Routine.coached]);
      expect(_kinds(all.first), [StepKind.slides, StepKind.overview, StepKind.cards, StepKind.quiz]);
      expect(_kinds(all[1]), [StepKind.cards, StepKind.mistakes, StepKind.quiz]);
      expect(all[1].steps.last.count, 5);
      expect(all[2].steps.first.count, 15);
      expect(_kinds(all[3]), [StepKind.coach, StepKind.cards, StepKind.quiz]);
      expect(all[3].title, 'Coach & recall');
      expect((await routines.resolve()).id, Routine.guided);
      expect(await routines.store.list(_group), isEmpty);
    });

    test('roundtrips StepKind.coach through JSON', () {
      final step = RoutineStep(StepKind.coach);
      final json = step.toJson();
      expect(json, {'k': 'coach'});
      expect(RoutineStep.fromJson(json), step);
    });

    test('keeps a changed built-in one and resets it', () async {
      final guided = await routines.resolve(Routine.guided);
      await routines.save(guided.copyWith(steps: [RoutineStep(StepKind.own, text: 'Break', minutes: 10)], byPart: true));
      final changed = (await routines.all()).first;
      expect(changed.byPart, isTrue);
      expect(changed.steps, [RoutineStep(StepKind.own, text: 'Break', minutes: 10)]);
      await routines.delete(Routine.guided);
      final back = (await routines.all()).first;
      expect(back.byPart, isFalse);
      expect(back.steps, Routine.builtInOf(Routine.guided)!.steps);
    });

    test('makes and deletes own routines, by name after the built-in ones', () async {
      final z = await routines.create('Zeta', from: Routine.builtInOf(Routine.quick)!);
      final a = await routines.create('alpha', from: z);
      expect([for (final r in (await routines.all()).skip(4)) r.title], ['alpha', 'Zeta']);
      expect(a.steps, z.steps);
      await routines.delete(a.id);
      expect([for (final r in (await routines.all()).skip(4)) r.id], [z.id]);
    });

    test('falls back when the default one is deleted', () async {
      final mine = await routines.create('Mine', from: Routine.builtInOf(Routine.drill)!);
      await routines.setDefault(mine.id);
      expect((await routines.resolve()).id, mine.id);
      expect((await routines.resolve('routine:gone')).id, mine.id);
      expect((await routines.resolve(Routine.quick)).id, Routine.quick);
      await routines.delete(mine.id);
      expect((await routines.resolve(mine.id)).id, Routine.guided);
    });

    test('leaves out steps of a kind it does not know', () async {
      await routines.store.put(_group, 'routine', {
        'name': 'Newer',
        'steps': [
          {'k': 'quiz', 'n': 4},
          {'k': 'hologram'},
          'nonsense',
          {'k': 'cards', 'today': true},
        ],
      }, id: 'routine:x');
      final r = await routines.resolve('routine:x');
      expect(r.steps, [RoutineStep(StepKind.quiz, count: 4), RoutineStep(StepKind.cards, todayOnly: true)]);
    });

    test('two devices come to the same routines', () async {
      expect(LearningRepository.kindsOf(_group), {'routine', 'choice'});
      final dir = await Directory.systemTemp.createTemp('routines-');
      final b = await AppDatabase.open(path: '${dir.path}/b.db');
      addTearDown(() => deleteTree(dir));
      addTearDown(b.close);
      final there = RoutineRepository(LearningRepository(b));
      final mine = await routines.create('Here', from: Routine.builtInOf(Routine.quick)!);
      await routines.setDefault(mine.id);
      await there.save(Routine.builtInOf(Routine.drill)!.copyWith(byPart: true));
      final one = LearningSync(db), two = LearningSync(b);
      Future<void> exchange() async {
        await two.applyRows(_group, await one.rows(_group));
        await one.applyRows(_group, await two.rows(_group));
        expect(await one.digests(), await two.digests());
      }

      await exchange();
      expect((await there.resolve()).title, 'Here');
      expect((await routines.resolve(Routine.drill)).byPart, isTrue);
      await there.delete(mine.id);
      await exchange();
      expect((await routines.resolve()).id, Routine.guided);
      expect([for (final r in await routines.all()) r.id], [Routine.guided, Routine.quick, Routine.drill, Routine.coached]);
    });
  });

  group('the screens', () {
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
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

    Future<Routine> stored(WidgetTester tester, String id) async => (await tester.runAsync(() => routines.resolve(id)))!;

    Future<void> open(WidgetTester tester, {double width = 400, double height = 800}) async {
      tester.view.physicalSize = Size(width, height);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => TextButton(onPressed: () => openRoutines(context, routines), child: const Text('go')))));
      await tester.tap(find.text('go'));
      await settle(tester);
    }

    testWidgets('are opened from the Today tab of the hub', (tester) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: HubTodayTab(repository: NoteRepository(db), scope: HubScope(courseId: null, course: null, loaded: true, notes: const [], folders: const [])))));
      await settle(tester);
      await tap(tester, 'hub-routines');
      expect(find.byKey(const ValueKey('routine-${Routine.guided}')), findsOneWidget);
    });

    testWidgets('make, rename, set as default, duplicate and delete a routine', (tester) async {
      await open(tester);
      expect(find.byKey(const ValueKey('routine-is-default-${Routine.guided}')), findsOneWidget);

      await tap(tester, 'routine-new');
      await tester.enterText(find.byKey(const ValueKey('routine-name')), 'Mine');
      await tester.pump();
      await tap(tester, 'routine-name-confirm');
      expect(find.byKey(const ValueKey('routine-title')), findsOneWidget);
      await tap(tester, 'routine-add-step');
      await tap(tester, 'routine-add-quiz');
      await tester.pageBack();
      await settle(tester);

      final mine = (await tester.runAsync(routines.all))!.last;
      expect(mine.title, 'Mine');
      expect(_kinds(mine), [StepKind.quiz]);

      await tap(tester, 'routine-menu-${mine.id}');
      await tap(tester, 'routine-set-default');
      expect(find.byKey(ValueKey('routine-is-default-${mine.id}')), findsOneWidget);
      expect(find.byKey(const ValueKey('routine-is-default-${Routine.guided}')), findsNothing);

      await tap(tester, 'routine-menu-${mine.id}');
      await tap(tester, 'routine-duplicate');
      expect(find.text('Mine (copy)'), findsOneWidget);

      await tap(tester, 'routine-menu-${mine.id}');
      await tap(tester, 'routine-delete');
      await tap(tester, 'routine-confirm');
      expect(find.byKey(ValueKey('routine-${mine.id}')), findsNothing);
      expect(find.byKey(const ValueKey('routine-is-default-${Routine.guided}')), findsOneWidget);
    });

    testWidgets('a built-in routine is renamed and reset, never deleted', (tester) async {
      await open(tester);
      await tap(tester, 'routine-menu-${Routine.quick}');
      expect(find.byKey(const ValueKey('routine-delete')), findsNothing);
      expect(find.byKey(const ValueKey('routine-reset')), findsNothing);
      await tap(tester, 'routine-rename');
      await tester.enterText(find.byKey(const ValueKey('routine-name')), 'Five minutes');
      await tester.pump();
      await tap(tester, 'routine-name-confirm');
      expect(find.text('Five minutes'), findsOneWidget);
      await tap(tester, 'routine-menu-${Routine.quick}');
      await tap(tester, 'routine-reset');
      await tap(tester, 'routine-confirm');
      expect(find.text('Five minutes'), findsNothing);
      expect(find.text('Quick review'), findsOneWidget);
    });

    testWidgets('the settings of the steps are saved as they are made', (tester) async {
      await open(tester, height: 2000);
      await tap(tester, 'routine-${Routine.guided}');
      expect(await tester.runAsync(() => routines.store.list(_group)), isEmpty);

      await tap(tester, 'routine-by-part');
      await tap(tester, 'routine-add-step');
      await tap(tester, 'routine-add-warmup');
      await tap(tester, 'step-more-4');
      await tap(tester, 'step-from-both-4');
      await tap(tester, 'step-today-only-2');
      await tap(tester, 'step-again-3');
      await tap(tester, 'routine-add-step');
      await tap(tester, 'routine-add-own');
      await tester.enterText(find.byKey(const ValueKey('step-text-5')), 'Stretch');
      await tester.enterText(find.byKey(const ValueKey('step-minutes-5')), '7');
      await settle(tester);
      var r = await stored(tester, Routine.guided);
      expect(r.byPart, isTrue);
      expect((r.steps[4].count, r.steps[4].from), (4, WarmupFrom.both));
      expect(r.steps[2].todayOnly, isTrue);
      expect(r.steps[3].again, isFalse);
      expect(r.steps[5], RoutineStep(StepKind.own, text: 'Stretch', minutes: 7));

      // (a moved step takes its text with it; a removed one is gone)
      await tap(tester, 'step-menu-5');
      await tap(tester, 'step-up');
      expect(find.descendant(of: find.byKey(const ValueKey('step-text-4')), matching: find.text('Stretch')), findsOneWidget);
      await tap(tester, 'step-menu-0');
      await tap(tester, 'step-remove');
      r = await stored(tester, Routine.guided);
      expect(_kinds(r), [StepKind.overview, StepKind.cards, StepKind.quiz, StepKind.own, StepKind.warmup]);
      expect(tester.takeException(), isNull);
    });

    for (final german in [false, true]) {
      testWidgets('fits 320 px${german ? ' in German' : ''}', (tester) async {
        if (german) {
          final before = AppLanguage.instance;
          AppLanguage.instance = AppLanguage.inMemory('de');
          addTearDown(() => AppLanguage.instance = before);
        }
        await tester.runAsync(() => routines.save(Routine(id: Routine.guided, name: 'A routine with a name far too long for a narrow phone', steps: [for (final k in StepKind.values) RoutineStep(k)])));
        await open(tester, width: 320, height: 568);
        expect(tester.takeException(), isNull);
        await tap(tester, 'routine-${Routine.guided}');
        for (var i = 0; i < 12; i++) {
          await tester.drag(find.byKey(const ValueKey('routine-steps')), const Offset(0, -250));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
        await tap(tester, 'routine-add-step');
        expect(tester.takeException(), isNull);
      });
    }
  });

  testWidgets('a routine with every kind of step fits a small phone, in German and with large text', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final before = AppLanguage.instance;
    addTearDown(() => AppLanguage.instance = before);
    AppLanguage.instance = AppLanguage.inMemory('de');
    final all = Routine(id: 'routine:mine', name: 'Theoretische Informatik vor der Klausur', steps: [for (final k in StepKind.values) RoutineStep(k)]);
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: RoutineEditor(routines: routines, routine: all)));
    await tester.pump();
    for (var i = 0; i < StepKind.values.length; i++) {
      await tester.scrollUntilVisible(find.byKey(ValueKey('step-title-$i')), 120, scrollable: find.byType(Scrollable).first);
      expect(tester.takeException(), isNull, reason: StepKind.values[i].name);
    }
  });
}
