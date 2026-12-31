import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/knowledge_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/graph/graph_model.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notes/review/kept_graphs.dart';
import 'package:notes/review/mastery_service.dart';
import 'package:notes/review/study_calendar.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/screens/learning_hub.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'fake_study_calendar.dart';
import 'support/temp_dir.dart';

/// A service whose kept graphs are in memory, that counts how often a graph is read and can report progress like a run does.
class _Service extends GraphService {
  _Service(super.repo);
  List<SavedGraph> saved = [];
  int loads = 0, refreshes = 0, runs = 0;
  Completer? gate;

  @override
  List<SavedGraph> get graphs => saved;
  @override
  bool get listed => true;
  @override
  int get finished => runs;

  @override
  Future<void> refresh({bool force = false}) async => refreshes++;

  @override
  Future<KnowledgeGraph?> load(int id) async {
    loads++;
    await gate?.future;
    return KnowledgeGraph(mode: 'facts', builtAt: DateTime(2026), nodes: const [], edges: const [], clusters: const [GraphCluster(0, 'Topic', 1)]);
  }

  void notifyProgress() => notifyListeners();
  void changed(List<SavedGraph> now) {
    saved = now;
    notifyListeners();
  }
}

SavedGraph _g(int id, {int at = 1, String name = 'G'}) => SavedGraph(id: id, uid: 'u$id', name: name, mode: 'facts', folderId: null, builtAt: DateTime(2026), updatedAt: at);

Future<void> _wait([int ms = 450]) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository notes;
  late _Service service;
  setUp(() async {
    notes = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    service = _Service(notes)..saved = [_g(1), _g(2)];
  });

  test('50 progress steps of a run read no graph; a changed list reads only what changed, once', () async {
    final kept = KeptGraphs.of(service);
    var told = 0;
    kept.addListener(() => told++);
    await kept.reload();
    expect(service.loads, 2);
    expect(kept.graphs, hasLength(2));
    expect(told, 1);

    for (var i = 0; i < 50; i++) {
      service.notifyProgress();
    }
    await _wait();
    expect(service.loads, 2, reason: 'progress is not a change of the kept graphs');
    expect(service.refreshes, 1);

    service.changed([_g(1), _g(2, at: 2), _g(3)]);
    await _wait();
    expect(service.loads, 4, reason: 'the second changed and the third is new; the first is not read again');
    expect(kept.graphs.map((g) => g.id), [1, 2, 3]);

    service.changed([_g(1), _g(3)]);
    await _wait();
    expect(service.loads, 4, reason: 'a removed graph is dropped without reading anything');
    expect(kept.graphs.map((g) => g.id), [1, 3]);

    service.runs++; // a run ended
    service.notifyProgress();
    await _wait();
    expect(service.loads, 4, reason: 'nothing changed in the list: nothing is decoded again');
    kept.removeListener(() {});
  });

  test('loads never overlap: a change during one makes exactly one more', () async {
    final kept = KeptGraphs.of(service);
    kept.addListener(() {});
    service.gate = Completer<void>();
    final first = kept.reload();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(service.loads, 1, reason: 'the first graph waits at the gate');
    service.changed([_g(1, at: 5), _g(2)]);
    kept.reload();
    kept.reload(force: true);
    await _wait(350);
    expect(service.loads, 1, reason: 'still the one load');
    service.gate!.complete();
    service.gate = null;
    await first;
    expect(service.refreshes, 2, reason: 'one load, and exactly one after it');
    expect(kept.graphs, hasLength(2));
    await _wait();
    expect(service.refreshes, 2);
  });

  testWidgets('the Learning hub reads the graphs once while a graph is being made', (tester) async {
    late Directory dir;
    late CardRepository cards;
    late SettingsRepository settings;
    late MasteryService mastery;
    await tester.runAsync(() async {
      dir = Directory.systemTemp.createTempSync('kept_hub_');
      final db = await AppDatabase.open(path: '${dir.path}/n.db');
      notes = NoteRepository(db);
      settings = SettingsRepository(db);
      cards = CardRepository(db, settings: settings);
      service = _Service(notes)..saved = [_g(1), _g(2), _g(3)];
      mastery = MasteryService(cards: cards);
    });
    addTearDown(() => deleteTreeSync(dir));
    addTearDown(mastery.dispose);
    await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, graphs: service, mastery: mastery, clock: () => DateTime(2026, 6, 1))));
    await tester.runAsync(() => _wait(500));
    await tester.pump();
    expect(service.loads, 3);
    await tester.runAsync(() async {
      for (var i = 0; i < 50; i++) {
        service.notifyProgress();
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await _wait(600);
    });
    await tester.pump();
    expect(service.loads, 3, reason: 'fifty steps of a generation decoded no graph');
    await tester.runAsync(() async {
      service.changed([_g(1), _g(2), _g(3), _g(4)]);
      await _wait(700);
    });
    await tester.pump();
    expect(service.loads, 4, reason: 'only the new graph was read');
    await tester.pumpWidget(const SizedBox());
  });

  test('a change of what is known makes a bounded number of plan refreshes, with no feedback', () async {
    final dir = Directory.systemTemp.createTempSync('kept_planner_');
    addTearDown(() => deleteTreeSync(dir));
    final db = await AppDatabase.open(path: '${dir.path}/n.db');
    final settings = SettingsRepository(db);
    final cards = CardRepository(db, settings: settings);
    final mastery = MasteryService(cards: cards, delay: const Duration(milliseconds: 20));
    addTearDown(mastery.dispose);
    final noteWords = List.filled(1200, 'word').join(' ');
    final planner = StudyPlanner(settings, cards, TaskRepository(db),
        calendar: FakeStudyCalendar(),
        readNote: (id) async => NoteShape(noteId: id, title: 'Biology', pdfPages: 0, documentText: '# Summary\n$noteWords'),
        now: () => DateTime(2026, 6, 1, 8));
    addTearDown(planner.dispose);
    await planner.load();
    final draft = planner.draft(name: 'Biology', exam: DateTime(2026, 6, 12)).copyWith(units: await planner.unitsOf('n1'), cardSources: () => const {}, target: const CalendarTarget.makeAt(CalendarPlace.phone));
    await planner.approve(await planner.propose(draft));
    expect(planner.plans, hasLength(1));
    planner.mastery = mastery;
    var refreshed = 0;
    planner.addListener(() => refreshed++);
    await mastery.refresh();
    await _wait(100);
    final before = refreshed;
    await cards.addAll('n1', const [Flashcard('Q', 'A')]);
    await _wait(500);
    final after = refreshed;
    await _wait(800);
    expect(refreshed, after, reason: 'it settles: nothing it writes starts it again');
    expect(after - before, lessThanOrEqualTo(2));
  });
}
