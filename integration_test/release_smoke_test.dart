// Release smoke test: the features that are new since v0.0.3, in the real app on Linux (real SQLite, files, PDFium, ONNX Runtime plugins).
//   export PATH=$PATH:/home/noel/flutter/bin
//   XDG_DATA_HOME=$DIR SMOKE_DIR=$DIR SMOKE_REPO=$PWD DBUS_SESSION_BUS_ADDRESS=unix:path=$BUS \
//     flutter test integration_test/release_smoke_test.dart -d linux
// $BUS is a private, empty session bus (a `dbus-daemon --config-file` with no service folders), so that the app does not hand over to a
// running copy of itself and the notification plugin can start. (A path that does not exist makes the plugin's start throw, which the
// test binding counts as a failure; the app itself only logs it.)
// The app keeps its notes in XDG_DATA_HOME, so the test refuses to run unless that is a folder inside SMOKE_DIR (the library of the
// person is never touched). No model is downloaded.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:archive/archive.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/automations/automation_service.dart' show NoteEditorHandle;
import 'package:notes/extensions/extension_manifest.dart';
import 'package:notes/extensions/extension_service.dart';
import 'package:notes/extensions/door_results.dart' show InteractiveApi;
import 'package:notes/pdf/open_pdf.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/transcript_import.dart';
import 'package:notes/speech/speech_to_text.dart';
import 'package:notes/transcript/media_source_io.dart';
import 'package:notes/transcript/transcribe_media.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:pure_audio/pure_audio.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/event_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/mock_exam.dart';
import 'package:notes/screens/calendar_view.dart';
import 'package:notes/screens/folder_view.dart';
import 'package:notes/screens/review_view.dart';
import 'package:notes/sync/local_events.dart';
import 'package:notes/main.dart' as app;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final _clock = Stopwatch()..start();
void say(String s) => debugPrint('SMOKE [${(_clock.elapsedMilliseconds / 1000).toStringAsFixed(1)} s] $s');

final results = <String, String>{};
final errors = <String>[];
late NoteRepository repo;
String noteId = '';

/// Waits (in real time, pumping frames) until [finder] finds something.
Future<void> until(WidgetTester t, Finder finder, {Duration timeout = const Duration(seconds: 30), String? what}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isNotEmpty) return;
  }
  throw TestFailure('Did not find ${what ?? finder.describeMatch(Plurality.many)} within $timeout');
}

Future<void> settle(WidgetTester t, [int ms = 400]) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

