/// Reading a course outline: where the text comes from, the table of what it says for the person to check, and what happens once it
/// is saved. The finding itself is in lib/review/course_outline.dart.
library;

import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/ai_prompt.dart';
import '../ai/ai_service.dart';
import '../ai/ai_texts.dart';
import '../ai/chat_scope.dart';
import '../ai/text_provider.dart';
import '../app/app_services.dart';
import 'package:notation_content/data/note_pdfs.dart';
import '../data/note_repository.dart';
import '../features/feature.dart';
import '../l10n/dates.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/course.dart';
import '../review/course_outline.dart';
import '../review/course_plans.dart';
import '../review/deadlines.dart';
import '../review/grades.dart';
import '../review/study_material_reader.dart';
import '../review/timetable.dart';
import '../search/pdf_indexer.dart';
import '../style/paper_tokens.dart';
import '../style/platform_dialog.dart';
import '../web/picked_file.dart';
import 'course_header.dart' show gradeText;
import 'course_plan_actions.dart';
import '../widgets/note_picker_dialog.dart';

/// What reading a course outline needs. A part that is switched off is null here, and nothing of it is then offered.
class CourseOutlineHost {
  final NoteRepository repository;
  final TimetableRepository? timetable;
  final AiService? ai;
  final bool Function()? aiOn;
  final CoursePlanning? planning;
  final DateTime Function()? clock;
  final PdfTextReader readPdf;

  /// The path of the PDF the person picks; null: none.
  final Future<String?> Function()? pickPdf;

  const CourseOutlineHost({required this.repository, this.timetable, this.ai, this.aiOn, this.planning, this.clock, this.readPdf = readPdfPageTexts, this.pickPdf});

  static CourseOutlineHost? of(BuildContext context, CourseRepository courses) {
    final app = AppScope.maybeOf(context);
    if (app == null) return null;
    bool on(Feature f) => app.features?.on(f) ?? true;
    final planner = on(Feature.calendar) ? app.planner : null;
    return CourseOutlineHost(
      repository: app.repository,
      timetable: on(Feature.calendar) ? app.timetable : null,
      ai: app.ai,
      aiOn: () => app.aiSwitch?.enabled ?? true,
      planning: planner == null ? null : CoursePlanning(planner: planner, courses: courses, repository: app.repository, cards: on(Feature.flashcards) ? app.cards : null),
    );
  }

  DateTime now() => (clock ?? DateTime.now)();
}

String _newId() => DateTime.now().microsecondsSinceEpoch.toRadixString(36) + (_made++).toRadixString(36);
int _made = 0;

/// Asks for the outline, reads it and shows what it says. The course with the confirmed rows put in and those rows; null when the
/// person left, and then nothing has been changed.
Future<({Course course, OutlineReading reading})?> readCourseOutline(BuildContext context, CourseOutlineHost host, Course course) async {
  final pages = await _outlineText(context, host, course);
  if (pages == null || !context.mounted) return null;
  final read = await _read(context, host, course, pages);
  if (read == null || !context.mounted) return null;
  if (read.reading.isEmpty) {
    await _say(context, tr('Nothing about the course was found in this text.'));
    return null;
  }
  Timetable? table;
  if (host.timetable != null) {
    await host.timetable!.load();
    table = host.timetable!.of(course.folderId);
  }
  if (!context.mounted) return null;
  // (a slot or a row that changes nothing starts switched off)
  for (final s in read.reading.slots) {
    if (slotThere(table, s)) s.chosen = false;
  }
  final matches = matchParts(course, read.reading.parts);
  for (final (i, p) in read.reading.parts.indexed) {
    if (matches[i] != null && !changesPart(matches[i]!, p)) p.chosen = false;
  }
  if (host.timetable == null) read.reading.slots.clear();
  final confirmed = await Navigator.push<bool>(
      context, MaterialPageRoute(builder: (_) => CourseOutlineReview(course: course, reading: read.reading, table: table, note: read.note)));
  if (confirmed != true) return null;
  return (course: mergeOutline(course, read.reading, newId: _newId), reading: read.reading);
}

