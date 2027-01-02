import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/concept_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/graph_model.dart';
import 'package:notes/graph/graph_reader.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/util/request_meter.dart';

import 'fact_writer_fake.dart';
import 'support/temp_dir.dart';

/// Answers every note with one concept, after sending [sends] requests of its own telling.
class _Writer extends FactWriter implements OffDevice, ContextSized {
  int sends = 1, sent = 0, context = 3500;

  /// The service elsewhere that is chosen (null: the model is on this device).
  String? cloud;
  bool fail = false, relates = false;
  ProviderState now = ProviderState.ready;
  Future<void> Function()? during;

  @override
  ProviderState get state => now;
  @override
  bool get sendsOffDevice => cloud != null;
  @override
  String get destination => cloud ?? '';
  @override
  int get contextChars => context;

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    calls++;
    for (var i = 0; i < sends; i++) {
      await aiRequestSending();
      sent++;
      if (i == 0) await during?.call();
    }
    if (fail) throw StateError('the service is down');
    if (prompt.user.startsWith('Words and statements:')) return '1 | A';
    return 'C | Heap | concept | A tree with the largest element on top. | A heap is a binary tree'
        '${relates ? '\nR | Heap | is a | Binary tree | A heap is a binary tree' : ''}';
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late NoteRepository repo;
  late _Writer writer;
  late GraphService service;
  late DateTime clock;
  late bool aiOn, power;
  late ValueNotifier<int> aiSwitch;
  final readers = <GraphReading>[];

  GraphReading reader() {
    final r = GraphReading(service, now: () => clock, onPower: () async => power, quiet: Duration.zero, watch: [aiSwitch]);
    readers.add(r);
    return r;
  }

  Future<String> note([String title = 'Heaps', int sentences = 1]) async {
    final id = await repo.createNote(title: title);
    final n = (await repo.loadNote(id))!;
    n.textBoxes[0] = [TextBoxWidgetModel(id: 'b', position: const Offset(10, 10), initialText: List.filled(sentences, 'A heap is a binary tree in which every parent is at least as large as its children.').join(' '))];
    await repo.saveNote(n);
    return id;
  }

  Future<void> turnOn({int? limit, String agreed = graphReadingOnDevice}) async {
    await repo.settings.set(graphReadingSetting, '1');
    await repo.settings.set(graphReadingAgreedSetting, agreed);
    if (limit != null) await repo.settings.set(graphReadingLimitSetting, '$limit');
  }

  Future<void> conceptsGraph() => repo.knowledge.saveGraph(
      name: 'c', mode: 'concepts', folderId: null, payload: KnowledgeGraph(mode: 'concepts', builtAt: DateTime(2026), nodes: [], edges: [], clusters: [], embedder: 'lexical').encode());

