import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notation_content/audio/sound_marks.dart';
import 'package:notes/audio/wav.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notation_content/data/note_file.dart' show sameNoteContent;
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/tag_repository.dart';
import 'package:notes/export/library_backup.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/quiz.dart';
import 'package:notes/review/study_planner.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/quick_seal.dart';
import 'support/temp_dir.dart';

/// The restore drill: a library with one of everything that matters is backed up with the app's own backup and restored into an empty
/// one, and everything must be there again, equal. What the backup leaves out on purpose is listed in `library_backup.dart`.
class _Lib {
  final Directory dir;
  final Database db;
  final NoteRepository repo;
  final NoteFileService files;
  final AudioRepository audio;
  late final LibraryBackup backup = LibraryBackup(repo, files)..sealKdf = quickSealKdf;

  _Lib(this.dir, this.db, this.repo, this.files, this.audio);

  static Future<_Lib> make(String name, Directory root) async {
    final dir = await Directory('${root.path}/$name').create(recursive: true);
    final db = await AppDatabase.open(path: '${dir.path}/n.db');
    final repo = NoteRepository(db);
    final files = NoteFileService(repo, supportDirectory: () async => dir);
    final audio = AudioRepository(db, root: () async => Directory('${dir.path}/audio'));
    files.audio = audio;
    return _Lib(dir, db, repo, files, audio);
  }