Future<void> tap(WidgetTester t, Finder f, {int wait = 400}) async {
  await t.ensureVisible(f.first);
  await t.tap(f.first, warnIfMissed: false);
  await settle(t, wait);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late Directory data;

  testWidgets('release smoke', (t) async {
    final root = Platform.environment['SMOKE_DIR'] ?? '';
    final repoDir = Platform.environment['SMOKE_REPO'] ?? Directory.current.path;
    final xdg = Platform.environment['XDG_DATA_HOME'] ?? '';
    if (root.isEmpty || !xdg.startsWith(root)) {
      throw StateError('Refusing to run: XDG_DATA_HOME ($xdg) must be inside SMOKE_DIR ($root).');
    }
    data = await getApplicationSupportDirectory();
    if (!p.isWithin(root, data.path)) throw StateError('Refusing to run: the data directory ${data.path} is not inside $root.');
    say('data directory ${data.path}');
    if (File(p.join(data.path, 'notes.db')).existsSync()) throw StateError('The smoke directory is not empty; delete it first.');

    Future<void> step(String name, Future<void> Function() body) async {
      say('--- $name');
      try {
        await body();
        results[name] = 'PASS';
        final x = t.takeException();
        if (x != null) say('EXCEPTION after $name: $x');
      } catch (e, s) {
        results[name] = 'FAIL: $e';
        say('FAILED $name: $e\n$s');
      }
      say('--- $name: ${results[name]}');
    }

    final binderOnError = FlutterError.onError;
    final binderBuilder = ErrorWidget.builder;
    app.main(); // (void main() async: it is ready when the first screen is there)
    // (the app puts its own handler in place of the test's, a moment after it starts; the test's is put back at once, and says
    // what it sees, so that an error of the app is in the log and does not end the test)
    while (identical(FlutterError.onError, binderOnError)) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    void hook() {
      FlutterError.onError = (d) {
        say('FLUTTERERROR: ${d.exceptionAsString()}\n${d.stack.toString().split('\n').take(8).join('\n')}');
        errors.add(d.exceptionAsString());
        binderOnError?.call(d);
      };
    }

    hook();
    await until(t, find.byKey(const ValueKey('intro')), timeout: const Duration(seconds: 90), what: 'the intro');
    repo = NoteRepository(await AppDatabase.open());

    await step('1 note, ink, title, reopen', () async {
      await tap(t, find.byKey(const ValueKey('intro-skip')), wait: 1500);
      await until(t, find.byKey(const ValueKey('new-note')));
      await tap(t, find.byKey(const ValueKey('new-note')), wait: 1500);
      await until(t, find.byKey(const ValueKey('page-0')));
      final id = (await repo.listNotes()).firstWhere((n) => n.title.isEmpty).id;
      noteId = id;
      await tap(t, find.text('Draw'));
      final origin = t.getTopLeft(find.byKey(const ValueKey('page-0')));
      for (var s = 0; s < 3; s++) {
        final g = await t.startGesture(origin + Offset(120, 150.0 + s * 60), kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton);
        for (var i = 1; i <= 12; i++) {
          await g.moveTo(origin + Offset(120 + i * 15, 150.0 + s * 60 + (i.isEven ? 8 : -8)));
          await t.pump(const Duration(milliseconds: 16));
        }
        await g.up();
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.enterText(find.descendant(of: find.byType(AppBar), matching: find.byType(TextField)).first, 'Smoke note');
      await settle(t, 2500);
      var note = (await repo.loadNote(id))!;
      expect(note.title, 'Smoke note');
      expect(note.strokes[0], hasLength(3), reason: 'three strokes were written');
      say('saved: title ${note.title}, strokes ${note.strokes[0]!.length}, points ${note.strokes[0]!.first.points.length}');
      // leave (close the tab) and open it again from the dashboard
      await tap(t, find.byKey(ValueKey('tab-close-$id')), wait: 1000);
      await until(t, find.text('Smoke note'));
      await tap(t, find.text('Smoke note').first, wait: 1500);
      await until(t, find.byKey(const ValueKey('page-0')));
      final field = find.descendant(of: find.byType(AppBar), matching: find.byType(TextField)).first;
      expect(t.widget<TextField>(field).controller!.text, 'Smoke note');
      note = (await repo.loadNote(id))!;
      expect(note.strokes[0], hasLength(3));
    });


    String tabsAfterStep1 = '';
    await step('8 export the note as PDF, open it with the PDF code', () async {
      tabsAfterStep1 = await repo.settings.get('workspace_tabs') ?? '';
      final editor = t.state(find.byType(FixedPageNoteEditor)) as NoteEditorHandle;
      final out = p.join(root, 'exports');
      await Directory(out).create(recursive: true);
      final path = p.join(out, 'smoke-note.pdf');
      final problem = await editor.exportPdfTo(path);
      expect(problem, isNull, reason: 'the export says what went wrong');
      final bytes = await File(path).readAsBytes();
      say('pdf: ${bytes.length} bytes, starts ${String.fromCharCodes(bytes.take(8))}');
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      expect(String.fromCharCodes(bytes.skip(bytes.length - 64)), contains('%%EOF'));
      await pdfrxFlutterInitialize();
      final doc = await openPdfFile(path);
      say('pdf opens with PDFium: ${doc.pages.length} page(s), first ${doc.pages.first.width.round()} x ${doc.pages.first.height.round()}');
      expect(doc.pages, isNotEmpty);
      // the three strokes are really drawn on the page (PDFium renders it, and not every pixel is white)
      final image = await doc.pages.first.render(fullWidth: 400, fullHeight: 566);
      expect(image, isNotNull);
      final px = image!.pixels;
      var inked = 0;
      for (var i = 0; i + 3 < px.length; i += 4) {
        if (px[i] < 200 || px[i + 1] < 200 || px[i + 2] < 200) inked++;
      }
      image.dispose();
      say('pdf page rendered by PDFium: $inked dark pixels');
      expect(inked, greaterThan(100), reason: 'the ink is in the PDF');
      await doc.dispose();
    });

    Future<void> mount(Widget w) async {
      await t.pumpWidget(MaterialApp(key: UniqueKey(), home: w));
      await settle(t, 800);
    }

    final db = await AppDatabase.open();
    final cards = CardRepository(db, settings: repo.settings);

    await step('2 flashcards: make, review, FSRS state', () async {
      await cards.addAll(noteId, [
        const Flashcard('What is 2 + 2?', '4'),
        const Flashcard('Capital of France?', 'Paris'),
        Flashcard.cloze('The {{c1::sun}} is a {{c2::star}}.', 1),
        Flashcard.cloze('The {{c1::sun}} is a {{c2::star}}.', 2),
      ]);
      expect(await cards.count(source: noteId), 4);
      await mount(ReviewScreen(cards: cards, source: noteId));
      await until(t, find.byKey(const ValueKey('flashcard-flip')));
      expect(find.text('4 left'), findsOneWidget);
      // the ratings, one per card; the card that was missed comes back, and is answered well
      for (final rate in ['again', 'hard', 'good', 'easy', 'good']) {
        await tap(t, find.byKey(const ValueKey('flashcard-flip')), wait: 600);
        expect(find.byKey(const ValueKey('flashcard-back')), findsOneWidget);
        await tap(t, find.byKey(ValueKey('review-$rate')), wait: 700);
      }
      await until(t, find.byKey(const ValueKey('review-done')));
      final rows = await db.query('review_cards', where: 'source = ?', whereArgs: [noteId]);
      expect(rows, hasLength(4));
      for (final r in rows) {
        say('card ${r['front']}: stability ${r['stability']}, difficulty ${r['difficulty']}, reps ${r['reps']}, lapses ${r['lapses']}');
        expect(r['stability'], isNotNull);
        expect(r['difficulty'], isNotNull);
        expect(r['last_review'], isNotNull, reason: 'every card was answered');
      }
      expect(await db.query('review_log'), hasLength(5));
      expect(rows.map((r) => r['kind']).toSet(), {'basic', 'cloze'});
    });

    final courses = CourseRepository(repo.settings);
    await courses.load();
    late String folder;
    final exams = MockExamRepository(repo.settings);

    await step('3 course: folder to course, graded part, header', () async {
      folder = await repo.createFolder('Linear Algebra');
      final l1 = await repo.createNote(title: 'Lecture 1', folderId: folder);
      final l2 = await repo.createNote(title: 'Lecture 2', folderId: folder);
      await cards.addAll(l1, const [Flashcard('Q1', 'A1'), Flashcard('Q2', 'A2'), Flashcard('Q3', 'A3')]);
      await cards.addAll(l2, const [Flashcard('Q4', 'A4'), Flashcard('Q5', 'A5')]);
      await mount(FolderView(
        repository: repo,
        onOpenNote: (_) {},
        courses: courses,
        cards: cards,
        exams: exams,
        events: (from, to) async => [],
        onAddTask: (title, due) async {},
      ));
      await until(t, find.byTooltip('Folder actions'));
      await tap(t, find.byTooltip('Folder actions'));
      await tap(t, find.text('Make this a course'));
      await t.enterText(find.byKey(const ValueKey('course-term')), 'Autumn 2026');
      await t.enterText(find.byKey(const ValueKey('course-credits')), '6');
      await tap(t, find.byKey(const ValueKey('course-scale')));
      await tap(t, find.text('Swiss (1-6, 6 best)').last);
      await t.enterText(find.byKey(const ValueKey('course-target')), '5');
      for (final (name, weight, points) in [('Midterm', '40', '27'), ('Final', '60', '')]) {
        await tap(t, find.byKey(const ValueKey('course-add-part')));
        await t.enterText(find.byKey(const ValueKey('part-name')), name);
        await t.enterText(find.byKey(const ValueKey('part-weight')), weight);
        if (points.isNotEmpty) {
          await t.enterText(find.byKey(const ValueKey('part-points')), points);
          await t.enterText(find.byKey(const ValueKey('part-max')), '30');
        }
        await settle(t, 200);
        await tap(t, find.byKey(const ValueKey('part-save')));
      }
      await tap(t, find.byKey(const ValueKey('course-save')), wait: 1200);
      final course = courses.of(folder)!;
      expect([course.term, course.credits, course.target], ['Autumn 2026', 6, 5]);
      expect(course.parts.map((p) => p.name), ['Midterm', 'Final']);
      expect(find.byKey(const ValueKey('course-header')), findsOneWidget);
      expect(find.text('5.5'), findsOneWidget, reason: 'the midterm, 27 of 30 on the Swiss scale');
      expect(find.text('For 5: 4.67 on average on what is left.'), findsOneWidget);
      expect(find.text('5 cards to review'), findsOneWidget);
      final again = CourseRepository(repo.settings);
      await again.load();
      expect(again.of(folder)!.parts, hasLength(2), reason: 'kept in the settings');
    });

    await step('4 practice exam: start, answer, hand in, mark, mistakes back to reviews', () async {
      await tap(t, find.byKey(const ValueKey('course-mock-exam')), wait: 800);
      await tap(t, find.byKey(const ValueKey('exam-start')), wait: 1200);
      await until(t, find.byKey(const ValueKey('exam-answer')));
      await t.enterText(find.byKey(const ValueKey('exam-answer')), 'my answer');
      await tap(t, find.byKey(const ValueKey('exam-flag')));
      await tap(t, find.byKey(const ValueKey('exam-hand-in')), wait: 1000);
      await until(t, find.byKey(const ValueKey('exam-solution')));
      final marks = ['exam-mark-right', 'exam-mark-wrong', 'exam-mark-partly'];
      var done = 0;
      while (find.byKey(const ValueKey('exam-score')).evaluate().isEmpty && done < 12) {
        await tap(t, find.byKey(ValueKey(marks[done % 3])), wait: 700);
        done++;
      }
      await until(t, find.byKey(const ValueKey('exam-score')));
      say('exam: $done questions marked, score ${(t.widget(find.byKey(const ValueKey('exam-score'))) as dynamic).data}');
      expect(find.byKey(const ValueKey('exam-grade')), findsOneWidget);
      final reviewed = (await cards.all()).where((c) => c.schedule.lastReview != null && c.source != noteId).length;
      say('cards of the course answered again by the exam: $reviewed');
      expect(reviewed, greaterThan(0), reason: 'wrong and partly right questions go back to the card reviews');
      final saved = courses.of(folder)!;
      expect(saved.parts.length, 3, reason: 'the practice exam is kept with the course (not counted)');
      expect(saved.parts.last.counts, isFalse);
      await tap(t, find.byKey(const ValueKey('exam-done')), wait: 800);
    });

    await step('5 calendar: event with weekly repeat and reminder, edit, move calendar', () async {
      final events = EventRepository(db);
      await events.calendars();
      final other = await events.createCalendar('Uni');
      await mount(CalendarView(repository: TaskRepository(db), local: events));
      await until(t, find.byKey(const ValueKey('new-event')));
      await tap(t, find.byKey(const ValueKey('new-event')), wait: 800);
      await t.enterText(find.byKey(const ValueKey('event-title')), 'Study group');
      await tap(t, find.byKey(const ValueKey('event-add-alarm')));
      await tap(t, find.text('10 min before'));
      await tap(t, find.byKey(const ValueKey('event-repeat')));
      await tap(t, find.text('Every week').last);
      await tap(t, find.byKey(const ValueKey('event-save')), wait: 1200);
      var all = await db.query('local_events', where: 'deleted_at IS NULL');
      expect(all, hasLength(1));
      var e = (await events.event(all.single['id'] as String))!;
      say('event: ${e.title} ${e.start} rrule ${e.rrule} alarms ${e.alarms} calendar ${e.calendarId}');
      expect(e.rrule, startsWith('FREQ=WEEKLY'));
      expect(e.alarms, [10]);
      // it is in the day list; edit it
      await tap(t, find.textContaining('Study group').last, wait: 800);
      await tap(t, find.byKey(const ValueKey('event-edit')), wait: 800);
      await t.enterText(find.byKey(const ValueKey('event-title')), 'Study group (Uni)');
      await tap(t, find.byKey(const ValueKey('event-calendar')));
      await tap(t, find.text('Uni').last);
      await tap(t, find.byKey(const ValueKey('event-save')), wait: 1200);
      // (moving to another calendar makes the event there and takes the old one out: it has a new id)
      all = await db.query('local_events', where: 'deleted_at IS NULL');
      expect(all, hasLength(1), reason: 'moved, not copied');
      e = (await events.event(all.single['id'] as String))!;
      say('edited: ${e.title} calendar ${e.calendarId} (Uni is $other)');
      expect(e.title, 'Study group (Uni)');
      expect(e.calendarId, other, reason: 'moved to the other calendar');
      expect(e.rrule, startsWith('FREQ=WEEKLY'));
      expect(e.alarms, [10]);
      // it shows on the right days: every week from its start, nowhere else
      final from = e.start.subtract(const Duration(days: 1)), to = e.start.add(const Duration(days: 29));
      final shown = expandLocalEvent(e, from, to, calendarName: 'Uni', key: 'local:${e.calendarId}');
      say('shows on ${[for (final x in shown) x.start.toString().substring(0, 10)]}');
      expect(shown.map((x) => x.start.difference(e.start).inDays), [0, 7, 14, 21, 28]);
      expect(shown.every((x) => x.start.weekday == e.start.weekday), isTrue);
      final alarms = await localEventAlarms(events, e.start.subtract(const Duration(days: 1)), e.start.add(const Duration(days: 15)));
      expect(alarms.where((a) => a.title == 'Study group (Uni)'), isNotEmpty, reason: 'its reminders are scheduled');
    });

    await step('6 transcript: decode real audio, no speech model says so', () async {
      final fixtures = p.join(repoDir, 'pure_audio', 'test', 'fixtures');
      final speech = SpeechToText(settings: repo.settings);
      await speech.load();
      expect(speech.installed, isFalse, reason: 'no model is downloaded in the data folder of the test');
      for (final name in ['m_mono_16k.mp3', 'o_hybrid_mono.opus', 'aac_mono_22k.m4a']) {
        final file = p.join(fixtures, name);
        final source = await openFileSource(file);
        try {
          final audio = await openAudio(source);
          var samples = 0;
          await for (final chunk in mono16k(audio)) {
            samples += chunk.length;
          }
          say('decoded $name: ${audio.seconds?.toStringAsFixed(2)} s declared, $samples samples at 16 kHz (${(samples / 16000).toStringAsFixed(2)} s)');
          expect(samples, greaterThan(16000), reason: '$name gives more than a second of sound');
        } finally {
          await source.close();
        }
      }
      // the transcript code: decoding works, then the missing model is a StateError (the dialog turns it into "not downloaded yet")
      final source = await openFileSource(p.join(fixtures, 'm_mono_16k.mp3'));
      try {
        await expectLater(transcribeMedia(speech, source, name: 'm_mono_16k.mp3'), throwsA(isA<StateError>().having((e) => e.message, 'message', contains('not downloaded'))));
      } finally {
        await source.close();
      }
      // the dialog is offered with the speech reader (its file picker is the system's: it cannot be driven here)
      await mount(Builder(
        builder: (context) => TextButton(
          key: const ValueKey('go'),
          onPressed: () => showTranscriptImport(context, repository: repo, onOpenNote: (_) {}, speech: speech),
          child: const Text('go'),
        ),
      ));
      await tap(t, find.byKey(const ValueKey('go')), wait: 800);
      expect(find.byKey(const ValueKey('transcript-media')), findsOneWidget);
      // pasted captions make a note, as a path that needs no model
      await t.enterText(find.byKey(const ValueKey('transcript-title')), 'Lecture transcript');
      await t.enterText(find.byKey(const ValueKey('transcript-captions')), '1\n00:00:01,000 --> 00:00:03,000\nHello everyone\n\n2\n00:01:10,000 --> 00:01:12,000\nA minute later\n');
      await settle(t, 300);
      await tap(t, find.byKey(const ValueKey('transcript-create')), wait: 1500);
      final made = (await repo.listNotes()).firstWhere((n) => n.title == 'Lecture transcript');
      expect((await repo.loadNote(made.id))!.documentText, contains('Hello everyone'));
    });

    await step('7 extension: install a zip, approve, run a command', () async {
      final service = ExtensionService(repo.settings.get, repo.settings.set);
      await service.load();
      expect(service.canRun, isTrue, reason: 'the JavaScript engine is in the app');
      final manifest = jsonEncode({
        'id': 'smoke-ext',
        'name': 'Smoke extension',
        'version': '1.0.0',
        'permissions': ['note.read'],
        'commands': [
          {'id': 'hello', 'title': 'Hello'}
        ],
      });
      const script = "notation.command('hello', async (ctx) => 'hello from the extension: ' + (ctx.text || '').split(' ').length + ' words');";
      final zip = Archive()
        ..addFile(ArchiveFile('manifest.json', utf8.encode(manifest).length, utf8.encode(manifest)))
        ..addFile(ArchiveFile('main.js', utf8.encode(script).length, utf8.encode(script)));
      final zipFile = File(p.join(root, 'smoke-ext.zip'))..writeAsBytesSync(ZipEncoder().encode(zip));
      final installed = await service.installZip(await zipFile.readAsBytes());
      expect(installed.id, 'smoke-ext');
      expect(installed.enabled, isFalse, reason: 'off until the person says so');
      expect(installed.granted, isEmpty);
      await service.setGranted('smoke-ext', ExtensionPermission.noteRead, true);
      await service.setEnabled('smoke-ext', true);
      final e = service.installed.single;
      expect(e.enabled, isTrue);
      expect(e.granted, contains(ExtensionPermission.noteRead));
      final message = await service.runCommand(e, e.manifest.commands.single, api: InteractiveApi(), context: {'text': 'one two three'});
      say('command said: $message');
      expect(message, 'hello from the extension: 3 words');
      // it is kept: a service made again (as after a restart) finds it, on and approved
      final again = ExtensionService(repo.settings.get, repo.settings.set);
      await again.load();
      expect(again.installed.single.enabled, isTrue);
      expect(again.installed.single.granted, contains(ExtensionPermission.noteRead));
    });

    await step('9 restart: the tabs of before come back', () async {
      expect(tabsAfterStep1, contains(noteId), reason: 'the open note was in the saved tabs (workspace_tabs: $tabsAfterStep1)');
      say('workspace_tabs before the restart: $tabsAfterStep1');
      // a second start of the app in the same process: new services on the same database, and the window is the app's again
      FlutterError.onError = binderOnError;
      app.main();
      while (identical(FlutterError.onError, binderOnError)) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      hook();
      await until(t, find.byKey(const ValueKey('page-0')), timeout: const Duration(seconds: 60), what: 'the note of before, open again');
      expect(find.byKey(ValueKey('tab-$noteId')), findsOneWidget);
      final field = find.descendant(of: find.byType(AppBar), matching: find.byType(TextField)).first;
      expect(t.widget<TextField>(field).controller!.text, 'Smoke note');
    });

    ErrorWidget.builder = binderBuilder;
    final ok = results.values.every((v) => v == 'PASS');
    say('RESULTS\n${results.entries.map((e) => '${e.key}: ${e.value}').join('\n')}');
    expect(ok, isTrue, reason: results.toString());
  }, timeout: const Timeout(Duration(minutes: 20)));
}