/// Once the course is saved: the weekly times go into the timetable, and a plan is offered for an exam that has none.
Future<void> afterOutline(BuildContext context, CourseOutlineHost host, Course course, OutlineReading reading) async {
  final timetable = host.timetable;
  if (timetable != null && reading.slots.any((s) => s.chosen)) {
    await timetable.load();
    await timetable.save(mergeSlots(timetable.of(course.folderId) ?? Timetable(folderId: course.folderId), reading.slots, newId: _newId));
  }
  final planning = host.planning;
  if (planning == null || !context.mounted) return;
  await planning.planner.ensureLoaded();
  final now = planning.now();
  final part = [
    for (final d in deadlinesOf([course]))
      if (d.part.kind == 'exam' && canPlanFor(course, d.part, now) && linkedPlan(course, d.part, planning.courses.links, planning.planner.plans) == null) d.part,
  ].firstOrNull;
  if (part == null || !context.mounted) return;
  final yes = await showDialog<bool>(
    context: context,
    builder: (context) => PlatformAlertDialog(
      title: const Text('Make a study plan'),
      content: Text.verbatim(tr('{name} is on {day}. Make a study plan for it?', {'name': part.name, 'day': MaterialLocalizations.of(context).formatShortDate(part.due!)})),
      actions: [
        TextButton(key: const ValueKey('outline-plan-later'), onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
        FilledButton(key: const ValueKey('outline-plan'), onPressed: () => Navigator.pop(context, true), child: const Text('Make a study plan')),
      ],
    ),
  );
  if (yes != true || !context.mounted) return;
  final name = (await host.repository.listFolders()).where((f) => f.id == course.folderId).firstOrNull?.name ?? '';
  if (context.mounted) await planning.make(context, course, part, name);
}

Future<void> _say(BuildContext context, String message) => showDialog<void>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        content: Text.verbatim(message),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
      ),
    );

// ---- the text ----------------------------------------------------------------

enum _Source { note, pdf, paste }

/// The text of the outline, page by page; null when there is none or the person left.
Future<List<String>?> _outlineText(BuildContext context, CourseOutlineHost host, Course course) async {
  Widget way(BuildContext context, _Source source, IconData icon, String label) =>
      SimpleDialogOption(key: ValueKey('outline-from-${source.name}'), onPressed: () => Navigator.pop(context, source), child: Row(children: [Icon(icon), const SizedBox(width: Paper.gapM), Expanded(child: Text(label))]));
  var source = await showDialog<_Source>(
    context: context,
    builder: (context) => SimpleDialog(title: const Text('Read a course outline'), children: [
      way(context, _Source.note, Symbols.note_alt, 'A note of this course'),
      way(context, _Source.pdf, Symbols.picture_as_pdf, 'A PDF file'),
      way(context, _Source.paste, Symbols.content_paste, 'Paste text'),
    ]),
  );
  if (source == null || !context.mounted) return null;
  List<String>? pages;
  if (source == _Source.note) {
    final ids = await ChatScope([ScopeItem(ScopeKind.course, id: course.folderId)]).notes(host.repository);
    final notes = [for (final n in await host.repository.listNotes()) if (ids.contains(n.id)) n];
    if (!context.mounted) return null;
    if (notes.isEmpty) {
      await _say(context, tr('There are no notes in this course yet.'));
      return null;
    }
    final id = await showDialog<String>(context: context, builder: (_) => NotePickerDialog(notes: notes, title: 'Which note is the outline?'));
    if (id == null) return null;
    pages = await _notePages(host, id);
  } else if (source == _Source.pdf) {
    final path = await (host.pickPdf ?? () async => pickedPath(await FilePicker.pickFile(type: FileType.custom, allowedExtensions: const ['pdf'])))();
    if (path == null) return null;
    pages = await host.readPdf(path, null) ?? const [];
  }
  if (pages != null && pages.any((p) => p.trim().isNotEmpty)) return pages;
  if (!context.mounted) return null;
  if (pages != null) {
    // (a scan is only pictures of text)
    final paste = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        content: const Text('There is no text to read here. A scan is only pictures of text: paste the text of the outline instead.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('outline-paste-instead'), onPressed: () => Navigator.pop(context, true), child: const Text('Paste text')),
        ],
      ),
    );
    if (paste != true || !context.mounted) return null;
  }
  final text = await showDialog<String>(context: context, builder: (_) => const _PasteDialog());
  return text == null || text.trim().isEmpty ? null : [text];
}

