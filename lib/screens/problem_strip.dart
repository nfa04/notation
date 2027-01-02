/// The strip above a note that is a problem sheet: its problems with their state, how far it is, and the way to hand it in. And the
/// offer to use a note as one, when its pages look like a sheet: it is never marked without asking.
library;

import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../app/app_services.dart';
import '../data/learning_repository.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../pdf/question_split.dart';
import '../review/ai_role.dart';
import '../review/course.dart';
import '../review/deadlines.dart';
import '../review/focus.dart';
import '../review/grades.dart';
import '../review/problem_sheet.dart';
import 'place_finder.dart';
import '../style/paper_tokens.dart';

/// What the strip knows of the sheet of one note: what is kept of it, the course it belongs to and the graded part it is handed in as.
class SheetController extends ChangeNotifier {
  final NoteRepository notes;
  final String noteId;

  /// Reads the lines of the pages of the note's PDF (see `sheet_read.dart`).
  final Future<List<List<SheetLine>>> Function() readLines;

  final CourseRepository? courses;
  final FocusService? focus;

  late final ProblemSheetRepository repository = ProblemSheetRepository(LearningRepository(notes.database));

  /// Searches the notes of the course for where each problem is about; null: nothing is searched.
  final PlaceFinder? find;

  /// The names of the notes a problem can be about: those of the course (outside a course, of the folder) that are open and are
  /// no sheet and no past paper.
  Map<String, String> lectures = const {};

  final _searched = <String>{};
  Future<void>? _search;

  SheetController({required this.notes, required this.noteId, required this.readLines, this.courses, this.focus, this.find}) {
    _sub = repository.changes.listen((_) => unawaited(load()));
    courses?.addListener(_reload);
    focus?.addListener(_timed);
  }

  StreamSubscription<void>? _sub;
  bool _disposed = false;

  /// What is kept of the note; null: it was never marked, nor said to be none.
  ProblemSheet? sheet;

  /// The problems read from pages that look like a sheet, while the person has not said.
  SheetSplit? offer;

  /// The problem gone to last.
  String? currentId;

  /// The course of the note; null: it is in none.
  Course? course;

  /// The folder of the course, or that of the note outside a course; null: neither.
  String? folderId;

  Map<String, String?> _parents = const {};

  /// The name of that folder.
  String courseName = '';

  /// Whether the sheet's graded part is handed in.
  bool get handedIn => course?.handedIn.contains(sheet?.partId) ?? false;

  /// Minutes of focus on this note.
  int minutes = 0;

  bool get shown => sheet?.on ?? false;

  /// The graded part the sheet is handed in as; null: none.
  Assessment? get part => course?.parts.where((p) => p.id == sheet?.partId).firstOrNull;

  SheetProblem? get current => sheet?.problems.where((p) => p.id == currentId).firstOrNull;

  void _reload() => unawaited(load());

  void _timed() {
    final next = _minutes();
    if (next == minutes) return;
    minutes = next;
    _notify();
  }

  int _minutes() => focus?.log.entries.where((e) => e.place.noteId == noteId).fold<int>(0, (sum, e) => sum + e.minutes) ?? 0;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void select(String id) {
    if (currentId == id) return;
    currentId = id;
    _notify();
  }

  Future<void> load() async {
    if (_disposed) return;
    final found = await repository.of(noteId);
    final db = notes.database;
    final row = await db.query('notes', columns: ['folder_id'], where: 'id = ?', whereArgs: [noteId]);
    final folders = await notes.listFolders();
    _parents = {for (final f in folders) f.id: f.parentId};
    final folder = row.isEmpty ? null : row.single['folder_id'] as String?;
    final of = courseFolderOf(folder, _parents, {...?courses?.courses.keys});
    if (_disposed) return;
    sheet = found;
    course = courses?.of(of);
    folderId = of ?? folder;
    courseName = folders.where((f) => f.id == of).firstOrNull?.name ?? '';
    minutes = _minutes();
    if (found != null) offer = null;
    lectures = found == null || !found.on ? const {} : await _lectures(of, folder);
    if (_disposed) return;
    _notify();
    if (shown) unawaited(suggest());
  }

  Future<Map<String, String>> _lectures(String? of, String? folder) async {
    if (of == null && folder == null) return const {};
    final taken = {noteId, for (final s in await repository.all()) s.noteId, for (final s in await repository.papers()) s.noteId};
    return {
      for (final n in await notes.listNotes())
        if (!n.locked && !taken.contains(n.id) && (of == null ? n.folderId == folder : courseFolderOf(n.folderId, _parents, {...?courses?.courses.keys}) == of)) n.id: n.shownTitle,
    };
  }

