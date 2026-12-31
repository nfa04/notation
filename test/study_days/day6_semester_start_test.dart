import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/timetable.dart';
import 'package:notes/screens/course_header.dart';
import 'package:notes/screens/course_outline_screen.dart';
import 'package:notes/screens/course_plan_actions.dart';

import '../fake_study_calendar.dart';
import '../support/temp_dir.dart';
import 'study_day.dart';

/// Day 6, the start of a semester: the outline of a course is pasted, which gives its graded parts and lectures, the study plan of the
/// first exam is made from there, and the course says what comes next and how ready one is.
void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('Day 6: from the outline to the study plan of the first exam', (tester) async {
    screen(tester, const Size(1200, 1800));
    late NoteRepository repo;
    late CardRepository cards;
    late CourseRepository courses;
    late TimetableRepository timetable;
    late StudyPlanner planner;
    late String folder, noteId;
    final now = DateTime.now();
    final exam = DateTime(now.year, now.month, now.day + 30);
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('day6');
      addTearDown(() => deleteTree(dir));
      final db = await AppDatabase.open(path: '${dir.path}/notes.db');
      repo = NoteRepository(db);
      cards = CardRepository(db);
      courses = CourseRepository(repo.settings);
      timetable = TimetableRepository(repo.settings);
      folder = await repo.createFolder('Algebra');
      noteId = await repo.createNote(title: 'Lecture 1', folderId: folder);
      await cards.addAll(noteId, const [Flashcard('What is a vector?', 'An element of a vector space')]);
      planner = StudyPlanner(repo.settings, cards, TaskRepository(db),
          calendar: FakeStudyCalendar(), readNote: (id) async => NoteShape(noteId: id, title: 'Lecture 1', pdfPages: 20, pdfOutline: const [(title: 'Vectors', level: 1, page: 0)]));
      await planner.load();
    });
    final planning = CoursePlanning(planner: planner, courses: courses, repository: repo, cards: cards);
    final host = CourseOutlineHost(repository: repo, timetable: timetable, planning: planning);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ListenableBuilder(
            listenable: courses,
            builder: (context, _) => Column(children: [
              TextButton(
                  key: const ValueKey('open'),
                  onPressed: () => showCourseDialog(context, courses, courses.of(folder) ?? Course(folderId: folder), outline: host),
                  child: const Text('open')),
              if (courses.of(folder) case final course?) CourseHeader(course: course, courses: courses, noteIds: [noteId], cards: cards, planning: planning, name: 'Algebra'),
            ]),
          ),
        ),
      ),
    ));

    Future<void> tap(String key) async {
      final f = find.byKey(ValueKey(key));
      await waitFor(tester, f, 'there is "$key"');
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pump(const Duration(milliseconds: 100));
    }

    // 1. Paste the outline and keep what was read
    await tap('open');
    await tap('course-outline');
    await tap('outline-from-paste');
    await tester.enterText(find.byKey(const ValueKey('outline-paste-field')), 'Lectures: Tue 10:15-12:00, room B1\nMidterm (30 %): ${exam.toIso8601String().substring(0, 10)}\nFinal exam (70 %)');
    await tap('outline-read');
    await tap('outline-save');
    await waitUntil(tester, () => courses.of(folder)?.parts.length == 2 && timetable.of(folder) != null, 'step 1: the course has its parts and lectures');
    expect([for (final p in courses.of(folder)!.parts) p.name].join(', '), 'Midterm, Final exam');
    final midterm = courses.of(folder)!.parts.first.id;

    // 2. The study plan of the first exam
    await tap('outline-plan');
    await waitFor(tester, find.byKey(ValueKey('study-note-open-$noteId')), 'step 2: the plan starts with the notes of the course');
    await tap('study-see');
    await tap('study-approve');
    await waitUntil(tester, () => courses.links.isNotEmpty, 'step 2: the plan is linked to the exam');
    await tester.pumpAndSettle();
    expect(courses.links[planner.plans.single.id]!.part, midterm);

    // 3. Back on the course, it says what comes next and how ready one is
    await waitFor(tester, find.byKey(ValueKey('course-next-$midterm')), 'step 3: the midterm is next');
    await waitFor(tester, find.byKey(ValueKey('course-plan-open-$midterm')), 'step 3: its plan can be opened');
    await waitFor(tester, find.byKey(ValueKey('course-plan-readiness-$midterm')), 'step 3: with its readiness');
  });
}
