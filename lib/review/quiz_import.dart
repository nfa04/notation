import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import '../ai/note_ai.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../core/hlc.dart';
import 'quiz.dart';

/// The quizzes kept with notes (the `note_ai` rows of kind `quiz`, which older versions read) as saved quizzes. Ids and versions come from
/// the content alone, so that two devices make the same rows, and an edit or a removal made later wins over them. The rows of `note_ai`
/// stay. Nothing is taken from a locked note: its quiz stays with it.

/// The id of the saved quiz of the note [noteId] with the text [content].
String noteQuizId(String noteId, String content) => 'n${sha256.convert(utf8.encode('$noteId\u0000$content')).toString().substring(0, 31)}';

/// Takes over the quiz of [row] and gives back its id; null: the note is locked or gone, or the text has no questions. With [revive] a quiz
/// that was removed is written again (the person asked for the quiz of the note).
Future<String?> importNoteQuiz(QuizRepository quizzes, NoteRepository notes, NoteAiRow row, {String? title, bool revive = false}) async {
  if (await notes.locks.lockModeOf(row.noteId) != 0) return null;
  final id = noteQuizId(row.noteId, row.content);
  final asked = parseQuiz(row.content);
  if (asked.isEmpty) return null;
  final header = await quizzes.store.get(id, includeRemoved: true);
  if (header != null && !(revive && header.removed) && await quizzes.store.get('$id#${asked.length}', includeRemoved: true) != null) return id;
  var name = title ?? (await notes.listNotes()).where((n) => n.id == row.noteId).firstOrNull?.title;
  if (name == null) return null;
  name = isUntitled(name) ? 'Quiz' : name.trim().substring(0, math.min(name.trim().length, 120));
  final quiz = Quiz(id: id, name: name, origin: Quiz.fromNote);
  final questions = [
    for (final (i, q) in asked.indexed)
      QuizItem(id: '$id#${i + 1}', type: QuizType.choice, prompt: q.question, options: q.choices, correct: [q.answer], explanation: q.why, noteId: row.noteId, order: i + 1.0),
  ];
  if (header != null && header.removed) {
    if (!revive) return id;
    final grp = 'q:$id';
    await quizzes.store.put(grp, 'quiz', quiz.toData(), id: id);
    for (final q in questions) {
      await quizzes.store.put(grp, 'question', q.toData()..removeWhere((_, v) => v == null), id: q.id);
    }
    return id;
  }
  await quizzes.importIfAbsent(quiz, questions, hlc: Hlc.fromMs(row.createdAt.millisecondsSinceEpoch));
  return id;
}

/// Takes over every quiz kept with a note that is there and not locked.
Future<void> importNoteQuizzes(QuizRepository quizzes, NoteRepository notes) async {
  final rows = await notes.ai.ofKind(NoteAiKind.quiz.id);
  if (rows.isEmpty) return;
  final titles = {for (final n in await notes.listNotes()) if (!n.locked) n.id: n.title};
  for (final row in rows) {
    final title = titles[row.noteId];
    if (title != null) await importNoteQuiz(quizzes, notes, row, title: title);
  }
}