/// The pages of a note's PDF; of a note without one, its words as one page.
Future<List<String>> _notePages(CourseOutlineHost host, String id) async {
  final rows = await host.repository.database.query('notes', columns: ['document_text', 'pdf_path', 'pdf_files'], where: 'id = ? AND lock_mode = 0', whereArgs: [id]);
  if (rows.isEmpty) return const [];
  final path = rows.single['pdf_path'] as String?;
  if (path != null) {
    return await host.repository.text.pdfPages(id) ?? await host.readPdf(path, NotePdfs.fromJsonText(rows.single['pdf_files'] as String?)) ?? const [];
  }
  final db = host.repository.database;
  return [
    [
      rows.single['document_text'] as String,
      for (final b in await db.query('text_boxes', columns: ['text'], where: 'note_id = ?', whereArgs: [id], orderBy: 'page_index, seq')) b['text'] as String,
      for (final b in await db.query('ink_text', columns: ['text'], where: 'note_id = ?', whereArgs: [id], orderBy: 'page_index, top, left')) b['text'] as String,
    ].where((t) => t.trim().isNotEmpty).join('\n'),
  ];
}

class _PasteDialog extends StatefulWidget {
  const _PasteDialog();

  @override
  State<_PasteDialog> createState() => _PasteDialogState();
}

class _PasteDialogState extends State<_PasteDialog> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Paste text'),
        scrollable: true,
        content: SizedBox(
          width: 520,
          child: TextField(
            key: const ValueKey('outline-paste-field'),
            controller: _text,
            autofocus: true,
            minLines: 6,
            maxLines: 12,
            decoration: InputDecoration(hintText: tr('The text of the course outline'), border: const OutlineInputBorder()),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('outline-read'), onPressed: () => Navigator.pop(context, _text.text), child: const Text('Read the outline')),
        ],
      );
}

// ---- reading it --------------------------------------------------------------

/// What the outline says: by the model when there is one and the person agrees, else by the rules. [note] says when the model was
/// meant to read it and did not.
Future<({OutlineReading reading, String note})?> _read(BuildContext context, CourseOutlineHost host, Course course, List<String> pages) async {
  final today = host.now();
  ({OutlineReading reading, String note}) byRules([String note = '']) => (reading: readOutline(pages, today: today, courseTerm: course.term), note: note);
  final provider = host.ai?.provider;
  if (provider == null || provider.state != ProviderState.ready || !(host.aiOn?.call() ?? true)) return byRules();
  if (provider is OffDevice && (provider as OffDevice).sendsOffDevice) {
    final send = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        content: Text.verbatim(tr('Reading it with AI sends the text of the outline to {destination}.', {'destination': (provider as OffDevice).destination})),
        actions: [
          TextButton(key: const ValueKey('outline-rules'), onPressed: () => Navigator.pop(context, false), child: const Text('Read it without AI')),
          FilledButton(key: const ValueKey('outline-send'), onPressed: () => Navigator.pop(context, true), child: const Text('Send it')),
        ],
      ),
    );
    if (send == null) return null;
    if (!send) return byRules();
  }
  final text = pages.join('\n\n');
  final room = provider is ContextSized ? (provider as ContextSized).contextChars : 24000;
  if (text.length > room) return byRules(tr('The outline is too long for the model, so it was read without AI.'));
  if (!context.mounted) return null;
  final cancel = AiCancel();
  var open = true;
  unawaited(showDialog<void>(
    context: context,
    barrierDismissible: false,
    // (only its Cancel closes it: the back button would leave the pop below to close what is under it)
    builder: (context) => PopScope(
      canPop: false,
      child: PlatformAlertDialog(
        content: const Row(children: [CircularProgressIndicator.adaptive(), SizedBox(width: Paper.gapL), Expanded(child: Text('Reading the outline...'))]),
        actions: [
          TextButton(
            onPressed: () {
              cancel.cancel();
              open = false;
              Navigator.pop(context);
            },
            child: const Text('Cancel'),
          ),
        ],
      ),
    ),
  ));
  OutlineReading? read;
  try {
    final prompt = AiTask.courseOutline.template.fill({'outline': text}, format: AiTexts.courseOutlineFormat.fill({'today': today.toIso8601String().substring(0, 10)}), exact: true);
    final answer = await AiService.completeWhole(provider, prompt, maxTokens: 1500, cancel: cancel);
    read = checkAnswer(answer, pages, today: today, courseTerm: course.term);
  } catch (e) {
    debugPrint('the model could not read the outline: $e');
  }
  if (cancel.cancelled) return null;
  if (open && context.mounted) Navigator.of(context, rootNavigator: true).pop();
  if (read == null || read.isEmpty) return byRules(tr('The model could not read it, so it was read without AI.'));
  return (reading: read, note: '');
}

