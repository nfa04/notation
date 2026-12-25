import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/coach/slide_classifier.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/note_text_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/graph/study.dart';
import 'package:notes/review/study_edits.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_material_reader.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/study_practice.dart';
import 'package:notes/review/study_schedule.dart';
import 'package:notes/review/study_topics.dart';
import 'package:notes/screens/study_unit_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

String _words(int count) => List.filled(count, 'concept').join(' ');

NoteShape _deck(List<String> texts, {List<PageHeading> outline = const [], String document = ''}) =>
    NoteShape(noteId: 'n', pdfPages: texts.length, pdfPageTexts: texts, pdfOutline: outline, documentText: document);

int _total(List<StudyUnit> units) => units.fold(0, (n, u) => n + u.learnMinutes);

class _Facts implements StudyFactSource {
  final List<FactSpot> spots;
  _Facts(this.spots);

  @override
  bool get canQuiz => true;

  @override
  Future<bool> kept(String key) async => false;

  @override
  Future<List<FactSpot>> facts() async => spots;

  @override
  Future<void> quiz(BuildContext context, String title, List<StudyFact> facts, {CardRepository? cards, MasteryRepository? mastery, String? key}) async {}
}

void main() {
  setUpAll(AppDatabase.initFfi);

  test('a sparse deck of 40 slides takes about 20 minutes, not 80, and pace scales it', () {
    final texts = List.filled(40, _words(25));
    expect(isSlideDeck(texts), isTrue);
    final units = unitsOfNote(_deck(texts));
    expect(_total(units), inInclusiveRange(17, 20));
    expect([for (final u in units) (u.fromPage, u.toPage)], [(0, 24), (25, 39)]);
    expect(_total(unitsOfNote(_deck(texts), perPage: 4)), inInclusiveRange(34, 40));
  });

  test('leaving title and reference slides out or not times the parts again without cutting them', () {
    final references = 'References\n${_words(10)}';
    final sparse = [for (var i = 0; i < 40; i++) i.isEven || i % 4 == 1 ? _words(25) : references];
    final dense = [for (var i = 0; i < 30; i++) i.isEven ? _words(200) : references];
    expect(isSlideDeck(sparse), isTrue);
    expect(isSlideDeck(dense), isFalse);
    for (final texts in [sparse, dense]) {
      final note = _deck(texts, document: '# Notes\n\n${_words(400)}');
      final cut = unitsOfNote(note);
      // (changed by hand, written by hand, and pages beyond the PDF: none of these is timed again)
      final others = [
        const StudyUnit(id: 'n#e', noteId: 'n', title: 'Retitled', fromPage: 0, toPage: 9, minutes: 77, edited: true),
        const StudyUnit(id: 'n#t', noteId: 'n', title: 'Timed', fromPage: 0, toPage: 9, minutes: 66, edited: true, timed: true),
        const StudyUnit(id: 'manual#1', noteId: '', title: 'Own', minutes: 55),
        StudyUnit(id: 'n#x', noteId: 'n', title: 'Written on', fromPage: texts.length, toPage: texts.length + 1, minutes: 44, plain: true),
      ];
      final units = [...cut, ...others];
      List<StudyUnit> timed(List<StudyUnit> of, bool skip) => retimedUnits(of, note, perPage: minutesPerPdfPage, skipNonImportant: skip);
      final all = timed(units, false);
      expect([for (final u in all) (u.id, u.fromPage, u.toPage, u.title)], [for (final u in units) (u.id, u.fromPage, u.toPage, u.title)]);
      expect(_total(all), greaterThan(_total(units)));
      for (var i = 0; i < units.length; i++) {
        if (units[i].edited || !units[i].hasPages || units[i].toPage! >= texts.length) expect(all[i].minutes, units[i].minutes, reason: units[i].title);
      }
      expect([for (final u in timed(all, true)) u.minutes], [for (final u in units) u.minutes]);
    }
  });

  test('dense pages and textless scans are not decks', () {
    expect(isSlideDeck(List.filled(40, _words(300))), isFalse);
    expect(isSlideDeck(List.filled(40, '')), isFalse);
    expect(isSlideDeck(List.filled(4, _words(20))), isFalse);
    expect(unitsFromPages('n', 10, pagesPerUnit: 10, pageTexts: List.filled(10, '')).single.minutes, 20);
  });

  test('a deck without a table of contents is cut at its dividers, short ones too', () {
    expect(dividerTitle('Sorting'), 'Sorting');
    expect(dividerTitle('2. Genetics\n7'), 'Genetics');
    expect(dividerTitle('Questions?'), isNull);
    expect(dividerTitle(_words(25)), isNull);
    final normal = _words(25);
    final texts = [...List.filled(14, normal), 'Sorting', ...List.filled(12, normal), 'Chapter 3', ...List.filled(10, normal)];
    final units = unitsOfNote(_deck(texts));
    expect([for (final u in units) (u.fromPage, u.toPage, u.plain)], [(0, 13, true), (14, 26, false), (27, 37, false)]);
    expect([units[1].title, units[2].title], ['Sorting', 'Chapter 3']);
  });

  test('picture slides with a title do not cut a deck into crumbs', () {
    final texts = [for (var i = 0; i < 40; i++) i.isEven ? _words(25) : 'Binary tree'];
    expect(unitsOfNote(_deck(texts)).length, inInclusiveRange(2, 4));
    expect(unitsOfNote(_deck([_words(25), ...List.filled(39, 'Binary tree')])).length, lessThanOrEqualTo(4));
  });

  test('a time given keeps a run of pages a run of pages, a new title does not', () {
    const part = StudyUnit(id: 'n#0', noteId: 'n', title: 'Pages 1-10', fromPage: 0, toPage: 9, minutes: 10, plain: true);
    final plan = StudyPlanEntry(id: 'p', name: 'Biology', exam: DateTime(2026, 6, 20), units: const [part]);
    final timed = applyEdit(plan, UnitEdit.set('a', 1, 'n#0', minutes: 30));
    final unit = StudyUnit.fromJson(timed.units.single.toJson())!;
    expect((unit.plain, unit.edited, unit.timed), (true, true, true));
    expect(plainRuns([unit], 'n'), hasLength(1));
    final renamed = applyEdit(timed, UnitEdit.set('b', 2, 'n#0', title: 'Cells')).units.single;
    expect((renamed.plain, renamed.timed), (false, false));
  });

  test('a short rest of a deck joins the part before', () {
    final units = unitsOfNote(_deck(List.filled(27, _words(25))));
    expect((units.single.fromPage, units.single.toPage), (0, 26));
  });

  test('a bookmark on every slide is put together, and ids stay apart from those of the written document', () {
    final texts = List.filled(40, _words(25));
    final units = unitsOfNote(_deck(texts,
        outline: [for (var i = 0; i < 40; i++) (title: 'S$i', level: 1, page: i)], document: '# Summary\n${_words(300)}\n# More\n${_words(300)}'));
    final pages = [for (final u in units) if (u.hasPages) u];
    expect([for (final u in pages) (u.fromPage, u.toPage)], [(0, 13), (14, 25), (26, 39)]);
    expect(pages.first.title, 'S0 - S13');
    expect(_total(pages), inInclusiveRange(16, 20));
    expect({for (final u in units) u.id}.length, units.length);
  });

  test('a total time is shared as the parts take now, and is kept when the note is read again', () {
    const parts = [
      StudyUnit(id: 'n#0', noteId: 'n', title: 'A', fromPage: 0, toPage: 9, minutes: 10),
      StudyUnit(id: 'n#1', noteId: 'n', title: 'B', fromPage: 10, toPage: 19, minutes: 20),
      StudyUnit(id: 'n#2', noteId: 'n', title: 'C', fromPage: 20, toPage: 29, minutes: 30),
      StudyUnit(id: 'n#3', noteId: 'n', title: 'Left out', fromPage: 30, toPage: 39, minutes: 30, included: false),
    ];
    expect(shareTotalTime(parts, 30), {'n#0': 5, 'n#1': 10, 'n#2': 15});
    expect(shareTotalTime(parts, 20).values.fold(0, (a, b) => a + b), 20);
    expect(shareTotalTime(parts, 1).values, everyElement(1));
    expect(shareTotalTime(const [StudyUnit(id: 'h', noteId: 'n', title: 'H', minutes: 10, difficulty: Difficulty.hard)], 30), {'h': 20});

    // (the parts have 60 minutes: none of them changes, and each is kept all the same)
    var plan = StudyPlanEntry(id: 'p', name: 'Biology', exam: DateTime(2026, 6, 20), units: parts);
    var n = 0;
    for (final edit in totalTimeEdits(parts, 60, at: 1, newKey: () => 'e${n++}')) {
      plan = applyEdit(plan, edit);
    }
    expect([for (final u in plan.units) u.edited], [true, true, true, false]);
    final fresh = [for (final u in parts) u.copyWith(minutes: 99)];
    final again = rereadUnits(plan.units, 'n', fresh, () => 'new');
    expect([for (final u in again) u.minutes], [10, 20, 30, 99]);
  });

  test('the suggested time is that of the share of the pages that is studied', () {
    const fresh = [StudyUnit(id: 'n#0', noteId: 'n', title: 'A', fromPage: 0, toPage: 19, minutes: 20)];
    const mine = [
      StudyUnit(id: 'n#0', noteId: 'n', title: 'A', fromPage: 0, toPage: 9, minutes: 40),
      StudyUnit(id: 'n#1', noteId: 'n', title: 'B', fromPage: 10, toPage: 19, minutes: 40, included: false),
    ];
    expect(suggestedTotalTime(fresh, mine), 10);
    expect(suggestedTotalTime(const [], mine), 0);
  });

  test('the quiz of a part is no longer than the part', () {
    List<int> minutes(int steps, [int? learn]) => [for (final (_, m, _, _) in practiceMinutes((mistakes: 0, quizzes: steps), learnMinutes: learn)) m];
    expect(minutes(2), [10, 10]);
    expect(minutes(2, 12), [6, 6]);
    expect(minutes(1, 3), [5]);
    expect(minutes(1, 60), [10]);
  });

  test('a short part with many facts is quizzed once, a longer one once for every ten minutes', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    for (final t in ['settings', 'tasks', 'review_cards', 'mastery_log']) {
      await db.delete(t);
    }
    final planner = StudyPlanner(SettingsRepository(db), CardRepository(db), TaskRepository(db), now: () => DateTime(2026, 6, 1, 8));
    addTearDown(planner.dispose);
    await planner.load();
    planner.facts = _Facts([for (var i = 0; i < 60; i++) (noteId: 'n', page: i % 20, fact: StudyFact('Thing $i', 'It does $i.'))]);
    const units = [
      StudyUnit(id: 'n#0', noteId: 'n', title: 'Short', fromPage: 0, toPage: 9, minutes: 8),
      StudyUnit(id: 'n#1', noteId: 'n', title: 'Longer', fromPage: 10, toPage: 19, minutes: 25),
    ];
    final proposal = await planner.propose(planner.draft(name: 'Biology', exam: DateTime(2026, 6, 14)).copyWith(units: units, cardSources: () => const {}));
    final items = [for (final s in proposal.sessions) ...s.session.items.where((i) => i.kind == WorkKind.quiz)];
    expect([for (final i in items) if (i.unitId == 'n#0') i.minutes], [8]);
    expect([for (final i in items) if (i.unitId == 'n#1') i.minutes], [10, 10]);
  });

  test('the text of a PDF that was not read yet is read, kept and used', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    final notes = NoteRepository(db);
    final id = await notes.createNote(title: 'Lecture');
    await db.update('notes', {'pdf_path': 'lecture.pdf', 'pdf_name': 'lecture.pdf', 'pdf_page_count': 40}, where: 'id = ?', whereArgs: [id]);
    var reads = 0;
    Future<NoteShape?> read() => readNoteShape(db, id, outline: null, texts: notes.text, pageText: (_, _) async {
          reads++;
          return List.filled(40, _words(25));
        });
    expect(_total(unitsOfNote((await read())!)), inInclusiveRange(17, 20));
    expect((await NoteTextRepository(db).pdfPages(id))?.length, 40);
    await read();
    expect(reads, 1);
  });

  test('a plan at the standard pace is stored as before', () {
    final plan = StudyPlanEntry(id: 'p', name: 'Biology', exam: DateTime(2026, 6, 20), units: const [StudyUnit(id: 'n#0', noteId: 'n', title: 'A', fromPage: 0, toPage: 9, minutes: 20)]);
    expect(plan.toJson().containsKey('mpp'), isFalse);
    expect(StudyUnit.fromJson(plan.units.single.toJson())!.toJson(), {'id': 'n#0', 'note': 'n', 'title': 'A', 'from': 0, 'to': 9, 'min': 20, 'diff': 'medium'});
  });
}
