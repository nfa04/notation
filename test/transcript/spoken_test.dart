import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/assistant_chat.dart';
import 'package:notes/ai/chat_scope.dart';
import 'package:notes/ai/cite_places.dart';
import 'package:notes/ai/document_index.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/origin.dart';
import 'package:notes/ai/selection_reading.dart';
import 'package:notes/ai/spoken_make.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notation_content/audio/sound_marks.dart';
import 'package:notes/audio/wav.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/cited_places_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/margin/margin_said.dart';
import 'package:notes/review/quiz.dart';
import 'package:notes/screens/audio_panel.dart';
import 'package:notes/screens/search_view.dart';
import 'package:notes/screens/selection_actions.dart';
import 'package:notes/models/recording_transcript.dart';
import 'package:notes/models/said_around.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../audio_ui_test.dart' show FakePlayer;
import '../note_sorting_test.dart' show FakeEmbedder;
import '../support/fake_model.dart';
import '../support/temp_dir.dart';

/// Everything a prompt sends to the provider.
String _sent(AiPrompt p) => '${p.system}\n${p.user}\n${p.history.map((t) => t.text).join('\n')}';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late NoteRepository repo;
  late AudioRepository audio;
  late NoteKnowledge knowledge;
  late String lecture, folder, other;
  late NoteAudio rec;

  Future<void> make() async {
    dir = await Directory.systemTemp.createTemp('spoken');
    db = await AppDatabase.open(path: '${dir.path}/notes.db');
    repo = NoteRepository(db);
    audio = AudioRepository(db, root: () async => dir);
    final embedder = FakeEmbedder();
    knowledge = NoteKnowledge(repo, embedder, NoteSorter(repo, embedder, ready: () => false), ready: () => false);
    lecture = await repo.createNote(title: 'Lecture');
    other = await repo.createNote(title: 'Elsewhere');
    folder = await repo.createFolder('Else');
    await repo.moveNote(other, folder);
    rec = await audio.add(lecture, wavFromMuLaw(Uint8List.fromList(List.filled(8000 * 65, 0xFF)), 8000), title: 'Monday');
    await audio.updateTranscript(
        lecture, rec.id, (_) => const RecordingTranscript(complete: true, doneMs: 65000, segments: [HeardSegment(0, 4000, 'the mitochondria make the energy of a sell'), HeardSegment(50000, 55000, 'osmosis moves water through a membrane')]));
    final line = (await audio.transcriptOf(lecture, rec.id))!.lines().first;
    await audio.correctLine(lecture, rec.id, line, 'the mitochondria make the energy of a cell');
  }

  Future<void> end() async {
    await db.close();
    await deleteTree(dir);
  }

  Future<void> lock() => db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [lecture]);

  group('what was said', () {
    setUp(make);
    tearDown(end);

    test('is read in passages with their moments, with the corrections', () async {
      final said = await audio.spokenOf(lecture);
      expect([for (final p in said) p.label], ['▶ 0:00', '▶ 0:50']);
      expect(said.first.text, 'the mitochondria make the energy of a cell');
      expect([for (final p in await audio.spokenOfAll()) p.noteId], [lecture, lecture]);
    });

    test('is nothing for a locked note, also one that was opened', () async {
      await lock();
      repo.locks.unlocked.add(lecture);
      expect(await audio.spokenOf(lecture), isEmpty);
      expect(await audio.spokenOfAll(), isEmpty);
      expect(await audio.markedRecordingsOf(lecture), isEmpty);
      expect(await spokenChunks(repo, lecture), isEmpty);
    });

    test('a moment is a place without strokes', () {
      final place = CitedPlace(lecture, anchor: CitedPlace.momentAnchor('abc', 50000));
      expect(place.moment, (audioId: 'abc', ms: 50000));
      expect(place.strokeIds, isEmpty);
      expect(CitedPlace(lecture, anchor: 's1,s2').moment, isNull);
    });

    test('Ask is given the corrected lines, and a cited moment is kept as a place that outlives the recording', () async {
      final model = FakeModel('The mitochondria make the energy of a cell [▶ 0:00].');
      final chat = AssistantChat(ai: AiService(providers: [model]), index: () async => DocumentIndex(await spokenChunks(repo, lecture)));
      addTearDown(chat.dispose);
      await chat.ask('What makes the energy of a cell?');
      expect(_sent(model.prompts.last), allOf(contains('energy of a cell'), isNot(contains('of a sell')), contains('▶ 0:00')));
      final source = chat.messages.last.check!.sources.single;
      expect((source.mark.audioId, source.mark.at), (rec.id, 0));

      final places = await citedPlacesOf(repo, lecture, chat.messages.last.text, sources: chat.messages.last.check!.sources);
      expect(places.single.moment, (audioId: rec.id, ms: 0));
      final cited = CitedPlacesRepository(db);
      await cited.put(CitedPlacesRepository.ai, 'answer', places);
      await audio.remove((await audio.list(lecture)).single);
      expect(await audio.spokenOf(lecture), isEmpty);
      expect((await cited.citing(lecture)).single.place.moment?.audioId, rec.id);
    });

    test('text the assistant made from a moment goes out of date when the line is corrected, and is made again from the words said', () async {
      final record = OriginRecord(id: 'r', at: DateTime(2026), sources: [
        OriginSource(1, lecture, anchor: CitedPlace.momentAnchor(rec.id, 50000), digest: await placeDigest(repo, lecture, null, CitedPlace.momentAnchor(rec.id, 50000))),
      ]);
      expect(record.sources.single.digest, startsWith('t:'));
      expect(await originStale(repo, other, record), isFalse);
      expect((await originAgainPrompt(repo, other, record, 'Water moves [1].'))!.user, contains('osmosis moves water'));
      expect(originSourceName(record.sources.single, other, {lecture: 'Lecture'}), 'Lecture, ▶ 0:50');
      final line = (await audio.transcriptOf(lecture, rec.id))!.lines().last;
      await audio.correctLine(lecture, rec.id, line, 'osmosis moves only the solvent through a membrane');
      expect(await originStale(repo, other, record), isTrue);
      // (a recording that is gone says nothing)
      await audio.remove((await audio.list(lecture)).single);
      expect(await originStale(repo, other, record), isFalse);
    });

    test('a scope that leaves the note of the recording out is sent nothing of it, and a locked note neither', () async {
      final n = (await repo.loadNote(other))!;
      n.documentText = 'A cell of a prison has a door.';
      await repo.saveNote(n);
      final model = FakeModel('ok');
      final chat = AssistantChat(ai: AiService(providers: [model]), knowledge: knowledge, scoping: ScopeSource(repo, knowledge, const ScopeItem(ScopeKind.all)));
      addTearDown(chat.dispose);
      await chat.ask('What is said about the energy of a cell?');
      expect(_sent(model.prompts.last), contains('mitochondria'));
      chat.scope = ChatScope([const ScopeItem(ScopeKind.all, on: false), ScopeItem(ScopeKind.folder, id: folder, title: 'Else')]);
      await chat.ask('Where is the energy of a cell mentioned?');
      expect(_sent(model.prompts.last), isNot(contains('mitochondria')));

      await lock();
      chat.scope = const ChatScope([ScopeItem(ScopeKind.all)]);
      await chat.ask('Tell me again about the energy of a cell.');
      expect(_sent(model.prompts.last), isNot(contains('mitochondria make')));
    });

    test('a long recording does not flood the model, and it is told how much it was given', () async {
      await audio.updateTranscript(
          lecture, rec.id, (_) => RecordingTranscript(complete: true, doneMs: 7200000, segments: [for (var i = 0; i < 720; i++) HeardSegment(i * 10000, i * 10000 + 9000, 'sentence number $i about thermodynamics and entropy in closed systems')]));
      final model = FakeModel('ok');
      final chat = AssistantChat(ai: AiService(providers: [model]), index: () async => DocumentIndex(await spokenChunks(repo, lecture)));
      addTearDown(chat.dispose);
      await chat.ask('Summarise the whole lecture.');
      expect(_sent(model.prompts.last).length, lessThan(8000));
      expect(chat.messages.last.given, contains('stretches of what was said are given'));
    });

    test('a summary, cards and a quiz rest on moments of the recording', () async {
      final model = FakeModel()
        ..respond = (p) {
          final sent = _sent(p);
          if (sent.contains('C) third choice')) return 'Q: What do mitochondria make?\nA) energy of a cell\nB) water\nC) a membrane\nD) a door\nAnswer: A\nWhy: said so.';
          if (sent.contains('Write each card exactly like this')) return 'Q: What do mitochondria make?\nA: The energy of a cell [1]';
          return 'The mitochondria make the energy of a cell.';
        };
      final maker = SpokenMaker(repo, AiService(providers: [model]));
      final cited = CitedPlacesRepository(db);
      await maker.summary(lecture, rec.id, AiCancel());
      final made = await LearningRepository(db).list('${LearningRepository.noteMadePrefix}$lecture', kind: 'made');
      expect(CitedPlace.listFrom(made.single.data['cites']).single.moment, (audioId: rec.id, ms: 0));

      expect(await maker.flashcards(CardRepository(db), lecture, rec.id, AiCancel()), 1);
      expect((await cited.citing(lecture)).where((r) => r.madeKind == CitedPlacesRepository.card).single.place.moment?.ms, 0);

      expect(await maker.quiz(lecture, rec.id, 'Monday', AiCancel()), 1);
      expect((await QuizRepository(LearningRepository(db)).all()).single.questions.single.anchor, CitedPlace.momentAnchor(rec.id, 0));
      expect((await cited.citing(lecture)).where((r) => r.madeKind == CitedPlacesRepository.quiz).single.place.moment?.ms, 0);
    });

    test('nothing is made of a locked note', () async {
      await lock();
      final model = FakeModel('text');
      await expectLater(SpokenMaker(repo, AiService(providers: [model])).summary(lecture, rec.id, AiCancel()), throwsStateError);
      expect(model.prompts, isEmpty);
    });
  });

  test('the margin shows what was said beside writing made while the recording ran, and asks for no blocks without a transcript', () {
    var heard = const <MarkedRecording>[];
    var asked = 0;
    final marks = SaidMarks(
      recordings: () => heard,
      blocks: (marked) {
        asked++;
        return [(key: 'b', page: 0, bounds: const Rect.fromLTWH(0, 0, 10, 10), ids: {'s1'})];
      },
      play: (_, _) {},
    );
    expect(marks.marks(), isEmpty);
    expect(asked, 0);
    heard = const [MarkedRecording(audioId: 'a', durationMs: 60000, marks: [SoundMark('s1', 0, 20000)], transcript: RecordingTranscript(complete: true, doneMs: 60000, segments: [HeardSegment(18000, 22000, 'this line')]))];
    final mark = marks.marks().single;
    expect((mark.kind, mark.block, mark.page), ('said', 'b', 0));
  });

  testWidgets('the search finds what was said and leads to the moment', (tester) async {
    await tester.runAsync(make);
    addTearDown(() => tester.runAsync(end));
    (String, String, int)? played;
    await tester.pumpWidget(MaterialApp(home: SearchView(repository: repo, onOpen: (_, _, _) {}, onOpenMoment: (note, sound, ms) => played = (note, sound, ms))));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.enterText(find.byKey(const ValueKey('search-field')), 'osmosis');
    await tester.pump(const Duration(milliseconds: 400));
    // (the files and the database answer one after the other)
    for (var i = 0; i < 20 && find.byKey(ValueKey('search-hit-$lecture-0')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    await tester.tap(find.byKey(ValueKey('search-hit-$lecture-0')));
    expect(played, (lecture, rec.id, 50000));
    await tester.pumpWidget(const SizedBox());
    // (the tap keeps the search in the history: that is written before the database is closed)
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
  });

  testWidgets('a line of a transcript has the shared selection menu; in a locked note it can only be copied and corrected', (tester) async {
    await tester.runAsync(make);
    addTearDown(() => tester.runAsync(end));
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    SelectionReading? asked;
    Future<void> open(Key key) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AudioPanel(key: key, noteId: lecture, audio: audio, player: FakePlayer(), canMakeReading: Future.value(false), actions: (r) => SharedHandlers(ask: () => asked = r, makeCards: () {})),
        ),
      ));
      await settle();
      await tester.tap(find.byKey(ValueKey('transcript-toggle-${rec.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('line-menu-${rec.id}-50000')));
      await tester.pumpAndSettle();
    }

    await open(const ValueKey('open'));
    expect(find.byKey(const ValueKey('selection-makeCards')), findsOneWidget);
    expect(find.byKey(const ValueKey('selection-copy')), findsOneWidget);
    expect(find.byKey(const ValueKey('line-correct')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('selection-ask')));
    await tester.pumpAndSettle();
    expect((asked!.kind, asked!.audioId, asked!.at), (SelectionKind.transcriptLine, rec.id, 50000));

    await tester.runAsync(lock);
    await open(const ValueKey('locked'));
    expect(find.byKey(const ValueKey('selection-ask')), findsNothing);
    expect(find.byKey(const ValueKey('selection-makeCards')), findsNothing);
    expect(find.byKey(const ValueKey('selection-copy')), findsOneWidget);
  });
}