// ---- the table ---------------------------------------------------------------

String _kindLabel(String k) => switch (k) {
      'exam' => tr('Exam'),
      'assignment' => tr('Assignment'),
      'quiz' => tr('Quiz'),
      'lab' => tr('Lab'),
      _ => tr('Other'),
    };

String _doubtText(OutlineDoubt d) => switch (d) {
      OutlineDoubt.yearGuessed => tr('The year is a guess'),
      OutlineDoubt.orderGuessed => tr('Day and month may be the other way round'),
      OutlineDoubt.range => tr('The first day of a range'),
      OutlineDoubt.check => tr('Check this against the line'),
    };

/// Above this width a graded part is one line of a table; below it, its cells stand under each other.
const _tableWidth = 720.0;

/// What the outline says, for the person to correct, switch off or remove. It changes [reading] only; true when Save was pressed.
class CourseOutlineReview extends StatefulWidget {
  final Course course;
  final OutlineReading reading;
  final Timetable? table;
  final String note;

  const CourseOutlineReview({super.key, required this.course, required this.reading, this.table, this.note = ''});

  @override
  State<CourseOutlineReview> createState() => _CourseOutlineReviewState();
}

class _CourseOutlineReviewState extends State<CourseOutlineReview> {
  OutlineReading get _r => widget.reading;

  String _day(DateTime d) => MaterialLocalizations.of(context).formatShortDate(d);

  String _span(OutlineSlot s) {
    String at(int m) => MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay(hour: m ~/ 60 % 24, minute: m % 60), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
    return '${weekdayName(s.weekday, short: false)} ${at(s.startMinutes)} - ${at(s.endMinutes)}';
  }

