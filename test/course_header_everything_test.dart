import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/app/app_services.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/pdf/question_split.dart';
import 'package:notes/review/ai_role.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/grades.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/mastery_service.dart';
import 'package:notes/review/mock_exam.dart';
import 'package:notes/review/mock_paper.dart';
import 'package:notes/review/problem_sheet.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/timetable.dart';
import 'package:notes/screens/course_header.dart';
import 'package:notes/screens/course_plan_actions.dart';
import 'package:notes/screens/mock_exam_screen.dart';
import 'package:notes/style/app_theme.dart';
import 'package:notes/style/style_service.dart';
import 'package:notes/sync/caldav_remote.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:notes/sync/device_calendar_service.dart';

import 'fake_study_calendar.dart';
import 'study_days/study_day.dart';
import 'support/temp_dir.dart';

/// The header of a course with everything it can hold at once, on a narrow phone with large text: nothing overflows, and every entry
/// can be scrolled to and tapped.
void main() {
  setUpAll(AppDatabase.initFfi);

  for (final width in [320.0, 400.0]) {
    testWidgets('the header with everything on fits ${width.round()} pixels with large text', (tester) async {
      screen(tester, Size(width, 640));
      final now = DateTime.now();
      DateTime day(int ahead) => DateTime(now.year, now.month, now.day + ahead);
      late AppServices services;
      late CourseRepository courses;
      late CardRepository cards;
      late StudyPlanner planner;
      late MasteryService mastery;
      late MockExamRepository exams;
      late PaperReader papers;
      late MasteryRepository log;
      late String folder, noteId;
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('header_all');
        final db = await AppDatabase.open(path: '${dir.path}/n.db');
        addTearDown(() async {
          await db.close();
          await deleteTree(dir);
        });
        final notes = NoteRepository(db);
        final settings = SettingsRepository(db);
        final tasks = TaskRepository(db);
        cards = CardRepository(db);
        courses = CourseRepository(settings);
        log = MasteryRepository(db);
        exams = MockExamRepository(settings);
        papers = PaperReader(db);
        folder = await notes.createFolder('Linear algebra and analytic geometry');
        noteId = await notes.createNote(title: 'Lecture 1', folderId: folder);
        final sheetId = await notes.createNote(title: 'Problem sheet 4', folderId: folder);
        await cards.addAll(noteId, const [Flashcard('What is a vector?', 'An element of a vector space')]);

        planner = StudyPlanner(settings, cards, tasks,
            calendar: FakeStudyCalendar(), readNote: (id) async => NoteShape(noteId: id, title: 'Lecture 1', pdfPages: 20, pdfOutline: const [(title: 'Vectors', level: 1, page: 0)]));
        await planner.load();
        await courses.save(Course(folderId: folder, term: 'Autumn semester', credits: 6, teacher: 'Professor Adalberta Quillington', room: 'HG E 7', eventPattern: 'Linear*', parts: [
          Assessment(id: 'sheets', name: 'Problem sheets', kind: 'assignment', weight: 20, due: day(5)),
          Assessment(id: 'final', name: 'Final examination', kind: 'exam', weight: 40, due: day(30)),
          Assessment(id: 'oral', name: 'Oral examination', kind: 'exam', weight: 20, due: day(40)),
          const Assessment(id: 'mid', name: 'Midterm', kind: 'exam', weight: 20, grade: 61),
        ]));
        // (the plan was made for an earlier day of the exam, so the header asks whether to move it)
        final plan = await planner.approve(await planner.propose(planner.draft(name: 'Final', exam: day(25)).copyWith(units: await planner.unitsOf(noteId), cardSources: () => const {})));
        await courses.linkPlan(folder, 'final', plan.id, day(25));

        final sheets = ProblemSheetRepository(LearningRepository(db));
        await sheets.mark(sheetId, SheetSplit([for (var i = 0; i < 5; i++) SheetCut(page: 0, y: 0.1 + i * 0.15, label: '${i + 1}')], recognised: true), 1);
        for (final p in (await sheets.of(sheetId))!.problems.take(3)) {
          await sheets.setState(p, ProblemState.done);
        }
        await sheets.linkPart(sheetId, 'sheets');

        final timetable = TimetableRepository(settings);
        await timetable.save(Timetable(folderId: folder, slots: [TimetableSlot(id: 's', weekday: now.weekday, startMinutes: 615, endMinutes: 720)]));
        mastery = MasteryService(cards: cards, log: log);
        await mastery.refresh();
        services = AppServices(
            repository: notes,
            tasks: tasks,
            cards: cards,
            mastery: log,
            planner: planner,
            courses: courses,
            papers: papers,
            timetable: timetable,
            aiRoles: AiRoleRepository(settings),
            caldav: CalDavService(settings, tasks),
            device: DeviceCalendarService(settings),
            style: StyleService.inMemory(),
            appTheme: AppTheme.inMemory());
      });
      addTearDown(mastery.dispose);
      final ids = [noteId];
      await tester.runAsync(() async => ids.addAll([for (final n in await services.repository.listNotes()) if (n.id != noteId) n.id]));

      await tester.pumpWidget(AppScope(
        services: services,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.6)), child: child!),
          home: Scaffold(
            body: ListView(padding: const EdgeInsets.all(12), children: [
              CourseHeader(
                course: courses.of(folder)!,
                courses: courses,
                noteIds: ids,
                cards: cards,
                name: 'Linear algebra and analytic geometry',
                shared: sharedCourseLabel(given: false, owner: 'Professor Adalberta Quillington'),
                events: (from, to) async => [DayEvent(title: 'Linear algebra', start: now.add(const Duration(days: 2)), end: null, allDay: false, calendarName: 'Study', color: null, repeats: false)],
                onAddTask: (title, due) async {},
                exams: exams,
                examTools: ExamTools(papers: papers, mastery: log),
                mastery: mastery,
                onStudyNow: () {},
                onAsk: () {},
                planning: CoursePlanning(planner: planner, courses: courses, repository: services.repository, cards: cards),
              ),
            ]),
          ),
        ),
      ));

      Future<void> reach(String key) async {
        final f = find.byKey(ValueKey(key));
        await waitFor(tester, f, 'the header has "$key"');
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        expect(f.hitTestable(), findsOneWidget, reason: '"$key" can be tapped');
        expect(tester.takeException(), isNull, reason: 'at "$key"');
      }

      for (final key in [
        'course-details',
        'course-shared',
        'course-next-lecture',
        'course-timetable',
        'course-lecture-note',
        'course-sheets',
        'course-past-papers',
        'course-study-now',
        'course-ask',
        'course-grade',
        'course-needed',
        'course-recall',
        'course-next-sheets',
        'course-next-final',
        'course-plan-open-final',
        'course-plan-readiness-final',
        'course-plan-moved-final',
        'course-plan-move-final',
        'course-plan-keep-final',
        'course-exam-sheet-final',
        'course-next-oral',
        'course-plan-make-oral',
        'course-exam-sheet-oral',
        'course-cards-due',
        'course-review',
        'course-mock-exam',
      ]) {
        await reach(key);
      }
      expect(find.textContaining('3 of 5'), findsOneWidget);

      // and behind "Course details": the outline, how the assistant helps, and the graded parts
      await reach('course-details');
      await tester.tap(find.byKey(const ValueKey('course-details')));
      await tester.pump(const Duration(milliseconds: 100));
      for (final key in ['course-outline', 'course-ai-role', 'course-add-part', 'course-part-final', 'course-save']) {
        await reach(key);
      }

      // the long values of the two dropdowns are readable in full: in the box, and in the menu
      for (final (key, value) in [('course-ai-role', AiRole.youFirst.title), ('course-scale', courses.of(folder)!.scale.label)]) {
        await reach(key);
        final field = find.byKey(ValueKey(key));
        final said = find.descendant(of: field, matching: find.text(value));
        final box = tester.getRect(field), words = tester.getRect(said);
        expect(words.top >= box.top && words.bottom <= box.bottom && words.right <= box.right, isTrue, reason: '"$value" is inside its box');
        expect(tester.renderObject<RenderParagraph>(find.descendant(of: said, matching: find.byType(RichText))).didExceedMaxLines, isFalse);
        await tester.tap(field);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'the menu of "$key"');
        await tester.tap(find.text(value).last);
        await tester.pumpAndSettle();
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
}
