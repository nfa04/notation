import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/reading_agent.dart';
import 'package:notes/ai/scoped_api.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/concept_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/graph/concept_answer.dart';
import 'package:notes/graph/concept_graph.dart';
import 'package:notes/graph/concept_index.dart';
import 'package:notes/graph/concept_merge.dart';
import 'package:notes/graph/concept_model.dart';
import 'package:notes/graph/graph_builder.dart';
import 'package:notes/graph/graph_edit_store.dart';
import 'package:notes/graph/graph_edits.dart';
import 'package:notes/mcp/mcp_notes.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/review/review_agent_api.dart';
import 'package:notes/screens/concept_boost_switch.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_model.dart';
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late NoteRepository repo;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('concepts');
    db = await AppDatabase.open(path: '${dir.path}/notes.db');
    repo = NoteRepository(db);
  });
  tearDown(() async {
    ConceptIndex.of(repo).clear();
    await db.close();
    await deleteTree(dir);
  });

  Future<String> note(String title, String text) async {
    final id = await repo.createNote(title: title);
    final n = (await repo.loadNote(id))!;
    n.textBoxes[0] = [TextBoxWidgetModel(id: title, position: const Offset(10, 10), initialText: text)];
    await repo.saveNote(n);
    return id;
  }

  Future<void> keep(String id, List<(String, String)> mentions, [List<(String, ConceptRelation, String, String)> relations = const []]) => ConceptRepository(db).replaceNote(id, 0, 'lexical', 'c1', [
        for (final (name, definition) in mentions) ConceptMention(noteId: id, page: 0, name: name, definition: definition, quote: 'quote of $name in $id'.replaceAll(id, definition.contains('HIDDEN') ? 'HIDDEN' : 'it')),
      ], [
        for (final (from, kind, to, quote) in relations) ConceptRelationRow(noteId: id, page: 0, from: from, kind: kind, to: to, quote: quote),
      ]);

  /// An open note and a second one that alone states a definition, an alias and two relations.
  Future<(String, String)> two() async {
    final a = await note('Allowed', 'Mitochondria make ATP. Glucose is a sugar.');
    final b = await note('HIDDENTITLE', 'HIDDENBODY');
    await keep(a, [('Mitochondrion', 'Makes the energy of a cell.'), ('ATP', ''), ('Glucose', '')], [('Mitochondrion', ConceptRelation.usedFor, 'ATP', 'mitochondria make ATP')]);
    await keep(b, [('Mitochondrion (MITO)', ''), ('ATP', 'HIDDENDEFINITION of the molecule.'), ('Glycolysis', 'HIDDENDEFINITION of the pathway.')],
        [('ATP', ConceptRelation.requires, 'Glycolysis', 'HIDDENQUOTE one'), ('Glycolysis', ConceptRelation.requires, 'Glucose', 'HIDDENQUOTE two')]);
    return (a, b);
  }

  Future<String> look(String name, {String? to, Set<String>? only}) async => (await conceptAnswer(repo, name, to: to, only: only)).text;

  /// Nothing that only the second note states is in [text] (the name that was asked for is echoed, so it is not looked for).
  void expectNothingHidden(String text) {
    for (final secret in ['HIDDEN', 'MITO)', 'Also written: MITO', 'requires']) {
      expect(text, isNot(contains(secret)), reason: text);
    }
  }

  Future<void> expectHidden({Set<String>? only}) async {
    for (final name in ['ATP', 'Mitochondrion', 'Glucose']) {
      expectNothingHidden(await look(name, only: only));
    }
    expect(await look('MITO', only: only), contains('No concept called "MITO"'));
    final unknown = await look('Glycolysis', only: only);
    expect(unknown, contains('No concept called "Glycolysis"'));
    expect(unknown, isNot(contains('"Glycolysis",')));
    expectNothingHidden(await look('Glycolisis', only: only));
    final path = await look('Mitochondrion', to: 'Glucose', only: only);
    expect(path, contains('No chain of relations between Mitochondrion and Glucose'));
    expectNothingHidden(path);
  }

  test('with both notes there: definition, alias, relations, places and the chain between two', () async {
    await two();
    final atp = await look('ATP');
    expect(atp, contains('read from the notes by an AI model'));
    expect(atp, contains('HIDDENDEFINITION of the molecule. [HIDDENTITLE - Page 1]'));
    expect(atp, contains('Mitochondrion is used for ATP [Allowed - Page 1]'));
    expect(atp, contains('ATP requires Glycolysis'));
    expect(await look('MITO'), contains('Concept: Mitochondrion'));
    final path = await look('mito', to: 'glucose');
    expect(path, contains('1. Mitochondrion is used for ATP'));
    expect(path, contains('2. ATP requires Glycolysis'));
    expect(path, contains('3. Glycolysis requires Glucose'));
    expect(await look('Glycolisis'), contains('"Glycolysis"'));
  });

  test('another name a note states is one concept for the look-up and the graph alike, and goes with its note when that is locked', () async {
    final a = await note('Wege', 'Abstand wird auch als Entfernung bezeichnet.');
    final b = await note('Graphen', 'Der Abstand zweier Knoten.');
    await keep(a, [('Abstand', 'Die Länge eines Weges.'), ('Entfernung', '')], [('Abstand', ConceptRelation.alsoCalled, 'Entfernung', 'Abstand wird auch als Entfernung')]);
    await keep(b, [('Abstand', '')]);
    final found = await look('Entfernung');
    expect(found, allOf(contains('Concept: Abstand'), contains('Also written: Entfernung'), isNot(contains('also called'))));
    final store = ConceptRepository(db);
    final rows = await store.allRelations();
    final graph = conceptGraphData(mergeConcepts(await store.allMentions(), said: rows).concepts, rows);
    expect(graph.inputs.map((i) => i.label), ['Abstand']);
    expect(graph.relations, isEmpty);
    await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [a]);
    ConceptIndex.of(repo).clear();
    expect(await look('Entfernung'), contains('No concept called "Entfernung"'));
    expect(await look('Abstand'), isNot(contains('Entfernung')));
    expect(await store.allRelations(), isEmpty);
  });

  test('a locked note states nothing', () async {
    final (_, b) = await two();
    await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [b]);
    await expectHidden();
  });

  test('a note in the trash states nothing', () async {
    final (_, b) = await two();
    await repo.trashNote(b);
    await expectHidden();
  });

  test('a note outside the sources states nothing', () async {
    final (a, _) = await two();
    expect(await look('ATP'), contains('HIDDEN')); // (what is kept for all notes is not what the limit is given)
    await expectHidden(only: {a});
    expect(await ConceptIndex.of(repo).hasData(only: {'another'}), isFalse);
    expect(await look('ATP', only: {}), 'No concepts have been read from these notes.');
  });

  test('a note locked or trashed while the index is kept is gone at the next look-up', () async {
    final (_, b) = await two();
    expect(await look('ATP'), contains('HIDDEN'));
    await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [b]);
    await expectHidden();
    await db.update('notes', {'lock_mode': 0}, where: 'id = ?', whereArgs: [b]);
    expect(await look('ATP'), contains('HIDDEN'));
    await repo.trashNote(b);
    await expectHidden();
  });

  /// A graph of the concepts as they are kept, made as `GraphService` makes one.
  Future<GraphDoc> made() async {
    final concepts = ConceptRepository(db);
    final merged = mergeConcepts(await concepts.allMentions(), answers: await concepts.answers(), thresholds: ConceptThresholds.lexical);
    final data = conceptGraphData(merged.concepts, await concepts.allRelations(), wrong: await concepts.wrong());
    return (uid: 'g', raw: buildGraph('concepts', data.inputs, relations: data.relations));
  }

  test('a line taken out of a graph is told no more, until it is brought back', () async {
    final a = await note('Alpha', 'Heapsort sorts an array by building a heap first.');
    await keep(a, [('Heapsort', 'A way to sort.'), ('Heap', ''), ('Binary tree', 'A tree with two children at most.')], [
      ('Heapsort', ConceptRelation.requires, 'Heap', 'building a heap first'),
      ('Heap', ConceptRelation.isA, 'Binary tree', 'a heap is a tree'),
      ('Binary tree', ConceptRelation.partOf, 'Heap', 'the tree inside'),
    ]);
    final concepts = ConceptRepository(db);
    final store = GraphEditStore(LearningRepository(db), concepts);
    String id(GraphDoc d, String label) => d.raw.nodes.firstWhere((n) => n.label == label).id;
    Future<void> told(bool yes) async {
      final text = await look('Heap');
      for (final line in ['Heap is a Binary tree', 'Binary tree is part of Heap']) {
        expect(text, yes ? contains(line) : isNot(contains(line)), reason: text);
      }
      expect(text, contains('Heapsort requires Heap'));
    }

    final doc = await made();
    Future<GraphChange> unlink(GraphDoc d) => store.unlink(d, id(d, 'Heap'), id(d, 'Binary tree'));
    await told(true);
    final change = await unlink(doc);
    expect((await concepts.wrong()).map((w) => (w.from, w.kind, w.to)).toSet(), {('heap', ConceptRelation.isA, 'binary tree'), ('binary tree', ConceptRelation.partOf, 'heap')});
    await told(false);
    await store.undo(doc, change);
    expect(await concepts.wrong(), isEmpty);
    await told(true);

    // made anew, the graph is without it, and what was hidden can still be brought back there
    await unlink(doc);
    final again = await made();
    expect(again.raw.nodes.map((n) => n.label), containsAll(['Heap', 'Binary tree']));
    expect(again.raw.edges.expand((e) => e.relations).map((r) => r.kind), [ConceptRelation.requires]);
    final hidden = (await store.load(again)).hidden.single;
    final back = await store.restore(again, hidden.rowId);
    expect(await concepts.wrong(), isEmpty);
    await told(true);
    await store.undo(again, back);
    await told(false);

    // drawing the line again brings back what it stated
    await store.link(again, id(again, 'Heap'), id(again, 'Binary tree'));
    expect(await concepts.wrong(), isEmpty);
    await told(true);

    // taken out in one graph already: taking back the same in another leaves it out
    await unlink(doc);
    final other = (uid: 'h', raw: doc.raw);
    final there = await unlink(other);
    expect(there.wrong, isEmpty);
    await store.undo(other, there);
    await told(false);
  });

  test('nothing is made without concept data', () async {
    await note('Plain', 'text');
    expect(await ConceptIndex.of(repo).hasData(), isFalse);
    expect(await ConceptIndex.of(repo).data(), isNull);
  });

  test('the limited tools pass the limit on, and report only what may be seen', () async {
    final (a, b) = await two();
    final inner = ReviewAgentApi(repo, TaskRepository(db));
    final seen = <String>{};
    inner.onNoteGiven = seen.add;
    final api = ScopedNotesApi(inner, {a});
    expect(await api.hasConcepts(), isTrue);
    expectNothingHidden(await api.concept('ATP'));
    expectNothingHidden(await api.concept('ATP', only: {a, b}));
    expect(seen, {a});
    expect(await ScopedNotesApi(inner, {'another'}).hasConcepts(), isFalse);
  });

  test('agents outside the app: listed with data only, never a locked note', () async {
    final mcp = McpNotes(repository: repo, tasks: TaskRepository(db));
    final tool = mcp.tools.firstWhere((t) => t.name == 'get_concept');
    expect(await tool.listed!(), isFalse);
    final (_, b) = await two();
    expect(await tool.listed!(), isTrue);
    expect(await tool.run({'name': 'ATP'}), contains('HIDDEN'));
    await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [b]);
    expectNothingHidden(await tool.run({'name': 'ATP'}));
  });

  test('the assistant that only reads is offered the tool only when there is concept data', () async {
    final model = FakeModel('Done.');
    Future<String> asked() async {
      await runReadingAgent(AiService(providers: [model]), api: ReviewAgentApi(repo, TaskRepository(db)), system: 's', request: 'r');
      return model.prompts.last.system;
    }

    expect(await asked(), isNot(contains('notes.concept')));
    await two();
    expect(await asked(), contains('notes.concept'));
  });

  group('the search of the notes', () {
    Future<(String, String)> library() async {
      final a = await note('Alpha', 'Heapsort sorts an array by building a heap first.');
      final b = await note('Beta', 'A binary tree stored in an array keeps each parent above its children.');
      await note('Gamma', 'Baking bread takes flour and water.');
      await keep(a, [('Heapsort', 'A way to sort.'), ('Heap', '')], [('Heapsort', ConceptRelation.requires, 'Heap', 'building a heap first')]);
      await keep(b, [('Heap', ''), ('Binary tree', 'A tree with two children at most.')], [('Heap', ConceptRelation.isA, 'Binary tree', 'stored in an array')]);
      return (a, b);
    }

    NoteKnowledge knowledge({bool? boost = false}) {
      const none = NoEmbedder();
      return NoteKnowledge(repo, none, NoteSorter(repo, none, ready: () => false), ready: () => false, conceptBoost: boost);
    }

    const question = 'What do I need to know before heapsort?';
    List<(String, String)> said(Retrieval r) => [for (final p in r.passages) (p.noteId, p.text)];

    test('off, as it is; on, a connecting question also reaches the page the relations lead to, and says how', () async {
      final (a, b) = await library();
      final off = await knowledge().retrieve(question, relevant: true);
      expect({for (final p in off.passages) p.noteId}, {a});
      expect(off.connections, isEmpty);
      final on = await knowledge(boost: true).retrieve(question, relevant: true);
      expect({for (final p in on.passages) p.noteId}, {a, b});
      expect(on.render(3500), contains('- Heapsort requires Heap [Alpha - Page 1]'));
      // (a tenth of the room is not enough for any: then nothing is said about them)
      expect(on.render(200), isNot(contains('requires')));
    });

    test('the setting: on when nothing was chosen, off when it is switched off, and only where connections are asked for', () async {
      final (a, b) = await library();
      final found = knowledge(boost: null);
      Future<Set<String>> notes({bool connect = true}) async => {for (final p in (await found.retrieve(question, relevant: true, connect: connect)).passages) p.noteId};
      expect(await notes(), {a, b});
      expect(await notes(connect: false), {a});
      await repo.settings.set(conceptBoostSetting, '0');
      expect(await notes(), {a});
      await repo.settings.set(conceptBoostSetting, '1');
      expect(await notes(), {a, b});
    });

    testWidgets('its switch is on at first, and keeps what is chosen', (tester) async {
      final shown = find.byKey(const ValueKey('assistant-follow-concepts'));
      bool on() => tester.widget<SwitchListTile>(shown).value;
      Future<void> open() => tester.pumpWidget(MaterialApp(home: Scaffold(body: ConceptBoostSwitch(key: UniqueKey(), settings: repo.settings))));
      // (the database answers in real time, and its answer arrives with a pump)
      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 200 && !done(); i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump();
        }
      }

      await open();
      expect(on(), isTrue);
      await tester.tap(shown);
      await tester.pump();
      expect(on(), isFalse);
      String? kept;
      await until(() {
        repo.settings.get(conceptBoostSetting).then((v) => kept = v);
        return kept == '0';
      });
      expect(kept, '0');
      // opened again, it shows what was kept (it starts as on until it has read that)
      await open();
      await until(() => !on());
      expect(on(), isFalse);
    });

    test('any other question is answered the same with the boost on', () async {
      await library();
      const other = 'Where is the array of heapsort?';
      final off = await knowledge().retrieve(other, relevant: true);
      final on = await knowledge(boost: true).retrieve(other, relevant: true);
      expect(said(on), said(off));
      expect(on.connections, isEmpty);
    });

    test('a locked note is not reached and its relations are not told', () async {
      final (a, b) = await library();
      await db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [b]);
      final on = await knowledge(boost: true).retrieve(question, relevant: true);
      expect({for (final p in on.passages) p.noteId}, {a});
      expect(on.render(3500), isNot(contains('Binary tree')));
    });

    test('a note outside the sources is not reached either', () async {
      final (a, _) = await library();
      final on = await knowledge(boost: true).retrieve(question, relevant: true, only: {a});
      expect({for (final p in on.passages) p.noteId}, {a});
      expect(on.render(3500), isNot(contains('Binary tree')));
    });
  });
}