  /// Looks for where the problems without a place are about. What the person chose, or took away, is left alone, and each problem is
  /// searched once while the note is open.
  Future<void> suggest() => _search ??= _suggest().catchError((Object e) => debugPrint('searching the notes for a problem failed: $e')).whenComplete(() => _search = null);

  Future<void> _suggest() async {
    final of = sheet, search = find;
    if (of == null || search == null || lectures.isEmpty) return;
    final wanted = [for (final p in of.problems) if (p.places.isEmpty && !p.placesByHand && !_searched.contains(p.id)) p];
    if (wanted.isEmpty) return;
    final lines = (await readLines()).take(of.pages).toList();
    for (final p in wanted) {
      if (_disposed) return;
      _searched.add(p.id);
      final index = of.problems.indexWhere((x) => x.id == p.id);
      final places = await search(problemText(lines, of.cuts, index), lectures.keys.toSet());
      // (chosen by the person while it was searched)
      final now = (await repository.of(noteId))?.problems.where((x) => x.id == p.id).firstOrNull;
      if (places.isNotEmpty && now != null && now.places.isEmpty && !now.placesByHand && !_disposed) await repository.setPlaces(noteId, now, places);
    }
  }

  /// "Lecture 4, page 2" for where [p] is about; null: nowhere (or a note that cannot be named).
  String? placeText(SheetProblem p) {
    final place = p.places.where((x) => lectures.containsKey(x.noteId)).firstOrNull;
    if (place == null) return null;
    return place.page == null ? lectures[place.noteId] : '${lectures[place.noteId]}, ${tr('page {n}', {'n': place.page! + 1})}';
  }

  /// Offers to use the note as a sheet when it was never said and its pages look like one.
  Future<void> consider() async {
    await load();
    if (_disposed || sheet != null) return;
    final split = splitSheet(await readLines());
    if (_disposed || sheet != null || !split.recognised) return;
    offer = split;
    _notify();
  }

  /// Uses the note as a problem sheet, on the person's word: with what was offered, or what can be read now.
  Future<void> use(int pages) async {
    final split = offer ?? splitSheet(await readLines());
    offer = null;
    await repository.mark(noteId, split, pages);
    await load();
    // (the graded part with the same number as the sheet's name, when there is just one)
    final of = course;
    if (of == null || sheet?.partId != null) return;
    final title = (await notes.database.query('notes', columns: ['title'], where: 'id = ?', whereArgs: [noteId])).firstOrNull?['title'] as String? ?? '';
    final number = _number.firstMatch(title)?.group(0);
    final same = [
      for (final p in of.parts)
        if (p.kind == 'assignment' && p.gradeOn(of.scale) == null && (p.name.trim().toLowerCase() == title.trim().toLowerCase() || (number != null && _number.firstMatch(p.name)?.group(0) == number))) p,
    ];
    if (same.length == 1) await repository.linkPart(noteId, same.single.id);
  }

  static final _number = RegExp(r'\d+');

  Future<void> refuse() async {
    offer = null;
    await repository.dismiss(noteId);
    await load();
  }

  @override
  void dispose() {
    _disposed = true;
    _sub?.cancel();
    courses?.removeListener(_reload);
    focus?.removeListener(_timed);
    super.dispose();
  }
}

/// What the editor does with the strip when the note's PDF changes.
enum SheetPdfStep { keep, open, drop, again }

/// [can]: the note can be a sheet now; [have]: there is a strip; [marked]: the person said what the note is; [otherFile]: the
/// PDF is another file than the one the strip was made for. A sheet that was marked stays through changes of its pages; one that
/// was not is looked at again for another file.
SheetPdfStep sheetPdfStep({required bool can, required bool have, required bool marked, required bool otherFile}) {
  if (!can) return have ? SheetPdfStep.drop : SheetPdfStep.keep;
  if (!have) return SheetPdfStep.open;
  return !marked && otherFile ? SheetPdfStep.again : SheetPdfStep.keep;
}

/// Marks the graded part [partId] as handed in, as the course has it now: the export before may have taken long, and a part that
/// was taken away meanwhile is left alone.
Future<void> markPartHandedIn(CourseRepository courses, String folderId, String partId) async {
  await courses.load();
  if (courses.of(folderId)?.parts.any((p) => p.id == partId) ?? false) await courses.markHandedIn(folderId, partId);
}