  Future<int> mentions() async => (await ConceptRepository(repo.database).allMentions()).length;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('reading_');
    repo = NoteRepository(await AppDatabase.open(path: '${dir.path}/n.db'));
    writer = _Writer();
    aiOn = power = true;
    aiSwitch = ValueNotifier(0);
    service = GraphService(repo, ai: factWriterService(writer), enabled: () => aiOn);
    // (noon, a while after the notes of the test are written)
    final today = DateTime.now();
    clock = DateTime(today.year, today.month, today.day + 1, 12);
  });
  tearDown(() async {
    for (final r in readers) {
      r.dispose();
    }
    readers.clear();
    service.dispose();
    await repo.database.close();
    await deleteTree(dir);
  });

  test('nothing is sent when it is off, without a graph of concepts, or without power', () async {
    await note();
    await conceptsGraph();
    expect(await reader().tick(), isFalse);
    await turnOn();
    power = false;
    expect(await reader().tick(), isFalse);
    expect(writer.calls, 0);
    power = true;
    await repo.database.delete('saved_graphs');
    service.dispose();
    service = GraphService(repo, ai: factWriterService(writer));
    expect(await reader().tick(), isFalse);
    expect(writer.calls, 0);
  });

  test('a note is read once it was left alone for ten minutes, and only once', () async {
    final id = await note();
    await conceptsGraph();
    await turnOn();
    final edited = (await repo.knowledge.noteStamps())[id]!.editedAt;
    clock = DateTime.fromMillisecondsSinceEpoch(edited).add(const Duration(minutes: 9));
    final r = reader();
    expect(await r.tick(), isFalse);
    expect(writer.calls, 0);
    clock = clock.add(const Duration(minutes: 2));
    expect(await r.tick(), isTrue);
    expect(await mentions(), 1);
    expect(await r.tick(), isFalse);
    expect((writer.calls, await r.usedToday()), (1, 1));
  });

  test('the limit holds across a restart, and is new after midnight', () async {
    for (final t in ['a', 'b', 'c']) {
      await note(t);
    }
    await conceptsGraph();
    // (a note of one window may take two requests: none is begun with room for one)
    await turnOn(limit: 3);
    final r = reader();
    expect([await r.tick(), await r.tick(), await r.tick()], [true, true, false]);
    r.dispose();
    readers.clear();
    final again = reader();
    expect(await again.tick(), isFalse);
    expect(writer.calls, 2);
    clock = clock.add(const Duration(hours: 13));
    expect(await again.tick(), isTrue);
    expect(await again.usedToday(), 1);
  });

  test('every request sent is counted, those made again too, and none goes out over the limit', () async {
    await note('a');
    await note('b');
    await conceptsGraph();
    await turnOn(limit: 5);
    writer.sends = 3;
    final r = reader();
    expect(await r.tick(), isTrue);
    expect(await r.usedToday(), 3);
    expect(await r.tick(), isFalse);
    expect((writer.sent, await r.usedToday(), await mentions()), (5, 5, 1), reason: 'the third request of the second note did not go out, and nothing of that note was kept');
  });

  for (final (reason, stop) in <(String, Future<void> Function(GraphReading))>[
    ('the setting goes off', (r) async {
      await repo.settings.set(graphReadingSetting, '0');
      repo.settings.announceChanged(graphReadingSetting);
      await Future<void>.delayed(Duration.zero);
    }),
    ('the AI is switched off', (r) async {
      aiOn = false;
      aiSwitch.value++;
    }),
    ('the app goes out of sight', (r) async => r.inFront = false),
    ('a graph is being made', (r) async => service.making.value++),
    ('the model is not ready', (r) async {
      writer.now = ProviderState.unavailable;
      writer.notifyListeners();
    }),
  ]) {
    test('it stops at once when $reason, and does not begin again', () async {
      await note();
      await conceptsGraph();
      await turnOn();
      final r = reader();
      writer.during = () => stop(r);
      expect(await r.tick(), isFalse);
      expect(await mentions(), 0);
      writer.during = null;
      expect(await r.tick(), isFalse);
      expect(writer.calls, 1);
    });
  }

  test('a note locked while it waits, or while it is read, is not sent (again)', () async {
    final waiting = await note();
    await conceptsGraph();
    await turnOn();
    await repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [waiting]);
    expect(await reader().tick(), isFalse);
    expect(writer.calls, 0);

    final read = await note();
    writer.sends = 2;
    writer.during = () async => repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [read]);
    expect(await reader().tick(), isFalse);
    expect((writer.sent, await mentions()), (1, 0));
  });

  test('the yes is for one place: another service gets nothing, the agreed one and this device go on', () async {
    for (final t in ['a', 'b', 'c']) {
      await note(t);
    }
    await conceptsGraph();
    await turnOn();
    writer.cloud = 'api.one.example';
    final r = reader();
    expect(await r.tick(), isFalse);
    expect(writer.calls, 0);
    await repo.settings.set(graphReadingAgreedSetting, 'api.one.example');
    expect(await r.tick(), isTrue);
    writer.cloud = 'api.two.example';
    expect(await r.tick(), isFalse);
    expect(writer.calls, 1);
    writer.cloud = null;
    expect(await r.tick(), isTrue);
    writer.cloud = 'api.one.example';
    expect(await r.tick(), isTrue);
  });

  test('a service chosen while a request waits to go out gets nothing', () async {
    await note();
    await conceptsGraph();
    await turnOn(agreed: 'api.one.example');
    writer.cloud = 'api.one.example';
    writer.sends = 2;
    writer.during = () async => writer.cloud = 'api.two.example';
    expect(await reader().tick(), isFalse);
    expect((writer.sent, await mentions()), (1, 0));
  });

  test('three requests at the same moment with room for one: one goes out, and the count is right', () async {
    // (long enough to be read in three windows, which a service with room for much is asked about at once)
    await note('long', 130);
    await conceptsGraph();
    // (three windows may take three more requests for the check, so that a note is begun only with room for six)
    await turnOn(limit: 6);
    writer
      ..context = 40000
      ..sends = 2;
    var waiting = 0;
    final all = Completer<void>();
    writer.during = () async {
      if (++waiting == 3) {
        // (room for one more, as if the rest had gone meanwhile)
        final d = clock;
        await repo.settings.set(graphReadingUsedSetting, '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}|5');
        all.complete();
      }
      await all.future;
    };
    final r = reader();
    await r.tick();
    expect(writer.calls, 3);
    expect((writer.sent, await r.usedToday()), (4, 6));
  });

  test('the requests that check the relations are counted, and the limit stops them in the middle of a note', () async {
    await note('a');
    await note('b');
    await conceptsGraph();
    await turnOn(limit: 3);
    writer.relates = true;
    final r = reader();
    expect(await r.tick(), isTrue);
    expect((writer.calls, await r.usedToday(), await mentions()), (2, 2, 2));
    // (the second note is begun with room for both, and the room goes while it is read)
    await repo.settings.set(graphReadingLimitSetting, '4');
    writer.during = () => repo.settings.set(graphReadingLimitSetting, '3');
    expect(await r.tick(), isFalse);
    expect((writer.calls, await r.usedToday(), await mentions()), (3, 3, 2), reason: 'the check did not go out, and nothing of the note was kept');
  });

  test('after failures it waits longer each time', () async {
    await note();
    await conceptsGraph();
    await turnOn();
    writer.fail = true;
    final r = reader();
    await r.tick();
    final first = writer.calls;
    expect(await r.usedToday(), first);
    await r.tick();
    expect(writer.calls, first);
    clock = clock.add(const Duration(seconds: 61));
    await r.tick();
    expect(writer.calls, first * 2);
    clock = clock.add(const Duration(seconds: 61));
    await r.tick();
    expect(writer.calls, first * 2, reason: 'two minutes now');
    clock = clock.add(const Duration(seconds: 61));
    writer.fail = false;
    expect(await r.tick(), isTrue);
  });
}
