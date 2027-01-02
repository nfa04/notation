import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/automations/automation.dart';
import 'package:notes/automations/automation_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/pdf_note.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/editor/text_box_editing.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/search_view.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:notes/style/stylus_settings.dart';
import 'package:notes/transcript/recording_transcriber.dart';
import 'package:notes/transcript/recording_transcription.dart';
import 'package:notes/models/transcript.dart';
import 'package:pdf/pdf.dart' show PdfPageFormat;
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';

import '../audio_ui_test.dart' show FakePlayer;
import '../close_editor.dart';
import '../ink_prefetch_test.dart' show FakeReader;
import '../lecture_test.dart' show FakeMic;
import '../question_mark_test.dart' show question, writtenWord;
import '../support/fake_model.dart';
import '../support/native_libs.dart';
import '../support/temp_dir.dart';
import 'study_day.dart';

/// Day 1 of Part A, a lecture: slides are opened and written beside while the lecture is recorded, a "?" is put by what is not
/// understood, what the lecturer said can be found, and the rules that run on closing the note leave nothing written out.
const _first = 'eigenvalues of a triangular matrix';
const _last = 'the determinant is zero exactly when the matrix is singular';
const _said = 'the trace of a matrix is the sum of its eigenvalues';

/// What the scripted handwriting reader makes of a block, by where it was written.
String _reading(List<DrawingStroke> strokes) {
  final at = strokes.first.points.first;
  return at.dx > 450 ? '?' : (at.dy < 400 ? _first : _last);
}

/// Hears one line, the same in every recording.
class _Transcriber implements RecordingTranscriber {
  @override
  bool get ready => true;
  @override
  String get model => 'scripted';
  @override
  Future<void> transcribe(Uint8List wav,
      {required double from, String? language, required void Function(List<TranscriptSegment> heard, double done, String language) onPiece, required bool Function() shouldStop}) async {
    onPiece(const [TranscriptSegment(0, 5, _said)], 30, 'en');
  }
}