  Widget _muted(String text, {Color? color}) => Text.verbatim(text, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color ?? Theme.of(context).colorScheme.onSurfaceVariant));

  Widget _from(OutlineSource s) => _muted(s.page > 0 ? '“${s.line}”, ${tr('page {n}', {'n': s.page})}' : '“${s.line}”');

  Widget _head(String text) => Padding(padding: const EdgeInsets.only(top: Paper.gapXL, bottom: Paper.gapS), child: Text(text, style: Theme.of(context).textTheme.titleSmall));

  Widget _fact(String name, String label, OutlineFact? fact, VoidCallback remove) {
    if (fact == null) return const SizedBox.shrink();
    return Row(key: ValueKey('outline-$name'), crossAxisAlignment: CrossAxisAlignment.start, children: [
      Checkbox(value: fact.chosen, onChanged: (v) => setState(() => fact.chosen = v ?? false)),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(bottom: Paper.gapM),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextFormField(key: ValueKey('outline-field-$name'), initialValue: fact.value, decoration: InputDecoration(labelText: tr(label), isDense: true), onChanged: (v) => fact.value = v),
            _from(fact.source),
          ]),
        ),
      ),
      IconButton(tooltip: tr('Remove'), icon: const Icon(Symbols.close), onPressed: () => setState(remove)),
    ]);
  }

  Widget _row({required Key key, required bool chosen, required ValueChanged<bool> onChosen, required VoidCallback onEdit, required VoidCallback onRemove, required Widget child}) => Column(children: [
        InkWell(
          key: key,
          onTap: onEdit,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Paper.gapS),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Checkbox(value: chosen, onChanged: (v) => setState(() => onChosen(v ?? false))),
              Expanded(child: Padding(padding: const EdgeInsets.only(top: Paper.gapM), child: child)),
              IconButton(tooltip: tr('Remove'), icon: const Icon(Symbols.close), onPressed: () => setState(onRemove)),
            ]),
          ),
        ),
        const Divider(height: 1),
      ]);

  /// What is new about a row that is in the course already.
  List<String> _changes(Assessment mine, OutlinePart p) {
    final next = changedPart(mine, p);
    if (!changesPart(mine, p)) return [tr('Already in the course')];
    return [
      tr('Changes "{name}"', {'name': mine.name}),
      if (next.due != mine.due) '${mine.due == null ? tr('No date') : _day(mine.due!)} -> ${_day(next.due!)}',
      if (next.weight != mine.weight) '${gradeText(GradeScale.percent, mine.weight)} % -> ${gradeText(GradeScale.percent, next.weight)} %',
    ];
  }

  Widget _part(int i, Assessment? mine, bool wide) {
    final p = _r.parts[i];
    final warn = Theme.of(context).colorScheme.tertiary;
    final date = p.date != null ? _day(p.date!) : (p.every.isNotEmpty ? p.every : tr('No day found'));
    final kind = _kindLabel(mine?.kind ?? p.kind);
    final weight = p.weight == null ? '?' : '${gradeText(GradeScale.percent, p.weight!)} %';
    final notes = [
      if (mine != null) _muted(_changes(mine, p).join(' · ')),
      for (final d in p.doubts) _muted(_doubtText(d), color: warn),
    ];
    final dateText = Text.verbatim(date, style: p.date == null && p.every.isEmpty ? TextStyle(color: warn) : null);
    return _row(
      key: ValueKey('outline-part-$i'),
      chosen: p.chosen,
      onChosen: (v) => p.chosen = v,
      onEdit: () => _editPart(p),
      onRemove: () => _r.parts.removeAt(i),
      child: wide
          ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(flex: 3, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text.verbatim(p.name), ...notes])),
              Expanded(flex: 2, child: Text.verbatim(kind)),
              Expanded(flex: 1, child: Text.verbatim(weight)),
              Expanded(flex: 2, child: dateText),
              Expanded(flex: 4, child: _from(p.source)),
            ])
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [Text.verbatim(p.name), Text.verbatim('$kind · $weight'), dateText, ...notes, _from(p.source)]),
    );
  }

  Widget _slot(int i) {
    final s = _r.slots[i];
    final there = sameSlot(widget.table, s);
    return _row(
      key: ValueKey('outline-slot-$i'),
      chosen: s.chosen,
      onChosen: (v) => s.chosen = v,
      onEdit: () => _editSlot(s),
      onRemove: () => _r.slots.removeAt(i),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text.verbatim([_span(s), tr(s.kind.label), if (s.room.isNotEmpty) s.room].join(' · ')),
        if (there != null) _muted(slotThere(widget.table, s) ? tr('Already in the timetable') : tr('Changes the slot in the timetable')),
        for (final d in s.doubts) _muted(_doubtText(d), color: Theme.of(context).colorScheme.tertiary),
        _from(s.source),
      ]),
    );
  }

  Future<void> _editPart(OutlinePart p) async {
    await showDialog<void>(context: context, builder: (_) => _PartRowDialog(p));
    if (mounted) setState(() {});
  }

  Future<void> _editSlot(OutlineSlot s) async {
    await showDialog<void>(context: context, builder: (_) => _SlotRowDialog(s));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final matches = matchParts(widget.course, _r.parts);
    final merged = mergeOutline(widget.course, _r, newId: () => 'preview-${_made++}');
    final sum = weightSum(merged);
    final parts = _r.parts.where((p) => p.chosen).length;
    final anything = parts > 0 || _r.slots.any((s) => s.chosen) || [_r.term, _r.teacher, _r.room, _r.credits].any((f) => f?.chosen ?? false);
    return Scaffold(
      appBar: AppBar(title: const Text('What the outline says')),
      body: LayoutBuilder(builder: (context, box) {
        final wide = box.maxWidth >= _tableWidth;
        return ListView(key: const ValueKey('outline-review'), padding: const EdgeInsets.all(Paper.gapL), children: [
          _muted(tr('Nothing is saved until you press Save. Tap a line to correct it.')),
          if (widget.note.isNotEmpty) _muted(widget.note, color: Theme.of(context).colorScheme.tertiary),
          const SizedBox(height: Paper.gapM),
          _fact('term', 'Term', _r.term, () => _r.term = null),
          _fact('teacher', 'Teacher', _r.teacher, () => _r.teacher = null),
          _fact('room', 'Room', _r.room, () => _r.room = null),
          _fact('credits', 'Credits', _r.credits, () => _r.credits = null),
          if (_r.parts.isNotEmpty) ...[
            _head('Graded parts'),
            const Divider(height: 1),
            if (wide) ...[
              // (the checkbox and the remove button take 48 on each side)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 48, vertical: Paper.gapS),
                child: Row(children: [
                  for (final (flex, label) in const [(3, 'Graded part'), (2, 'Kind'), (1, 'Weight'), (2, 'Date'), (4, 'Read from')]) Expanded(flex: flex, child: _muted(tr(label))),
                ]),
              ),
              const Divider(height: 1),
            ],
            for (var i = 0; i < _r.parts.length; i++) _part(i, matches[i], wide),
            const SizedBox(height: Paper.gapM),
            KeyedSubtree(
              key: const ValueKey('outline-weights'),
              child: (sum - 100).abs() < 0.05
                  ? _muted(tr('The weights add up to 100 %.'))
                  : _muted(tr('The weights add up to {n} %, not 100 %.', {'n': gradeText(GradeScale.percent, sum)}), color: Theme.of(context).colorScheme.tertiary),
            ),
          ],
          if (_r.slots.isNotEmpty) ...[
            _head('Every week'),
            const Divider(height: 1),
            for (var i = 0; i < _r.slots.length; i++) _slot(i),
          ],
        ]);
      }),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Paper.gapL, vertical: Paper.gapM),
          child: Wrap(alignment: WrapAlignment.end, spacing: Paper.gapM, children: [
            TextButton(key: const ValueKey('outline-cancel'), onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(
              key: const ValueKey('outline-save'),
              onPressed: anything ? () => Navigator.pop(context, true) : null,
              child: Text.verbatim(parts == 0 ? tr('Save') : trCount(parts, 'Save {n} part', 'Save {n} parts')),
            ),
          ]),
        ),
      ),
    );
  }
}