/// The state of a problem as a mark: a filled circle for done, half of one for working on it, a question mark for stuck.
Icon problemStateIcon(BuildContext context, ProblemState state) {
  final scheme = Theme.of(context).colorScheme;
  return switch (state) {
    ProblemState.done => Icon(Symbols.check_circle, size: 18, fill: 1, color: scheme.onSurface),
    ProblemState.working => Icon(Symbols.contrast, size: 18, color: scheme.onSurface),
    ProblemState.stuck => Icon(Symbols.help, size: 18, fill: 1, color: scheme.error),
    ProblemState.open => Icon(Symbols.circle, size: 18, color: scheme.onSurfaceVariant),
  };
}

/// "Problem 3".
String problemName(SheetProblem p) => tr('Problem {n}', {'n': p.label});

class ProblemStrip extends StatelessWidget {
  final SheetController controller;

  /// The pages of the note's PDF now (for marking it).
  final int Function() pages;

  /// To where the problem is (its own page, else its place on the sheet).
  final void Function(SheetProblem p) onGo;

  /// To the question on the sheet itself.
  final void Function(SheetProblem p) onShowQuestion;
  final void Function(SheetProblem p) onOwnPage;
  final void Function(SheetProblem p) onMorePage;

  /// Help with a problem; null: there is no model, and no such entry.
  final void Function(SheetProblem p)? onHelp;

  final void Function(SheetProblem p, ProblemResult result) onMark;
  final VoidCallback onBorders;
  /// Null: handing in is not offered here.
  final VoidCallback? onHandIn;