/// Lets what was tapped open and what it loads arrive. Not [WidgetTester.pumpAndSettle]: a page of the PDF shows a spinner until it has
/// been drawn, which takes real time, and a spinner never settles.
Future<void> _frames(WidgetTester tester, {int rounds = 12}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  final pdfium = pdfiumLibrary();

  testWidgets('Day 1: record beside the slides, ask with a "?", find what was said, and lose nothing on closing', skip: !pdfium.existsSync(), timeout: const Timeout(Duration(minutes: 5)), (tester) async {
    Pdfrx.pdfiumModulePath = pdfium.absolute.path;
    screen(tester, const Size(1600, 1400)); // (the whole slide, to its last line)
    late NoteRepository repo;
    late CardRepository cards;
    late AudioRepository audio;
    late String id;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('day1');
      addTearDown(() => deleteTree(dir));
      final db = await AppDatabase.open(path: '${dir.path}/notes.db');
      repo = NoteRepository(db);
      cards = CardRepository(db);
      audio = AudioRepository(db, root: () async => Directory('${dir.path}/audio'));
      final slides = pw.Document()..addPage(pw.Page(pageFormat: const PdfPageFormat(800, 600), build: (_) => pw.Text('Lecture 7: Matrices', style: const pw.TextStyle(fontSize: 24))));
      final file = File('${dir.path}/slides.pdf')..writeAsBytesSync(await slides.save());
      id = await createNoteFromPdf(repo, file.path, directory: Directory('${dir.path}/pdfs'));
    });
    final mic = FakeMic();
    final reader = FakeReader(_reading);
    String respond(String prompt) => prompt.toLowerCase().contains('flashcard') ? 'Q: When is the determinant zero?\nA: When the matrix is singular.' : 'A summary of the lecture on matrices.';
    final model = FakeModel()..respond = (p) => respond('${p.system}\n${p.user}');
    final ai = AiService(providers: [model]);
    await tester.pumpWidget(MaterialApp(
      home: FixedPageNoteEditor(
        noteId: id,
        repository: repo,
        cards: cards,
        audio: audio,
        soundPlayer: FakePlayer.new,
        lectureMic: () => mic,
        handwriting: reader,
        ai: ai,
        stylus: StylusSettings.inMemory(questionMark: true),
      ),
    ));
    await waitFor(tester, find.byKey(const ValueKey('page-0')), 'step 1: the slides open');
    await _frames(tester, rounds: 40);

    // 1. Press "Record while writing" and write next to the slide
    await tester.tap(find.byKey(const ValueKey('sound-button')));
    await _frames(tester);
    await tester.tap(find.byKey(const ValueKey('sound-mode-record')));
    await _frames(tester);
    expect(mic.recording, isTrue, reason: 'step 1: recording');
    await tester.tap(find.text('Draw'));
    await _frames(tester);
    mic.heard = const Duration(seconds: 3);
    for (final s in writtenWord(const Offset(150, 300))) {
      await penLine(tester, s.points);
    }

    // 2. Write "?" next to what is not clear: it becomes a mark, and the mark asks about the writing beside it
    mic.heard = const Duration(seconds: 5);
    for (final s in question(const Offset(500, 285))) {
      await penLine(tester, s.points);
    }
    final mark = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('margin-mark-question:'));
    await waitFor(tester, mark, 'step 2: the "?" makes a mark in the margin');
    await letRead(tester, 4000); // (the writing is read while the note is open)
    await tester.tap(mark);
    await waitFor(tester, find.byKey(const ValueKey('assistant-quote')), 'step 2: the mark opens the assistant');
    expect(find.descendant(of: find.byKey(const ValueKey('assistant-quote')), matching: find.text(_first)), findsOneWidget, reason: 'step 2: about the writing beside the "?"');
    await tapWhenThere(tester, find.byKey(const ValueKey('assistant-close')), 'step 2: the assistant has slid in and can be closed');
    await _frames(tester);

    mic.heard = const Duration(seconds: 12);
    await tester.tap(find.byKey(const ValueKey('sound-button')));
    await waitFor(tester, find.textContaining('Kept the sound with'), 'step 1: the recording is kept with what was written during it');
    expect(await real(tester, () => audio.marksOf(id), 'step 1: the marks are read'), isNotEmpty);

    // 4. (first half) A last line is written and the note is closed at once: it is not read yet
    for (final s in writtenWord(const Offset(150, 450))) {
      await penLine(tester, s.points);
    }
    await closeEditor(tester);
    await letRead(tester, 500); // (what the editor keeps as it closes goes to the database)
    await waitStored<int>(tester, () async => (await repo.loadNote(id))!.strokes[0]?.length ?? 0, (n) => n == 10, 'step 4: the writing is saved');
    expect((await real(tester, () => repo.text.inkTexts(id), 'step 4: the readings are read')).map((t) => t.text), isNot(contains(_last)), reason: 'step 4: the last line was not read while the note was open');

    // 4. The rules make a summary and flashcards of the closed note, with the line written in the last seconds
    await real(tester, () async {
      final automations = AutomationService(repo, TaskRepository(repo.database), ai: ai, cards: cards, readInk: reader.recognize, inkReady: () => true);
      await automations.load();
      await automations.add(const Automation(id: 'summary', event: AutomationEvent.noteClosed, action: AutomationAction.summarizeToBox));
      await automations.add(const Automation(id: 'cards', event: AutomationEvent.noteClosed, action: AutomationAction.makeFlashcards));
      await automations.run(AutomationEvent.noteClosed, noteId: id, title: 'slides');
      await automations.assistantDone;
      automations.dispose();
    }, 'step 4: the rules of closing the note run to their end');
    final asked = [for (final p in model.prompts) '${p.system}\n${p.user}'];
    expect(asked.where((p) => p.contains(_last) && p.toLowerCase().contains('flashcard')), isNotEmpty, reason: 'step 4: the flashcards are made with the last line');
    expect(asked.where((p) => p.contains(_last) && !p.toLowerCase().contains('flashcard')), isNotEmpty, reason: 'step 4: and so is the summary');
    expect(await real(tester, () => cards.all(source: id), 'step 4: the cards are read'), hasLength(1), reason: 'step 4: the flashcard is kept');
    expect(await real(tester, () async => (await repo.loadNote(id))!.textBoxes.values.expand((b) => b).map((b) => b.controller.text).join('\n'), 'step 4: the note is read'), contains('A summary of the lecture'), reason: 'step 4: the summary is in the note');

    // 3. What the lecturer said is written down once the note is closed, found by the search, and shown beside the writing
    final transcription = RecordingTranscription(audio: audio, transcriber: _Transcriber(), wanted: () async => true, onPower: () async => true, busy: () => false, quiet: Duration.zero, background: true);
    addTearDown(transcription.dispose);
    expect(await real(tester, transcription.tick, 'step 3: the transcription runs to its end'), 1, reason: 'step 3: the recording is written down by itself');
    String? opened;
    await tester.pumpWidget(MaterialApp(home: SearchView(repository: repo, onOpen: (note, SearchQuery q, page) => opened = note, onOpenMoment: (note, audioId, ms) => opened = note)));
    await tester.enterText(find.byKey(const ValueKey('search-field')), 'sum of its eigenvalues');
    await tester.pump(const Duration(milliseconds: 500));
    final hit = find.byKey(ValueKey('search-hit-$id-0'));
    await waitFor(tester, hit, 'step 3: the search finds what was only said');
    await tester.tap(hit);
    expect(opened, id);
    await tester.pumpWidget(const SizedBox());

    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: UniqueKey(), noteId: id, repository: repo, cards: cards, audio: audio, soundPlayer: FakePlayer.new)));
    final said = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('margin-mark-said:'));
    await waitFor(tester, said, 'step 3: the writing made during the lecture shows that something was said');
    await tapWhenThere(tester, said.first, 'step 3: the mark can be tapped');
    await _frames(tester);
    expect(find.textContaining(_said), findsOneWidget, reason: 'step 3: and what');
    expect(find.byKey(const ValueKey('margin-said-play-0')), findsOneWidget);
    await tester.tapAt(const Offset(10, 600));
    await _frames(tester);
    await letRead(tester, 500);
    await closeEditor(tester);
  });
}