/// One graded part of the table, corrected in place.
class _PartRowDialog extends StatefulWidget {
  final OutlinePart part;

  const _PartRowDialog(this.part);

  @override
  State<_PartRowDialog> createState() => _PartRowDialogState();
}

class _PartRowDialogState extends State<_PartRowDialog> {
  late final _name = TextEditingController(text: widget.part.name);
  late final _weight = TextEditingController(text: widget.part.weight == null ? '' : gradeText(GradeScale.percent, widget.part.weight!));
  late var _kind = widget.part.kind;
  late var _date = widget.part.date;

  @override
  void dispose() {
    _name.dispose();
    _weight.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Graded part'),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(key: const ValueKey('outline-part-name'), controller: _name, decoration: InputDecoration(labelText: tr('Name'), isDense: true)),
            DropdownButtonFormField<String>(
              initialValue: _kind,
              isExpanded: true,
              decoration: InputDecoration(labelText: tr('Kind'), isDense: true),
              items: [for (final k in const ['exam', 'assignment', 'quiz', 'lab', 'other']) DropdownMenuItem(value: k, child: Text.verbatim(_kindLabel(k)))],
              onChanged: (k) => setState(() => _kind = k ?? _kind),
            ),
            TextField(key: const ValueKey('outline-part-weight'), controller: _weight, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: tr('Counts (%)'), isDense: true)),
            const SizedBox(height: Paper.gapM),
            OutlinedButton.icon(
              key: const ValueKey('outline-part-date'),
              icon: const Icon(Symbols.event, size: 18),
              label: Text.verbatim(_date == null ? tr('No date') : MaterialLocalizations.of(context).formatShortDate(_date!)),
              onPressed: () async {
                final now = _date ?? DateTime.now();
                final d = await showDatePicker(context: context, initialDate: now, firstDate: DateTime(now.year - 5), lastDate: DateTime(now.year + 5));
                if (d != null) setState(() => _date = d);
              },
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('outline-part-ok'),
            onPressed: () {
              final p = widget.part;
              final weight = double.tryParse(_weight.text.trim().replaceAll(',', '.'));
              if (_name.text.trim().isNotEmpty) p.name = _name.text.trim();
              p.kind = _kind;
              p.weight = weight?.clamp(0, 1000).toDouble();
              p.date = _date;
              // (what the person has looked at is no guess any more)
              p.doubts.clear();
              p.chosen = true;
              Navigator.pop(context);
            },
            child: const Text('Done'),
          ),
        ],
      );
}