  const ProblemStrip(
      {super.key, required this.controller, required this.pages, required this.onGo, required this.onShowQuestion, required this.onOwnPage, required this.onMorePage, this.onHelp, required this.onMark, required this.onBorders, this.onHandIn});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          if (controller.offer != null) return _bar(context, _offer(context));
          final sheet = controller.sheet;
          if (sheet == null || !sheet.on) return const SizedBox.shrink();
          return _bar(context, _strip(context, sheet));
        },
      );

  Widget _bar(BuildContext context, Widget child) => Material(
        color: Theme.of(context).colorScheme.surface,
        shape: Border(bottom: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
        child: Padding(padding: const EdgeInsets.symmetric(horizontal: Paper.gapM, vertical: Paper.gapS), child: child),
      );

  Widget _offer(BuildContext context) => Wrap(
        key: const ValueKey('sheet-offer'),
        spacing: Paper.gapM,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text('This looks like a problem sheet.'),
          FilledButton.tonal(key: const ValueKey('sheet-use'), onPressed: () => unawaited(controller.use(pages())), child: const Text('Use as a problem sheet')),
          TextButton(key: const ValueKey('sheet-refuse'), onPressed: () => unawaited(controller.refuse()), child: const Text('No')),
        ],
      );

  Widget _strip(BuildContext context, ProblemSheet sheet) {
    final quiet = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final due = controller.part?.due;
    final summary = [
      tr('{n} of {m} done', {'n': sheet.done, 'm': sheet.problems.length}),
      if (controller.minutes > 0) tr('{n} min', {'n': controller.minutes}),
      if (controller.handedIn) tr('handed in') else if (due != null) tr('due {day}', {'day': MaterialLocalizations.of(context).formatShortMonthDay(due)}),
    ].join(' · ');
    final current = controller.current;
    final chips = [
      Padding(padding: const EdgeInsetsDirectional.only(end: Paper.gapS), child: Text('Problems', style: quiet)),
      for (final p in sheet.problems) _chip(context, p),
      if (current?.ownPage != null)
        TextButton(key: const ValueKey('sheet-question'), onPressed: () => onShowQuestion(current!), child: const Text('Question on the sheet')),
      if (current != null)
        if (controller.placeText(current) case final place?)
          Padding(padding: const EdgeInsets.symmetric(horizontal: Paper.gapM), child: Text.verbatim(tr('In your notes: {place}', {'place': place}), key: const ValueKey('sheet-place'), style: quiet)),
    ];
    final end = [
      Padding(padding: const EdgeInsets.symmetric(horizontal: Paper.gapM), child: Text.verbatim(summary, key: const ValueKey('sheet-summary'), style: quiet)),
      if (onHandIn != null) TextButton(key: const ValueKey('sheet-hand-in'), onPressed: onHandIn, child: const Text('Hand in...')),
      _more(context, sheet),
    ];
    return LayoutBuilder(
      key: const ValueKey('problem-strip'),
      builder: (context, box) => box.maxWidth >= 720
          ? Row(children: [
              Expanded(child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: chips))),
              ...end,
            ])
          // (a phone: all of it in one line that scrolls)
          : SingleChildScrollView(key: const ValueKey('sheet-scroll'), scrollDirection: Axis.horizontal, child: Row(children: [...chips, ...end])),
    );
  }

  Widget _chip(BuildContext context, SheetProblem p) {
    final selected = controller.currentId == p.id;
    return MenuAnchor(
      menuChildren: _menu(context, p),
      builder: (context, menu, _) {
        void go() {
          if (selected) {
            menu.isOpen ? menu.close() : menu.open();
            return;
          }
          controller.select(p.id);
          onGo(p);
        }

        final label = Row(mainAxisSize: MainAxisSize.min, children: [
          problemStateIcon(context, p.state),
          const SizedBox(width: Paper.gapS),
          Text.verbatim(p.label),
          if (selected) const Icon(Symbols.arrow_drop_down, size: 18),
        ]);
        return Padding(
          padding: const EdgeInsetsDirectional.only(end: Paper.gapS),
          child: Semantics(
            label: '${problemName(p)}, ${tr(p.state.title)}',
            child: GestureDetector(
              onLongPress: () {
                controller.select(p.id);
                menu.open();
              },
              child: selected
                  ? FilledButton.tonal(key: ValueKey('problem-${p.label}'), onPressed: go, child: label)
                  : OutlinedButton(key: ValueKey('problem-${p.label}'), onPressed: go, child: label),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _menu(BuildContext context, SheetProblem p) => [
        Padding(padding: const EdgeInsets.symmetric(horizontal: Paper.gapL, vertical: Paper.gapS), child: Text.verbatim(problemName(p), style: Theme.of(context).textTheme.titleSmall)),
        for (final state in ProblemState.values)
          MenuItemButton(
            key: ValueKey('problem-state-${state.name}'),
            leadingIcon: problemStateIcon(context, state),
            trailingIcon: p.state == state ? const Icon(Symbols.check, size: 18) : null,
            onPressed: () => unawaited(controller.repository.setState(p, state)),
            child: Text(state.title),
          ),
        const Divider(),
        MenuItemButton(key: const ValueKey('problem-own-page'), onPressed: () => onOwnPage(p), child: Text(p.ownPage == null ? 'Give it a page of its own' : 'Go to its page')),
        if (p.ownPage != null) MenuItemButton(key: const ValueKey('problem-more-page'), onPressed: () => onMorePage(p), child: const Text('Add another page')),
        if (onHelp != null) MenuItemButton(key: const ValueKey('problem-help'), onPressed: () => onHelp!(p), child: const Text('Help me with this')),
        SubmenuButton(
          key: const ValueKey('problem-mark'),
          menuChildren: [
            for (final (result, title) in const [(ProblemResult.right, 'Full marks'), (ProblemResult.partly, 'Some of the marks'), (ProblemResult.wrong, 'No marks')])
              MenuItemButton(key: ValueKey('problem-mark-${result.name}'), onPressed: () => onMark(p, result), child: Text(title)),
          ],
          child: const Text('Enter its mark'),
        ),
        MenuItemButton(key: const ValueKey('problem-borders'), onPressed: onBorders, child: const Text('Change where it begins and ends')),
        const Divider(),
        if (controller.placeText(p) case final place?)
          Padding(padding: const EdgeInsets.symmetric(horizontal: Paper.gapL, vertical: Paper.gapS), child: Text.verbatim(tr('In your notes: {place}', {'place': place}))),
        if (controller.lectures.isNotEmpty)
          MenuItemButton(
              key: const ValueKey('problem-place'),
              onPressed: () async {
                final place = await askPlace(context, controller.lectures);
                if (place != null) await controller.repository.setPlaces(controller.noteId, p, [place], byHand: true);
              },
              child: const Text('Where it is in your notes')),
        if (p.places.isNotEmpty)
          MenuItemButton(key: const ValueKey('problem-place-remove'), onPressed: () => unawaited(controller.repository.setPlaces(controller.noteId, p, const [], byHand: true)), child: const Text('It is not in my notes there')),
      ];

  Widget _more(BuildContext context, ProblemSheet sheet) {
    final course = controller.course;
    final parts = [for (final p in course?.parts ?? const <Assessment>[]) if (p.kind != 'exam' && p.gradeOn(course!.scale) == null) p];
    return MenuAnchor(
      menuChildren: [
        if (parts.isNotEmpty)
          SubmenuButton(
            key: const ValueKey('sheet-part'),
            menuChildren: [
              for (final p in parts)
                MenuItemButton(
                  trailingIcon: sheet.partId == p.id ? const Icon(Symbols.check, size: 18) : null,
                  onPressed: () => unawaited(controller.repository.linkPart(sheet.noteId, sheet.partId == p.id ? null : p.id)),
                  child: Text.verbatim(p.name),
                ),
            ],
            child: const Text('Graded as'),
          ),
        if (controller.handedIn)
          MenuItemButton(key: const ValueKey('sheet-not-handed'), onPressed: () => unawaited(controller.courses?.markHandedIn(course!.folderId, sheet.partId!, handedIn: false)), child: const Text('Not handed in after all')),
        MenuItemButton(key: const ValueKey('sheet-borders'), onPressed: onBorders, child: const Text('Change where problems begin')),
        MenuItemButton(key: const ValueKey('sheet-undo'), onPressed: () => unawaited(controller.refuse()), child: const Text('Not a problem sheet')),
      ],
      builder: (context, menu, _) => IconButton(key: const ValueKey('sheet-more'), tooltip: tr('Problem sheet'), icon: const Icon(Symbols.more_vert), onPressed: () => menu.isOpen ? menu.close() : menu.open()),
    );
  }
}

/// In the header of a course: how far each of its problem sheets is, as "Sheet 4: 3 of 5, due in 5 days". A sheet whose part is
/// graded, or one that is finished and not waited for, is not named.
class CourseSheetLines extends StatefulWidget {
  final Course course;
  final List<String> noteIds;
  final DateTime Function() clock;
  final TextStyle? style;

  const CourseSheetLines({super.key, required this.course, required this.noteIds, required this.clock, this.style});

  @override
  State<CourseSheetLines> createState() => _CourseSheetLinesState();
}

class _CourseSheetLinesState extends State<CourseSheetLines> {
  ProblemSheetRepository? _repository;
  NoteRepository? _notes;
  StreamSubscription<void>? _sub;
  List<String> _lines = const [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final notes = AppScope.maybeOf(context)?.repository;
    if (identical(notes, _notes)) return;
    _notes = notes;
    _sub?.cancel();
    _repository = notes == null ? null : ProblemSheetRepository(LearningRepository(notes.database));
    _sub = _repository?.changes.listen((_) => unawaited(_load()));
    unawaited(_load());
  }

  @override
  void didUpdateWidget(CourseSheetLines old) {
    super.didUpdateWidget(old);
    unawaited(_load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final repository = _repository, notes = _notes;
    if (repository == null || notes == null) return;
    final here = widget.noteIds.toSet();
    final lines = <String>[];
    for (final sheet in await repository.all()) {
      if (!here.contains(sheet.noteId) || sheet.problems.isEmpty) continue;
      final part = widget.course.parts.where((p) => p.id == sheet.partId).firstOrNull;
      if (part != null && (part.gradeOn(widget.course.scale) != null || widget.course.handedIn.contains(part.id))) continue;
      final days = part?.due == null ? null : daysUntil(part!.due!, widget.clock());
      if (days != null && days < -overdueShownDays) continue;
      if ((days == null || days < 0) && sheet.done == sheet.problems.length) continue;
      final row = (await notes.database.query('notes', columns: ['title'], where: 'id = ? AND deleted_at IS NULL', whereArgs: [sheet.noteId])).firstOrNull;
      if (row == null) continue;
      final values = {'sheet': row['title'] as String, 'n': sheet.done, 'm': sheet.problems.length, if (days != null) 'day': dueWords(days)};
      lines.add(days == null ? tr('{sheet}: {n} of {m} done', values) : tr('{sheet}: {n} of {m} done, due {day}', values));
    }
    if (mounted) setState(() => _lines = lines..sort());
  }

  @override
  Widget build(BuildContext context) => _lines.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          key: const ValueKey('course-sheets'),
          padding: const EdgeInsets.only(top: Paper.gapM),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [for (final line in _lines) Text.verbatim(line, style: widget.style)]),
        );
}