  Future<List<Map<String, Object?>>> rows(String table, [String order = 'rowid']) => db.rawQuery('SELECT * FROM $table ORDER BY $order');
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('restore_drill'));
  tearDown(() => deleteTree(root));

  test('everything that matters comes back from a library backup, equal', () async {
    final a = await _Lib.make('a', root);
    final b = await _Lib.make('b', root);
    final repo = a.repo;
    final now = DateTime.now().millisecondsSinceEpoch;

    // folders (a course and a folder in it), tags, notes with ink and text, a PDF note
    final course = await repo.createFolder('Biology course');
    final folder = await repo.createFolder('Week 1', parentId: course);
    await repo.createNote(title: 'Cells', folderId: folder, id: 'note-cells');
    final cells = (await repo.loadNote('note-cells'))!;
    cells.documentText = 'Mitochondria are the powerhouse of the cell';
    cells.strokes = {
      0: [
        DrawingStroke(id: 's1', color: Colors.blue, width: 2.5, points: [const Offset(1, 1), const Offset(20, 30), const Offset(40, 35)]),
        DrawingStroke(id: 's2', color: Colors.black, width: 1, points: [const Offset(5, 5), const Offset(9, 80)]),
      ],
    };
    await repo.saveNote(cells);
    await repo.setFavorite('note-cells', true);
    await TagRepository(a.db).setTags('note-cells', ['biology/cells', 'exam']);
    await repo.createNote(title: 'Slides', id: 'note-pdf');
    final pdfBytes = utf8.encode('%PDF-1.4 fake pdf of the slides');
    final pdf = File('${a.dir.path}/slides.pdf')..writeAsBytesSync(pdfBytes);
    final slides = (await repo.loadNote('note-pdf'))!
      ..pdfName = 'slides.pdf'
      ..pdfPath = pdf.path
      ..pdfPageCount = 3;
    await repo.saveNote(slides);

    // flashcards: a text card with review history, a card made from a picture, an Anki card; a deck setting on one
    final cards = CardRepository(a.db);
    final png = Uint8List.fromList(List.generate(300, (i) => (i * 13) % 251));
    final picture = await cards.putPicture(png, width: 10, height: 10);
    await cards.addAll('note-cells', [const Flashcard('Powerhouse?', 'Mitochondria'), RegionCard(picture: picture, width: 10, height: 10).card(answer: 'nucleus')]);
    await cards.addAll('anki:Deck', [const Flashcard('Q', 'A')]);
    final cardId = (await a.db.query('review_cards', where: 'front = ?', whereArgs: ['Powerhouse?'])).single['id'] as String;
    await a.db.insert('review_log', {'card_id': cardId, 'at': now - 3 * 86400000, 'recall': 3});
    await a.db.insert('review_log', {'card_id': cardId, 'at': now - 86400000, 'recall': 1});
    await a.db.update('review_cards', {'reps': 2, 'lapses': 1, 'interval': 4.0, 'stability': 3.5, 'difficulty': 6.25, 'last_review': now - 86400000}, where: 'id = ?', whereArgs: [cardId]);
    final learning = LearningRepository(a.db);
    await learning.setSuspended([cardId], true);

    // what quizzes showed, and a saved quiz
    final mastery = MasteryRepository(a.db);
    await mastery.addAll([
      MasteryEntry.now('note-cells', 0.8, page: 0),
      MasteryEntry.now('note-cells', 0.4, kind: MasteryEntry.mock, ref: 'exam-1'),
    ]);
    final quizId = await QuizRepository(learning).create(
        name: 'Cells quiz', courseId: course, questions: [QuizItem(type: QuizType.free, prompt: 'What is the powerhouse?', answer: 'Mitochondria', noteId: 'note-cells', page: 0)]);

    // a study plan (kept as the planner keeps it: a setting under its own key)
    const planJson = '{"id":"123","name":"Biology","exam":"2026-12-20"}';
    await repo.settings.set('${StudyPlanner.planPrefix}123', planJson);

    // a recording with the marks of what was written while it ran
    final rec = await a.audio.add('note-cells', wavFromMuLaw(Uint8List.fromList(List.generate(800, (i) => 0x80 + i % 40)), 8000), title: 'Lecture');
    await a.audio.saveMarks('note-cells', rec.id, [const SoundMark('s1', 0, 250), const SoundMark('s2', 0, 900)]);

    // a saved graph
    await a.db.insert('saved_graphs', {'uid': 'g-1', 'name': 'Cells graph', 'mode': 'notes', 'folder_id': course, 'built_at': now, 'updated_at': now, 'payload': '{"nodes":[1,2,3]}'});

    final summary = await a.backup.write('${root.path}/out/drill.notationbackup');
    expect(summary.warnings, isEmpty);
    await b.backup.restore(summary.path);

    // notes: same list, same content (ink, text, PDF), same times, favourites and places
    List<Object?> listed(List<dynamic> l) => [for (final n in l) (n.id, n.title, n.folderId, n.favorite, n.lockMode)]..sort((x, y) => '$x'.compareTo('$y'));
    expect(listed(await b.repo.listNotes()), listed(await a.repo.listNotes()));
    for (final n in await a.repo.listNotes()) {
      expect(sameNoteContent((await a.files.exportBytes(n.id))!, (await b.files.exportBytes(n.id))!), isTrue, reason: n.title);
      expect(await b.repo.noteTimes(n.id), await a.repo.noteTimes(n.id), reason: n.title);
    }
    final back = (await b.repo.loadNote('note-cells'))!;
    expect(back.documentText, 'Mitochondria are the powerhouse of the cell');
    expect(back.strokes[0]!.map((s) => (s.id, s.points.length)), [('s1', 3), ('s2', 2)]);
    final restoredPdf = (await b.repo.loadNote('note-pdf'))!;
    expect(File(restoredPdf.pdfPath!).readAsBytesSync(), pdfBytes);
    expect(restoredPdf.pdfPageCount, 3);

    // the tables: folders, tags, cards with their history and picture, deck settings, evidence, quizzes, graphs
    for (final t in ['folders', 'note_tags', 'review_cards', 'review_log', 'card_meta', 'card_pictures', 'mastery_log', 'learning_items']) {
      final mine = await a.rows(t);
      expect(mine, isNotEmpty, reason: '$t was filled');
      expect(await b.rows(t), mine, reason: t);
    }
    final graphs = (await b.rows('saved_graphs', 'uid')).map((r) => {...r}..remove('id')).toList();
    expect(graphs, [for (final r in await a.rows('saved_graphs', 'uid')) {...r}..remove('id')]);
    expect(await b.cardBytes(picture), png);
    expect(await QuizRepository(LearningRepository(b.db)).load(quizId), isNotNull);
    expect((await QuizRepository(LearningRepository(b.db)).load(quizId))!.questions.single.prompt, 'What is the powerhouse?');

    // the study plan and the recording with its marks
    expect(await b.repo.settings.get('${StudyPlanner.planPrefix}123'), planJson);
    final marks = await AudioRepository(b.db, root: () async => Directory('${b.dir.path}/audio')).marksOf('note-cells');
    expect({for (final e in marks.entries) e.key: e.value.offsetMs}, {'s1': 250, 's2': 900});
    final recordings = await b.db.query('note_audio', where: 'note_id = ?', whereArgs: ['note-cells']);
    expect(recordings, hasLength(1));
  });
}

extension on _Lib {
  Future<Uint8List?> cardBytes(String id) => CardRepository(db).picture(id);
}