/// One weekly time of the table, corrected in place.
class _SlotRowDialog extends StatefulWidget {
  final OutlineSlot slot;

  const _SlotRowDialog(this.slot);

  @override
  State<_SlotRowDialog> createState() => _SlotRowDialogState();
}

class _SlotRowDialogState extends State<_SlotRowDialog> {
  late var _weekday = widget.slot.weekday;
  late var _start = widget.slot.startMinutes;
  late var _end = widget.slot.endMinutes;
  late var _kind = widget.slot.kind;
  late final _room = TextEditingController(text: widget.slot.room);

  @override
  void dispose() {
    _room.dispose();
    super.dispose();
  }

  Widget _time(String name, int minutes, ValueChanged<int> set) => OutlinedButton(
        key: ValueKey('outline-slot-$name'),
        onPressed: () async {
          final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: minutes ~/ 60 % 24, minute: minutes % 60));
          if (t != null) setState(() => set(t.hour * 60 + t.minute));
        },
        child: Text.verbatim(MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay(hour: minutes ~/ 60 % 24, minute: minutes % 60))),
      );

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Every week'),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            DropdownButtonFormField<int>(
              initialValue: _weekday,
              isExpanded: true,
              items: [for (var d = 1; d <= 7; d++) DropdownMenuItem(value: d, child: Text.verbatim(weekdayName(d, short: false)))],
              onChanged: (d) => setState(() => _weekday = d ?? _weekday),
            ),
            const SizedBox(height: Paper.gapM),
            Wrap(spacing: Paper.gapM, children: [_time('start', _start, (m) => _start = m), _time('end', _end, (m) => _end = m)]),
            DropdownButtonFormField<SlotKind>(
              initialValue: _kind,
              isExpanded: true,
              items: [for (final k in SlotKind.values) DropdownMenuItem(value: k, child: Text(k.label))],
              onChanged: (k) => setState(() => _kind = k ?? _kind),
            ),
            TextField(key: const ValueKey('outline-slot-room'), controller: _room, decoration: InputDecoration(labelText: tr('Room'), isDense: true)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('outline-slot-ok'),
            onPressed: _end <= _start
                ? null
                : () {
                    widget.slot
                      ..weekday = _weekday
                      ..startMinutes = _start
                      ..endMinutes = _end
                      ..kind = _kind
                      ..room = _room.text.trim()
                      ..chosen = true;
                    widget.slot.doubts.clear();
                    Navigator.pop(context);
                  },
            child: const Text('Done'),
          ),
        ],
      );
}
