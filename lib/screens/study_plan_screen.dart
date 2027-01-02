import 'dart:async';

import '../util/user_message.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart' hide Text;

import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/study_calendar.dart';
import '../review/study_edits.dart';
import '../review/study_generate.dart' show MaterialDetail;
import '../review/study_material.dart';
import '../review/study_planner.dart';
import '../review/study_schedule.dart';
import '../review/study_topics.dart';
import '../ai/text_provider.dart' show AiCancel;
import '../style/platform_dialog.dart';
import '../sync/caldav_remote.dart';
import '../data/card_repository.dart';
import 'folder_picker.dart';
import 'guided_session.dart' show RoutinePicker;
import '../widgets/note_picker_dialog.dart';
import '../review/study_progress.dart';
import '../review/routine.dart';
import 'study_plan_detail.dart';
import 'study_progress_widgets.dart';
import 'study_session_editor.dart';
import 'study_session_screen.dart';
import 'problem_parts.dart';
import 'study_unit_editor.dart';
import 'study_weeks.dart';

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

String _time(BuildContext context, DateTime t) =>
    MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(t), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));

String _minutesOfDay(BuildContext context, int m) =>
    MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay(hour: m ~/ 60, minute: m % 60), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));

String _hours(int minutes) =>
    minutes < 90 ? trCount(minutes, '{n} minute', '{n} minutes') : tr('{n} hours', {'n': (minutes / 60).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')});

/// Orders titles as a person would: case is ignored and runs of digits are compared as numbers ("Lecture 2" before "Lecture 10").
int compareTitles(String a, String b) {
  final digits = RegExp(r'\d+|\D+');
  final x = digits.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final y = digits.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final p = int.tryParse(x[i]), q = int.tryParse(y[i]);
    final c = p != null && q != null ? (p != q ? p.compareTo(q) : x[i].length.compareTo(y[i].length)) : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  return x.length != y.length ? x.length.compareTo(y.length) : a.compareTo(b);
}

/// Opens the setup of a new plan, for an exam two weeks from today.
void newStudyPlan(BuildContext context, StudyPlanner planner, NoteRepository repository, {DateTime Function()? clock}) {
  final today = _day((clock ?? DateTime.now)());
  final draft = planner.draft(name: '', exam: DateTime(today.year, today.month, today.day + 14));
  Navigator.push(context, MaterialPageRoute<void>(builder: (_) => StudyPlanSetup(planner: planner, repository: repository, entry: draft, isNew: true, clock: clock)));
}

/// Opens the setup of a new plan with what a course knows of it filled in: the [name], the day of the [exam] (and its time) and the
/// notes of the folder [folderId] and of those below it; all of it can be changed. [onSaved] is told the plan's id when it is kept for
/// the first time.
Future<void> newStudyPlanFor(BuildContext context, StudyPlanner planner, NoteRepository repository,
    {required String name, required DateTime exam, int? examTime, required String folderId, required Future<void> Function(String planId) onSaved, DateTime Function()? clock}) async {
  final draft = planner.draft(name: name, exam: exam).copyWith(examTime: () => examTime);
  Future<void>? saved;
  void check() {
    if (planner.plans.any((p) => p.id == draft.id)) saved ??= onSaved(draft.id);
  }

  // (kept is seen at the planner, not at the way back from this page: the page of the tab can go away before the setup does)
  planner.addListener(check);
  try {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => StudyPlanSetup(planner: planner, repository: repository, entry: draft, isNew: true, folderId: folderId, clock: clock)));
    check();
    await saved;
  } finally {
    planner.removeListener(check);
  }
}

/// The plans for exams: how far each is, its next session, and what wants it made again (missed sessions, a new event at the time of
/// one). A new plan is made on [StudyPlanSetup] and shown as a proposal ([StudyProposalPage]) before anything goes in the calendar.
class StudyPlanScreen extends StatefulWidget {
  final StudyPlanner planner;
  final NoteRepository repository;
  final DateTime Function()? clock;

  /// For the sessions' screen: the flashcards, and opening a note at a page.
  final CardRepository? cards;
  final OpenNoteAt? onOpenNoteAt;

  const StudyPlanScreen({super.key, required this.planner, required this.repository, this.clock, this.cards, this.onOpenNoteAt});

  @override
  State<StudyPlanScreen> createState() => _StudyPlanScreenState();
}

class _StudyPlanScreenState extends State<StudyPlanScreen> {
  StudyPlanner get planner => widget.planner;
  NoteRepository get repository => widget.repository;
  DateTime Function()? get clock => widget.clock;
  CardRepository? get cards => widget.cards;
  OpenNoteAt? get onOpenNoteAt => widget.onOpenNoteAt;

  /// The plan whose page is shown here in the tab (null: the list).
  String? _open;

  DateTime _now() => (clock ?? DateTime.now)();

  void _create(BuildContext context) => newStudyPlan(context, planner, repository, clock: clock);

  @override
  Widget build(BuildContext context) {
    final open = _open;
    if (open != null && planner.plans.any((p) => p.id == open)) {
      return StudyPlanDetail(planner: planner, planId: open, clock: clock, cards: cards, onOpenNoteAt: onOpenNoteAt, onBack: () => setState(() => _open = null));
    }
    return ListenableBuilder(
        listenable: planner,
        builder: (context, _) => Scaffold(
          appBar: AppBar(title: Text('Study plans')),
          floatingActionButton: FloatingActionButton.extended(
            key: const ValueKey('new-study-plan'),
            onPressed: () => _create(context),
            icon: const Icon(Symbols.add),
            label: Text('New plan'),
          ),
          body: planner.plans.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      'Say what the exam is, when it is and what to study for it. The app cuts the material into parts, finds free times in your calendar and shows you the sessions. Nothing goes in your calendar until you approve it.',
                      key: const ValueKey('study-plans-empty'),
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                  children: [
                    for (final p in planner.plans) StudyPlanCard(planner: planner, repository: repository, entry: p, now: _now(), clock: clock, cards: cards, onOpenNoteAt: onOpenNoteAt, onView: () => setState(() => _open = p.id)),
                  ],
                ),
        ),
      );
  }
}

/// One plan in a list of plans: how far it is, its next session, and what wants it made again.
class StudyPlanCard extends StatelessWidget {
  final StudyPlanner planner;
  final NoteRepository repository;
  final StudyPlanEntry entry;
  final DateTime now;
  final DateTime Function()? clock;
  final CardRepository? cards;
  final OpenNoteAt? onOpenNoteAt;
  final VoidCallback onView;

  const StudyPlanCard({super.key, required this.planner, required this.repository, required this.entry, required this.now, required this.onView, this.clock, this.cards, this.onOpenNoteAt});

  Future<void> _again(BuildContext context) async {
    final proposal = await planner.propose(entry);
    if (!context.mounted) return;
    await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => StudyProposalPage(planner: planner, proposal: proposal, clock: clock)));
  }

  void _view(BuildContext context) => onView();

  Future<void> _delete(BuildContext context) => confirmDeletePlan(context, planner, entry);

  @override
  Widget build(BuildContext context) {
    final l = MaterialLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final days = entry.exam.difference(_day(now)).inDays;
    final next = entry.sessions.where((s) => s.session.start.isAfter(now) && !s.credited).firstOrNull;
    // the session to open: the one being studied or today's, else the next one
    final current = planner.current();
    final open = current != null && current.plan.id == entry.id ? current.session : next;
    final attention = planner.attentionOf(entry.id);
    final reasons = [
      if (attention.unbooked) tr('The sessions are not in your calendar yet.'),
      if (attention.missed > 0) trCount(attention.missed, '{n} session went by without being ticked off.', '{n} sessions went by without being ticked off.'),
      if (attention.clashes > 0) trCount(attention.clashes, '{n} session now clashes with an event.', '{n} sessions now clash with an event.'),
      if (attention.dropped > 0) trCount(attention.dropped, 'The to-do of {n} session was deleted.', 'The to-dos of {n} sessions were deleted.'),
      if (attention.unfinished > 0) trCount(attention.unfinished, '{n} session left work undone.', '{n} sessions left work undone.'),
      if (attention.gaps > 0)
        trCount(attention.gaps, '{n} part is weak or fading before the exam: make the plan again to give it more time.', '{n} parts are weak or fading before the exam: make the plan again to give them more time.'),
      if (attention.removed > 0)
        trCount(attention.removed, '{n} session was deleted in your calendar: its time is kept free.', '{n} sessions were deleted in your calendar: their time is kept free.'),
      if ((attention.pace ?? 1) > 1) tr('You take about {n} % longer than the plan expected.', {'n': ((attention.pace! - 1) * 100).round()}),
      if ((attention.pace ?? 1) < 1) tr('You are about {n} % quicker than the plan expected.', {'n': ((1 - attention.pace!) * 100).round()}),
    ];
    final progress = PlanProgress.of(entry, now, index: planner.mastery?.index);
    final booked = entry.sessions;
    final doneCount = booked.where((s) => s.credited).length;
    final leftMinutes = booked.where((s) => !s.credited && s.session.end.isAfter(now)).fold<int>(0, (n, s) => n + s.session.minutes);
    final parts = entry.units.where((u) => u.included).length;
    final summaries = entry.units.where((u) => u.included && entry.material.containsKey(u.id)).length;
    final facts = [
      if (booked.isNotEmpty) tr('{done} of {all} sessions done', {'done': doneCount, 'all': booked.length}),
      if (booked.isNotEmpty) tr('{time} still to study', {'time': _hours(leftMinutes)}),
      if (parts > 0) trCount(parts, '{n} part', '{n} parts'),
      if (summaries > 0) trCount(summaries, '{n} summary', '{n} summaries'),
    ];
    return Card(
      key: ValueKey('study-plan-${entry.id}'),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
       key: ValueKey('study-view-${entry.id}'),
       onTap: () => _view(context),
       child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 4, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text.verbatim(entry.name, style: Theme.of(context).textTheme.titleMedium)),
            PopupMenuButton<String>(
              key: ValueKey('study-menu-${entry.id}'),
              tooltip: tr('More'),
              onSelected: (v) {
                if (v == 'edit') {
                  Navigator.push(context, MaterialPageRoute<void>(builder: (_) => StudyPlanSetup(planner: planner, repository: repository, entry: entry, clock: clock)));
                } else if (v == 'again') {
                  _again(context);
                } else {
                  _delete(context);
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(key: const ValueKey('study-edit'), value: 'edit', child: Text('Change the plan')),
                PopupMenuItem(key: const ValueKey('study-again'), value: 'again', child: Text('Make the plan again')),
                PopupMenuItem(key: ValueKey('study-remove-${entry.id}'), value: 'delete', child: Text('Delete')),
              ],
            ),
          ]),
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.verbatim(days == 0
                  ? tr('The exam is today')
                  : trCount(days, '{n} day left: the exam is on {day}', '{n} days left: the exam is on {day}').replaceAll('{day}', l.formatMediumDate(entry.exam))),
              if (entry.units.any((u) => u.included)) ...[
                const SizedBox(height: 8),
                PlanProgressBlock(progress: progress, barHeight: 6),
              ],
              if (facts.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text.verbatim(facts.join(' · '), style: Theme.of(context).textTheme.bodySmall)),
              const SizedBox(height: 6),
              Text.verbatim(
                next == null ? tr('No session to come') : tr('Next: {when}, {what}', {'when': '${l.formatMediumDate(next.session.start)} ${_time(context, next.session.start)}', 'what': next.title}),
                key: ValueKey('study-next-${entry.id}'),
              ),
              Wrap(spacing: 8, children: [
                TextButton.icon(
                  key: ValueKey('study-detail-${entry.id}'),
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: () => _view(context),
                  icon: const Icon(Symbols.list_alt),
                  label: Text('View the plan'),
                ),
              if (open != null)
                  TextButton.icon(
                    key: ValueKey('study-open-${entry.id}'),
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    onPressed: () => openStudySession(context, planner, entry.id, open.key, cards: cards, onOpenNoteAt: onOpenNoteAt, clock: clock),
                    icon: const Icon(Symbols.play_circle),
                    label: Text.verbatim(planner.running?.key == open.key && planner.running?.planId == entry.id ? tr('Go on with the session') : tr('Open the session')),
                  ),
              ]),
              if (reasons.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  key: ValueKey('study-attention-${entry.id}'),
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: scheme.secondaryContainer, borderRadius: BorderRadius.circular(8)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    for (final r in reasons) Text.verbatim(r, style: TextStyle(color: scheme.onSecondaryContainer)),
                    const SizedBox(height: 6),
                    FilledButton.tonal(key: ValueKey('study-replan-${entry.id}'), onPressed: () => _again(context), child: Text('Make the plan again')),
                  ]),
                ),
              ],
            ]),
          ),
        ]),
      ),
      ),
    );
  }
}

/// How the flashcards are part of a plan.
enum _Cards { notes, all, none }

/// What a plan is made of: the exam, the material (the notes, cut into parts that can be left out and said to be easy or hard), the
/// flashcards, the hours to study in and where the sessions go. "See the plan" shows the proposal; nothing is kept before it is approved.
class StudyPlanSetup extends StatefulWidget {
  final StudyPlanner planner;
  final NoteRepository repository;
  final StudyPlanEntry entry;
  final bool isNew;
  final DateTime Function()? clock;

  /// The folder whose notes a new plan starts with (a course's); null: none.
  final String? folderId;

  const StudyPlanSetup({super.key, required this.planner, required this.repository, required this.entry, this.isNew = false, this.folderId, this.clock});

  @override
  State<StudyPlanSetup> createState() => _StudyPlanSetupState();
}

class _StudyPlanSetupState extends State<StudyPlanSetup> {
  late final _name = TextEditingController(text: widget.entry.name);
  late StudyPlanEntry _e = widget.entry;
  late _Cards _cards = widget.isNew || (widget.entry.cardSources?.isNotEmpty ?? false) ? _Cards.notes : (widget.entry.cardSources == null ? _Cards.all : _Cards.none);
  Map<String, NoteSummary> _notes = const {};
  Map<String, int> _cardCounts = const {};
  List<CalendarInfo> _calendars = const [];
  List<CalendarPlace> _places = const [];
  bool _loaded = false, _busy = false;

  /// Whether notes that were added are being read (a PDF not read yet takes a while), and how far the notes of a folder are.
  bool _reading = false;
  double? _readDone;

  /// The note whose pages are being cut by topic, how far that is, and what stops it.
  String? _splitting;
  double? _splitDone;
  AiCancel? _splitCancel;

  /// Whether summaries and cards are being made, how far that is, what stops it, and what the last run made.
  bool _making = false;
  double? _madeDone;
  AiCancel? _makeCancel;
  String? _madeText;

  /// The notes whose parts are shown, and the folds that were opened.
  final _openNotes = <String>{}, _openFolds = <String>{};

  /// The routines there are and the one used by default, for what the fold of the routine says.
  List<Routine> _routines = const [];
  String _defaultRoutine = Routine.guided;
  StreamSubscription<void>? _routineChanges;

  DateTime get _today => _day((widget.clock ?? DateTime.now)());

  @override
  void initState() {
    super.initState();
    _load();
    _loadRoutines();
    _routineChanges = widget.planner.routines.changes.listen((_) => _loadRoutines());
  }

  Future<void> _loadRoutines() async {
    final all = await widget.planner.routines.all(), id = await widget.planner.routines.defaultId();
    if (!mounted) return;
    setState(() {
      _routines = all;
      _defaultRoutine = id;
    });
  }

  @override
  void dispose() {
    _routineChanges?.cancel();
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final notes = await widget.repository.listNotes();
    final counts = await widget.planner.sourceCounts();
    final cal = widget.planner.calendar;
    var calendars = const <CalendarInfo>[];
    try {
      calendars = await cal?.writable() ?? const [];
    } catch (_) {
      // no calendar to offer
    }
    if (!mounted) return;
    setState(() {
      _notes = {for (final n in notes) n.id: n};
      _cardCounts = counts;
      _calendars = calendars;
      _places = cal?.places ?? const [];
      _loaded = true;
      // (a new plan is in no calendar: putting it in one is a choice)
    });
    if (widget.folderId case final folder?) await _addNotesOf(folder, await widget.repository.listFolders());
  }

  /// The calendar the sessions go to when the person chooses to put them in one: the "Study" calendar, else a new one, else the first.
  CalendarTarget? get _defaultCalendar {
    final study = _calendars.where((c) => c.name == tr('Study')).firstOrNull;
    if (study != null) return CalendarTarget.calendar(study.key);
    if (_places.isNotEmpty) return CalendarTarget.makeAt(_places.first);
    if (_calendars.isNotEmpty) return CalendarTarget.calendar(_calendars.first.key);
    return null;
  }

  List<String> get _noteIds => <String>{for (final u in _e.units) if (!u.manual) u.noteId}.toList();

  /// The parts of a note as this plan reads them: at its pace, and with its choice about the slides that matter less.
  Future<List<StudyUnit>> _unitsOf(String noteId) => widget.planner.unitsOf(noteId, perPage: _e.minutesPerPage, skipNonImportant: _e.skipNonImportant);

  bool _toMake(StudyUnit u) => u.included && !u.manual && !_e.material.containsKey(u.id);

  /// The notes whose cards are studied with "the cards of these notes": the plan's notes, or (for an old plan of cards only, which
  /// has no notes) the notes it took its cards from.
  Iterable<String> get _cardNotes => _noteIds.isNotEmpty ? _noteIds : (widget.entry.cardSources ?? const <String>{});

  Future<void> _addNote() async {
    final taken = _noteIds.toSet();
    final choices = [for (final n in _notes.values) if (!n.locked && !taken.contains(n.id)) n];
    final id = await showDialog<String>(context: context, builder: (_) => NotePickerDialog(notes: choices, title: tr('A note to study')));
    if (id == null || !mounted) return;
    final units = await _whileReading(() => _unitsOf(id));
    if (!mounted) return;
    if (units.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Nothing to study was found in that note.')));
      return;
    }
    setState(() => _e = _e.copyWith(units: [..._e.units, ...units]));
  }

  Future<T> _whileReading<T>(Future<T> Function() read) async {
    setState(() {
      _reading = true;
      _readDone = null;
    });
    try {
      return await read();
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  /// Adds every note of a folder and of its subfolders (subfolders after the folder's own notes, each folder's notes by title), as if
  /// each was added on its own; locked notes, notes already in the plan and notes with nothing to study are left out.
  Future<void> _addFolder() async {
    final folders = await widget.repository.listFolders();
    if (!mounted) return;
    if (folders.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('There are no folders yet.')));
      return;
    }
    final picked = await pickFolder(context, folders: folders, title: tr('A folder to study'), offerTopLevel: false);
    final folderId = picked?.$1;
    if (folderId == null || !mounted) return;
    await _addNotesOf(folderId, folders, say: true);
  }

  /// Adds the notes of [folderId] and of the folders below it; [say]: tells what was left out.
  Future<void> _addNotesOf(String folderId, List<FolderEntry> folders, {bool say = false}) async {
    if (!mounted) return;
    final taken = _noteIds.toSet();
    final ids = <String>[];
    void collect(String folder) {
      final own = [for (final n in _notes.values) if (n.folderId == folder && !n.locked && !taken.contains(n.id)) n]
        ..sort((a, b) => compareTitles(a.shownTitle, b.shownTitle));
      ids.addAll(own.map((n) => n.id));
      for (final f in folders) {
        if (f.parentId == folder) collect(f.id);
      }
    }

    collect(folderId);
    final added = <StudyUnit>[];
    var empty = 0;
    await _whileReading(() async {
      for (final (i, id) in ids.indexed) {
        if (!mounted) return;
        if (ids.length > 1) setState(() => _readDone = i / ids.length);
        final units = await _unitsOf(id);
        if (units.isEmpty) empty++;
        added.addAll(units);
      }
    });
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (added.isEmpty) {
      if (!say) return;
      messenger.showSnackBar(SnackBar(content: Text(ids.isEmpty ? 'That folder has no notes to add.' : 'Nothing to study was found in the notes of that folder.')));
      return;
    }
    setState(() => _e = _e.copyWith(units: [..._e.units, ...added]));
    if (say && empty > 0) messenger.showSnackBar(SnackBar(content: Text.verbatim(trCount(empty, 'Nothing to study was found in 1 note; it was left out.', 'Nothing to study was found in {n} notes; they were left out.'))));
  }

  bool _canSplit(String noteId) => (widget.planner.topics?.ready ?? false) && StudyTopicSplitter.canSplit(_e.units, noteId);

  /// Cuts the runs of pages of [noteId] by their topics (with the AI model); what was done of them is carried over page by page.
  Future<void> _split(String noteId) async {
    final topics = widget.planner.topics;
    if (topics == null) return;
    final cancel = AiCancel();
    setState(() {
      _splitting = noteId;
      _splitDone = null;
      _splitCancel = cancel;
    });
    try {
      final r = await topics.split(_e.units, _e.progress, noteId, cancel: cancel, onProgress: (d) {
        if (mounted) setState(() => _splitDone = d);
      });
      if (mounted) setState(() => _e = _e.copyWith(units: r.units, progress: r.progress));
    } catch (err) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(userMessage(err))));
    } finally {
      if (mounted) {
        setState(() {
          _splitting = null;
          _splitCancel = null;
        });
      }
    }
  }

  /// Makes the summaries and the flashcards of the parts that have none (with the AI model), as much as the words and the time call for.
  bool _autoMake = true;
  MaterialDetail _detail = MaterialDetail.standard;

  Future<void> _make({bool again = false}) async {
    final cancel = AiCancel();
    setState(() {
      _making = true;
      _madeDone = null;
      _makeCancel = cancel;
      _madeText = null;
    });
    try {
      final r = await widget.planner.makeMaterial(_e, again: again, detail: _detail, cancel: cancel, onProgress: (d) {
        if (mounted) setState(() => _madeDone = d);
      });
      final counts = await widget.planner.sourceCounts();
      if (!mounted) return;
      setState(() {
        _e = r.entry;
        _cardCounts = counts;
        _madeText = r.units == 0
            ? tr('Nothing was made.')
            : tr('Made for {parts} and {cards}.', {'parts': trCount(r.units, '{n} part', '{n} parts'), 'cards': trCount(r.cards, '{n} new flashcard', '{n} new flashcards')});
      });
    } catch (err) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(userMessage(err))));
    } finally {
      if (mounted) {
        setState(() {
          _making = false;
          _makeCancel = null;
        });
      }
    }
  }

  void _edit(UnitEdit edit) => setState(() => _e = applyEdit(_e, edit));

  void _setUnit(String id, {Difficulty? difficulty, bool? included}) =>
      _edit(UnitEdit.set(NoteRepository.newId(), (widget.clock ?? DateTime.now)().millisecondsSinceEpoch, id, difficulty: difficulty, included: included));

  /// Gives the parts of the note [noteId] [total] minutes in all.
  void _setTotal(String noteId, int total) {
    final edits = totalTimeEdits([for (final u in _e.units) if (u.noteId == noteId) u], total, at: (widget.clock ?? DateTime.now)().millisecondsSinceEpoch, newKey: NoteRepository.newId);
    setState(() => _e = edits.fold(_e, applyEdit));
  }

  /// Studies all parts of the note [noteId], or none of them.
  void _setNoteIncluded(String noteId, bool included) => setState(() {
        for (final u in [for (final u in _e.units) if (u.noteId == noteId && u.included != included) u]) {
          _e = applyEdit(_e, UnitEdit.set(NoteRepository.newId(), (widget.clock ?? DateTime.now)().millisecondsSinceEpoch, u.id, included: included));
        }
      });

  void _setNoteDifficulty(String noteId, Difficulty difficulty) => setState(() {
        for (final u in [for (final u in _e.units) if (u.noteId == noteId && u.difficulty != difficulty) u]) {
          _e = applyEdit(_e, UnitEdit.set(NoteRepository.newId(), (widget.clock ?? DateTime.now)().millisecondsSinceEpoch, u.id, difficulty: difficulty));
        }
      });

  /// Times the parts again with or without the slides that matter less; they stay cut as they are.
  Future<void> _setSkip(bool skip) async {
    setState(() => _e = _e.copyWith(skipNonImportant: skip));
    final timed = await _whileReading(() => widget.planner.retimed(_e.units, perPage: _e.minutesPerPage, skipNonImportant: skip));
    if (!mounted) return;
    final minutes = {for (final u in timed) u.id: u.minutes};
    setState(() => _e = _e.copyWith(units: [for (final u in _e.units) u.edited ? u : u.copyWith(minutes: minutes[u.id])]));
  }

  void _toggleFold(String name) => setState(() => _openFolds.contains(name) ? _openFolds.remove(name) : _openFolds.add(name));

  Future<void> _addPart() async {
    final edit = await askForPart(context, clock: widget.clock);
    if (edit != null && mounted) _edit(edit);
  }

  /// Reads the note again: the parts changed by hand stay as they are.
  Future<void> _reread(String noteId) async {
    final fresh = await _unitsOf(noteId);
    if (!mounted) return;
    if (fresh.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Nothing to study was found in that note.')));
      return;
    }
    setState(() => _e = _e.copyWith(units: rereadUnits(_e.units, noteId, fresh, () => '$noteId#m${NoteRepository.newId()}')));
  }

  Set<String>? get _cardSources => switch (_cards) { _Cards.all => null, _Cards.none => const {}, _Cards.notes => _cardNotes.toSet() };

  int _cardsOf(_Cards c) => switch (c) {
        _Cards.all => _cardCounts.values.fold(0, (n, v) => n + v),
        _Cards.none => 0,
        _Cards.notes => _cardNotes.fold(0, (n, id) => n + (_cardCounts[id] ?? 0)),
      };

  bool get _ready => _name.text.trim().isNotEmpty && (_e.units.any((u) => u.included) || _cardsOf(_cards) > 0) && _e.windowEnd > _e.windowStart && _e.daysOff.length < 7;

  Future<void> _see() async {
    setState(() => _busy = true);
    try {
      if (_autoMake && widget.planner.canMakeMaterial && _e.units.any(_toMake)) await _make();
      if (!mounted) return;
      final draft = _e.copyWith(name: _name.text.trim(), cardSources: () => _cardSources);
      final proposal = await widget.planner.propose(draft);
      if (!mounted) return;
      final approved = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => StudyProposalPage(planner: widget.planner, proposal: proposal, clock: widget.clock)));
      if (approved == true && mounted) Navigator.pop(context);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<int?> _pickTime(int minutes) async {
    final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60));
    return t == null ? null : t.hour * 60 + t.minute;
  }

  /// The plan's calendar is a phone calendar of another device (this device's calendars are not it, whatever their names).
  late final bool _elsewhere = !widget.planner.writesCalendarOf(widget.entry);

  String _targetLabel(CalendarTarget t) {
    if (t.make == CalendarPlace.phone) return tr('A new "Study" calendar on this device');
    if (t.make == CalendarPlace.server) return tr('A new "Study" calendar on the calendar server');
    if (t.key == null) return tr('No calendar: to-dos only');
    if (_elsewhere && t.key == widget.entry.target.key) return tr('The calendar on your other device');
    return _calendars.where((c) => c.key == t.key).firstOrNull?.name ?? tr('The calendar chosen before');
  }

  Widget _heading(String text) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 6),
        child: Text.verbatim(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
      );

  @override
  Widget build(BuildContext context) {
    final l = MaterialLocalizations.of(context);
    final targets = <CalendarTarget>{
      for (final c in _calendars)
        if (!_elsewhere || c.key != widget.entry.target.key) CalendarTarget.calendar(c.key),
      for (final p in _places) CalendarTarget.makeAt(p),
      const CalendarTarget.none(),
      _e.target,
    }.toList();
    // (a fold with something wrong in it is open, and stays open once that is put right)
    final noDay = _e.daysOff.length >= 7, noTime = _e.windowEnd <= _e.windowStart;
    if (noDay || noTime) _openFolds.add('when');
    final routine = (_routines.where((r) => r.id == _e.routine).firstOrNull ?? _routines.where((r) => r.id == _defaultRoutine).firstOrNull)?.title;
    return Scaffold(
      appBar: AppBar(title: Text.verbatim(widget.isNew ? tr('New study plan') : tr('Change the plan'))),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView(key: const ValueKey('study-setup-list'), padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
                  TextField(
                    key: const ValueKey('study-name'),
                    controller: _name,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(labelText: tr('What is the exam?'), hintText: tr('Biology')),
                  ),
                  const SizedBox(height: 12),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    OutlinedButton.icon(
                      key: const ValueKey('study-exam-day'),
                      icon: const Icon(Symbols.calendar_today, size: 18),
                      label: Text.verbatim('${tr('Exam on')} ${l.formatMediumDate(_e.exam)}'),
                      onPressed: () async {
                        final picked = await showDatePicker(context: context, initialDate: _e.exam.isBefore(_today) ? _today : _e.exam, firstDate: _today, lastDate: DateTime(_today.year + 2));
                        if (picked != null) setState(() => _e = _e.copyWith(exam: picked));
                      },
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('study-exam-time'),
                      icon: const Icon(Symbols.schedule, size: 18),
                      label: Text.verbatim(_e.examTime == null ? tr('At what time? (optional)') : tr('At {time}', {'time': _minutesOfDay(context, _e.examTime!)})),
                      onPressed: () async {
                        final t = await _pickTime(_e.examTime ?? 9 * 60);
                        if (t != null) setState(() => _e = _e.copyWith(examTime: () => t));
                      },
                    ),
                    if (_e.examTime != null)
                      IconButton(tooltip: tr('No time'), icon: const Icon(Symbols.close), onPressed: () => setState(() => _e = _e.copyWith(examTime: () => null))),
                  ]),

                  _heading(tr('What to study')),
                  if (_e.units.isEmpty)
                    Text('Add the notes and PDFs for this exam, one by one or a whole folder at once. Each is cut into parts by its chapters and headings (or into runs of pages); leave out what is not needed and say what is hard.'),
                  for (final id in _noteIds) _noteBlock(id),
                  if (_e.units.any((u) => u.manual)) _noteBlock(''),
                  const SizedBox(height: 8),
                  if (_reading) Padding(padding: const EdgeInsets.only(bottom: 8), child: LinearProgressIndicator(key: const ValueKey('study-reading'), value: _readDone)),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Wrap(spacing: 8, runSpacing: 8, children: [
                      OutlinedButton.icon(key: const ValueKey('study-add-note'), onPressed: _reading ? null : _addNote, icon: const Icon(Symbols.add), label: Text('Add a note')),
                      OutlinedButton.icon(key: const ValueKey('study-add-folder'), onPressed: _reading ? null : _addFolder, icon: const Icon(Symbols.create_new_folder), label: Text('Add a folder')),
                      OutlinedButton.icon(key: const ValueKey('study-add-part'), onPressed: _addPart, icon: const Icon(Symbols.edit_note), label: Text('Write a part')),
                      AddProblemParts(planner: widget.planner, parts: _e.units, clock: widget.clock, onAdd: (edits) => edits.forEach(_edit)),
                      if (_e.units.isNotEmpty)
                        OutlinedButton.icon(
                          key: const ValueKey('study-edit-parts'),
                          onPressed: _splitting != null || _making
                              ? null
                              : () => openUnitEditor(context, _e,
                                  onChanged: (e) => setState(() => _e = e), noteTitles: {for (final n in _notes.values) n.id: n.shownTitle}, clock: widget.clock, planner: widget.planner),
                          icon: const Icon(Symbols.edit),
                          label: Text('Edit the parts'),
                        ),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<_Cards>(
                    key: const ValueKey('study-cards'),
                    isExpanded: true,
                    initialValue: _cards,
                    decoration: InputDecoration(labelText: tr('Flashcards')),
                    items: [
                      DropdownMenuItem(value: _Cards.notes, child: Text.verbatim(tr('The cards of these notes ({n})', {'n': _cardsOf(_Cards.notes)}))),
                      DropdownMenuItem(value: _Cards.all, child: Text.verbatim(tr('All my cards ({n})', {'n': _cardsOf(_Cards.all)}))),
                      DropdownMenuItem(value: _Cards.none, child: Text('No flashcards')),
                    ],
                    onChanged: (v) => setState(() => _cards = v ?? _cards),
                  ),

                  if (_noteIds.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    _Fold(
                      name: 'material',
                      title: tr('Summaries and flashcards'),
                      summary: [
                        if (!widget.planner.canMakeMaterial)
                          widget.planner.maker?.enabled() == false ? tr('The AI is switched off') : tr('No AI model is ready')
                        else ...[
                          switch (_detail) { MaterialDetail.brief => tr('Brief'), MaterialDetail.standard => tr('Normal'), MaterialDetail.thorough => tr('Thorough') },
                          _autoMake ? tr('Made when you look at the plan') : tr('Made when you ask'),
                        ],
                      ].join(' · '),
                      // (what is being made is seen, and can be stopped)
                      open: _making || _openFolds.contains('material'),
                      onToggle: () => _toggleFold('material'),
                      children: [
                    Text(
                      'Made from the pages with the AI: a summary and flashcards for each part, as many as its length and the time until the exam call for. The sessions use them, and the parts get a quiz.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    if (widget.planner.canMakeMaterial)
                      SwitchListTile(
                        key: const ValueKey('study-make-auto'),
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: _autoMake,
                        onChanged: (v) => setState(() => _autoMake = v),
                        title: Text('Make them when I look at the plan'),
                      ),
                    const SizedBox(height: 8),
                    Text('How much detail', style: Theme.of(context).textTheme.bodySmall),
                    const SizedBox(height: 4),
                    SegmentedButton<MaterialDetail>(
                      key: const ValueKey('study-make-detail'),
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(value: MaterialDetail.brief, label: Text('Brief')),
                        ButtonSegment(value: MaterialDetail.standard, label: Text('Normal')),
                        ButtonSegment(value: MaterialDetail.thorough, label: Text('Thorough')),
                      ],
                      selected: {_detail},
                      onSelectionChanged: _making ? null : (v) => setState(() => _detail = v.first),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        switch (_detail) {
                          MaterialDetail.brief => 'The core ideas only: a few cards for a page or slide.',
                          MaterialDetail.standard => 'The main ideas of each page, as far as it has material for.',
                          MaterialDetail.thorough => 'Goes through the page in depth: many cards for a long page.',
                        },
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 4, children: [
                      if (_making)
                        OutlinedButton.icon(key: const ValueKey('study-make-stop'), onPressed: () => _makeCancel?.cancel(), icon: const Icon(Symbols.stop_circle), label: Text('Stop'))
                      else
                        FilledButton.tonalIcon(
                          key: const ValueKey('study-make'),
                          onPressed: widget.planner.canMakeMaterial && _splitting == null ? () => _make() : null,
                          icon: const Icon(Symbols.auto_awesome),
                          label: Text(_e.units.any(_toMake) ? 'Make them' : 'Make them again'),
                        ),
                      if (!_making && _e.material.isNotEmpty && !_e.units.any(_toMake))
                        TextButton(key: const ValueKey('study-make-again'), onPressed: widget.planner.canMakeMaterial ? () => _make(again: true) : null, child: Text('Make all new')),
                    ]),
                    if (_making) Padding(padding: const EdgeInsets.only(top: 8), child: LinearProgressIndicator(value: _madeDone)),
                    if (!widget.planner.canMakeMaterial && !_making)
                      Padding(padding: const EdgeInsets.only(top: 4), child: Text(widget.planner.maker?.enabled() == false ? 'The AI is switched off. Switch it on in the settings to get summaries and flashcards.' : 'No AI model is ready. Download or connect one in the AI settings to get summaries and flashcards.', style: Theme.of(context).textTheme.bodySmall)),
                    if (_madeText != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text.verbatim(_madeText!, key: const ValueKey('study-made'))),
                    if (_e.material.isNotEmpty && _madeText == null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text.verbatim(tr('{parts} have a summary.', {'parts': trCount(_e.units.where((u) => _e.material.containsKey(u.id)).length, '{n} part', '{n} parts')})),
                      ),
                      ],
                    ),
                  ],
                  if (_e.units.any((u) => u.hasPages))
                    _Fold(
                      name: 'slides',
                      title: tr('Intro and reference slides'),
                      summary: _e.skipNonImportant ? tr('Skipped') : tr('Studied too'),
                      open: _openFolds.contains('slides'),
                      onToggle: () => _toggleFold('slides'),
                      children: [
                        SwitchListTile.adaptive(
                          key: const ValueKey('study-skip-non-important'),
                          contentPadding: EdgeInsets.zero,
                          value: _e.skipNonImportant,
                          title: Text('Skip intro, outline and reference slides'),
                          onChanged: _reading ? null : _setSkip,
                        ),
                      ],
                    ),

                  _Fold(
                    name: 'when',
                    title: tr('When to study'),
                    summary: noTime
                        ? tr('The end has to be after the start.')
                        : noDay
                            ? tr('No day is left to study on.')
                            : [
                                '${_minutesOfDay(context, _e.windowStart)}-${_minutesOfDay(context, _e.windowEnd)}',
                                tr('up to {time} a day', {'time': _hours(_e.maxPerDay)}),
                                tr('{n} min sessions', {'n': _e.sessionLength}),
                              ].join(' · '),
                    problem: noTime || noDay,
                    open: noTime || noDay || _openFolds.contains('when'),
                    onToggle: () => _toggleFold('when'),
                    children: [
                  Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 4, children: [
                    Text('Between'),
                    OutlinedButton(
                      key: const ValueKey('study-from'),
                      onPressed: () async {
                        final t = await _pickTime(_e.windowStart);
                        if (t != null) setState(() => _e = _e.copyWith(windowStart: t));
                      },
                      child: Text.verbatim(_minutesOfDay(context, _e.windowStart)),
                    ),
                    Text('and'),
                    OutlinedButton(
                      key: const ValueKey('study-until'),
                      onPressed: () async {
                        final t = await _pickTime(_e.windowEnd);
                        if (t != null) setState(() => _e = _e.copyWith(windowEnd: t));
                      },
                      child: Text.verbatim(_minutesOfDay(context, _e.windowEnd)),
                    ),
                  ]),
                  if (_e.windowEnd <= _e.windowStart) Text('The end has to be after the start.', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  const SizedBox(height: 8),
                  Text('No study on'),
                  if (noDay) Text('No day is left to study on.', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  Wrap(spacing: 6, children: [
                    for (var d = 1; d <= 7; d++)
                      FilterChip(
                        key: ValueKey('study-off-$d'),
                        label: Text.verbatim(l.narrowWeekdays[d % 7]),
                        selected: _e.daysOff.contains(d),
                        onSelected: (on) => setState(() => _e = _e.copyWith(daysOff: on ? {..._e.daysOff, d} : ({..._e.daysOff}..remove(d)))),
                      ),
                  ]),
                  const SizedBox(height: 8),
                  Text.verbatim(tr('At most {time} a day', {'time': _hours(_e.maxPerDay)})),
                  Slider.adaptive(
                    key: const ValueKey('study-max'),
                    min: 30,
                    max: 360,
                    divisions: 22,
                    value: _e.maxPerDay.clamp(30, 360).toDouble(),
                    onChanged: (v) => setState(() => _e = _e.copyWith(maxPerDay: v.round())),
                  ),
                  Text('Sessions of'),
                  const SizedBox(height: 4),
                  Wrap(spacing: 6, children: [
                    for (final m in const [25, 45, 60, 90])
                      ChoiceChip(
                        key: ValueKey('study-length-$m'),
                        label: Text.verbatim(trCount(m, '{n} minute', '{n} minutes')),
                        selected: _e.sessionLength == m,
                        onSelected: (_) => setState(() => _e = _e.copyWith(sessionLength: m)),
                      ),
                  ]),

                    ],
                  ),
                  _Fold(
                    name: 'routine',
                    title: tr('Routine and calendar'),
                    summary: [?routine, _e.target.isNone ? tr('No calendar: to-dos only') : _targetLabel(_e.target)].join(' · '),
                    open: _openFolds.contains('routine'),
                    onToggle: () => _toggleFold('routine'),
                    children: [
                  RoutinePicker(
                    routines: widget.planner.routines,
                    value: _e.routine,
                    onChanged: (v) => setState(() => _e = _e.copyWith(routine: () => v, routineAt: (widget.clock ?? DateTime.now)().millisecondsSinceEpoch)),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile.adaptive(
                    key: const ValueKey('study-in-calendar'),
                    contentPadding: EdgeInsets.zero,
                    title: Text('Put the sessions in a calendar'),
                    subtitle: _defaultCalendar == null && _e.target.isNone ? Text('No calendar is set up.') : null,
                    value: !_e.target.isNone,
                    onChanged: _defaultCalendar == null && _e.target.isNone
                        ? null
                        : (on) => setState(() => _e = _e.copyWith(target: on ? _defaultCalendar ?? const CalendarTarget.none() : const CalendarTarget.none())),
                  ),
                  if (!_e.target.isNone)
                    DropdownButtonFormField<CalendarTarget>(
                      key: const ValueKey('study-target'),
                      isExpanded: true,
                      initialValue: _e.target,
                      items: [for (final t in targets) if (!t.isNone) DropdownMenuItem(value: t, child: Text.verbatim(_targetLabel(t), overflow: TextOverflow.ellipsis))],
                      onChanged: (v) => setState(() => _e = _e.copyWith(target: v)),
                    ),
                  const SizedBox(height: 4),
                  Text(
                    'Each session is a to-do. The events of the calendars shown in the app count as busy times.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                    ],
                  ),
                ]),
              ),
            ),
      bottomNavigationBar: _loaded ? _bottomBar(context) : null,
    );
  }

  /// Always in reach: how long all of it is to study, and the way to the sessions.
  Widget _bottomBar(BuildContext context) {
    final minutes = _e.units.where((u) => u.included).fold<int>(0, (n, u) => n + u.learnMinutes);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_making)
            Row(children: [
              Expanded(child: LinearProgressIndicator(value: _madeDone)),
              IconButton(key: const ValueKey('study-make-stop-bar'), tooltip: tr('Stop'), icon: const Icon(Symbols.stop_circle), onPressed: () => _makeCancel?.cancel()),
            ]),
          Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, runSpacing: 4, children: [
            if (minutes > 0) Text.verbatim(tr('About {time}', {'time': _hours(minutes)}), key: const ValueKey('study-total')) else const SizedBox(),
            FilledButton.icon(
              key: const ValueKey('study-see'),
              onPressed: _ready && !_busy && !_reading ? _see : null,
              icon: _busy ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Symbols.event_note),
              label: Text('See the plan'),
            ),
          ]),
        ]),
      ),
    );
  }

  /// A note (or the parts written by hand, [noteId] ''): one card with its name, time, whether and how hard all of it is studied; a tap
  /// on the name shows its parts.
  Widget _noteBlock(String noteId) {
    final units = [for (final u in _e.units) if (u.noteId == noteId) u];
    final title = noteId.isEmpty ? tr('Your own parts') : _notes[noteId]?.shownTitle ?? tr('A note that is gone');
    final studied = [for (final u in units) if (u.included) u];
    final minutes = studied.fold<int>(0, (n, u) => n + u.learnMinutes);
    final levels = {for (final u in studied) u.difficulty};
    final open = _openNotes.contains(noteId);
    final theme = Theme.of(context);
    return Card(
      key: ValueKey('study-note-$noteId'),
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(4, 4, 4, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Checkbox(
              key: ValueKey('study-note-on-$noteId'),
              tristate: true,
              semanticLabel: tr('Study all of this note'),
              value: studied.length == units.length ? true : (studied.isEmpty ? false : null),
              onChanged: (_) => _setNoteIncluded(noteId, studied.length != units.length),
            ),
            Expanded(
              child: Semantics(
                button: true,
                expanded: open,
                child: InkWell(
                  key: ValueKey('study-note-open-$noteId'),
                  onTap: () => setState(() => open ? _openNotes.remove(noteId) : _openNotes.add(noteId)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Row(children: [
                      Expanded(child: Text.verbatim(title, style: theme.textTheme.titleSmall, maxLines: 2, overflow: TextOverflow.ellipsis)),
                      Icon(open ? Symbols.expand_less : Symbols.expand_more, size: 20),
                    ]),
                  ),
                ),
              ),
            ),
          ]),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 12),
            child: Wrap(spacing: 12, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              if (noteId.isNotEmpty)
                NoteTimeButton(key: ValueKey('study-note-time-$noteId'), units: units, fresh: () => _unitsOf(noteId), onTotal: (t) => _setTotal(noteId, t))
              else if (studied.isNotEmpty)
                Text.verbatim(_hours(minutes), style: theme.textTheme.bodySmall),
              if (studied.isNotEmpty)
                DropdownButton<Difficulty>(
                  key: ValueKey('study-note-diff-$noteId'),
                  value: levels.length == 1 ? levels.single : null,
                  hint: Text('Mixed'),
                  underline: const SizedBox(),
                  isDense: true,
                  items: _difficulties(),
                  onChanged: (d) {
                    if (d != null) _setNoteDifficulty(noteId, d);
                  },
                ),
            ]),
          ),
          if (_splitting == noteId)
            Row(children: [
              const SizedBox(width: 12),
              Expanded(child: LinearProgressIndicator(value: _splitDone)),
              IconButton(
                key: ValueKey('study-split-stop-$noteId'),
                tooltip: tr('Stop'),
                icon: const Icon(Symbols.stop_circle),
                onPressed: () => _splitCancel?.cancel(),
              ),
            ]),
          if (open) ...[
            for (final u in units)
              Row(key: ValueKey('study-unit-${u.id}'), crossAxisAlignment: CrossAxisAlignment.start, children: [
                Checkbox(
                  key: ValueKey('study-unit-on-${u.id}'),
                  value: u.included,
                  onChanged: (v) => _setUnit(u.id, included: v ?? true),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text.verbatim(u.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: u.included ? null : TextStyle(color: theme.disabledColor)),
                      Wrap(spacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
                        Text.verbatim(trCount(u.learnMinutes, '{n} min', '{n} min'), style: theme.textTheme.bodySmall),
                        DropdownButton<Difficulty>(
                          key: ValueKey('study-unit-diff-${u.id}'),
                          value: u.difficulty,
                          underline: const SizedBox(),
                          isDense: true,
                          items: _difficulties(),
                          onChanged: u.included ? (d) => _setUnit(u.id, difficulty: d) : null,
                        ),
                      ]),
                    ]),
                  ),
                ),
              ]),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Wrap(children: [
                if (_splitting != noteId && _canSplit(noteId))
                  IconButton(
                    key: ValueKey('study-split-$noteId'),
                    tooltip: tr('Cut the pages by their topics (with AI)'),
                    icon: const Icon(Symbols.auto_awesome),
                    onPressed: _splitting == null ? () => _split(noteId) : null,
                  ),
                if (_notes[noteId]?.locked == false)
                  IconButton(
                    key: ValueKey('study-reread-$noteId'),
                    tooltip: tr('Read the note again'),
                    icon: const Icon(Symbols.refresh),
                    onPressed: _splitting == noteId ? null : () => _reread(noteId),
                  ),
                IconButton(
                  key: ValueKey('study-drop-note-$noteId'),
                  tooltip: tr('Take this note out'),
                  icon: const Icon(Symbols.close),
                  onPressed: _splitting == noteId
                      ? null
                      : () => setState(() {
                            _openNotes.remove(noteId);
                            _e = _e.copyWith(units: [for (final u in _e.units) if (u.noteId != noteId) u]);
                          }),
                ),
              ]),
            ),
          ],
        ]),
      ),
    );
  }

  List<DropdownMenuItem<Difficulty>> _difficulties() => [
        DropdownMenuItem(value: Difficulty.easy, child: Text('Easy')),
        DropdownMenuItem(value: Difficulty.medium, child: Text('Medium')),
        DropdownMenuItem(value: Difficulty.hard, child: Text('Hard')),
      ];
}

/// A part of the setup that says in one line what is chosen, and shows the choices when tapped.
class _Fold extends StatelessWidget {
  final String name, title, summary;
  final bool open, problem;
  final VoidCallback onToggle;
  final List<Widget> children;

  const _Fold({required this.name, required this.title, required this.summary, required this.open, required this.onToggle, required this.children, this.problem = false});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Divider(height: 1),
      Semantics(
        button: true,
        expanded: open,
        child: InkWell(
          key: ValueKey('study-fold-$name'),
          onTap: onToggle,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(children: [
              if (problem) Padding(padding: const EdgeInsetsDirectional.only(end: 8), child: Icon(Symbols.error, size: 20, color: scheme.error)),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text.verbatim(title, style: theme.textTheme.titleSmall?.copyWith(color: scheme.primary)),
                  Text.verbatim(summary, key: ValueKey('study-fold-summary-$name'), maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(color: problem ? scheme.error : null)),
                ]),
              ),
              Icon(open ? Symbols.expand_less : Symbols.expand_more, size: 20),
            ]),
          ),
        ),
      ),
      if (open) Padding(padding: const EdgeInsets.only(bottom: 12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children)),
    ]);
  }
}

/// A plan as it would be, day by day among the events of the calendars: what is new, what changed, what is taken away, and what does not
/// fit. A session can be refused ("not at this time"); the plan is then made again around it. Approving it writes the sessions to the
/// calendar and the to-dos; until then nothing is changed. Pops with true once approved. Sessions can be added, changed and removed by
/// hand; leaving without approving asks first when that would throw changes away.
class StudyProposalPage extends StatefulWidget {
  final StudyPlanner planner;
  final StudyProposal proposal;

  /// The proposal holds changes made by hand that are not kept anywhere else: going back throws them away.
  final bool unsaved;
  final DateTime Function()? clock;

  const StudyProposalPage({super.key, required this.planner, required this.proposal, this.unsaved = false, this.clock});

  @override
  State<StudyProposalPage> createState() => _StudyProposalPageState();
}

class _StudyProposalPageState extends State<StudyProposalPage> {
  late StudyProposal _p = widget.proposal;
  bool _working = false, _edited = false;
  String _target = '';
  final _weeks = WeekState();
  bool _events = false;

  bool get _existing => widget.planner.plans.any((x) => x.id == _p.entry.id);

  @override
  void initState() {
    super.initState();
    _loadTarget();
  }

  Future<void> _loadTarget() async {
    final t = _p.entry.target;
    var name = '';
    if (t.make == CalendarPlace.phone) {
      name = tr('A new "Study" calendar on this device');
    } else if (t.make == CalendarPlace.server) {
      name = tr('A new "Study" calendar on the calendar server');
    } else if (t.key == null) {
      name = tr('No calendar: to-dos only');
    } else if (!widget.planner.writesCalendarOf(_p.entry)) {
      name = tr('The calendar on your other device');
    } else {
      try {
        name = (await widget.planner.calendar?.writable())?.where((c) => c.key == t.key).firstOrNull?.name ?? '';
      } catch (_) {}
      if (name.isEmpty) name = tr('Your calendar');
    }
    if (mounted) setState(() => _target = name);
  }

  DateTime get _now => (widget.clock ?? DateTime.now)();

  Future<void> _change(UnitEdit? edit) async {
    if (edit == null || !mounted) return;
    final entry = applyEdit(_p.entry, edit);
    if (identical(entry, _p.entry)) return;
    setState(() => _working = true);
    try {
      final next = await widget.planner.propose(entry);
      if (mounted) {
        setState(() {
          _p = next;
          _edited = true;
        });
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  /// The session of the draft that [x] is, or one like it that is not booked yet.
  BookedSession _booked(ProposedSession x) =>
      x.pinned ?? _p.entry.sessions.where((s) => s.key == x.session.key).firstOrNull ?? BookedSession(x.session, x.title);

  Future<void> _refuse(ProposedSession x) => _change(x.pinned != null
      ? UnitEdit.drop(NoteRepository.newId(), _now.millisecondsSinceEpoch, x.pinned!)
      : UnitEdit.block(NoteRepository.newId(), _now.millisecondsSinceEpoch, (start: x.session.start, end: x.session.end)));

  Future<void> _editSession([ProposedSession? x]) async {
    final taken = {
      for (final o in _p.sessions) if (!identical(o, x)) o.session.key,
      for (final s in _p.entry.sessions) if (!canChangeSession(s, _now)) s.key,
    };
    await _change(await editStudySessionByHand(context, _p.entry, was: x == null ? null : _booked(x), taken: taken, clock: widget.clock));
  }

  Future<void> _leave() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text('Discard your changes?'),
        content: Text('Nothing is written before you approve the plan. Going back now throws your changes away.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Keep editing')),
          FilledButton(key: const ValueKey('study-discard'), onPressed: () => Navigator.pop(context, true), child: Text('Discard')),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.pop(context, false);
  }

  Future<void> _approve() async {
    setState(() => _working = true);
    try {
      await widget.planner.approve(_p);
      if (!mounted) return;
      final problem = widget.planner.problem;
      if (problem != null) {
        await showDialog<void>(
          context: context,
          builder: (context) => PlatformAlertDialog(
            title: Text('Not everything could go in the calendar'),
            content: Text.verbatim('${tr('The to-dos are made. Making the plan again later tries the calendar again.')}\n\n$problem'),
            actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text('OK'))],
          ),
        );
      }
      if (mounted) Navigator.pop(context, true);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = MaterialLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final s = _p.schedule;
    final e = _p.entry;
    final sessionMinutes = _p.sessions.fold<int>(0, (n, x) => n + x.session.minutes);
    final days = <DateTime>{
      for (final x in _p.sessions) _day(x.session.start),
      for (final x in _p.removed) _day(x.session.start), // (only sessions still to come are ever taken away)
    };
    // (the events of the calendars are those of the days that have sessions, shown when asked for)
    final events = [for (final ev in _p.events) if (days.contains(_day(ev.start))) ev];
    final unitNames = [for (final id in s.unitsLeftOver) e.unit(id)?.title ?? ''].where((t) => t.isNotEmpty).toList();
    // (a part renamed or marked as done may leave every session as it is, and still has to be kept)
    final stored = widget.planner.plans.where((x) => x.id == e.id).firstOrNull;
    final partsChanged = stored != null && !listEquals([for (final x in stored.edits) x.key], [for (final x in e.edits) x.key]);
    // (another day of the exam is a change to keep, also when the sessions stay as they are)
    final examMoved = stored != null && stored.exam != e.exam;
    final canApprove = !_existing || _p.hasChanges || partsChanged || examMoved || e.target.make != null;
    return PopScope(
      canPop: !widget.unsaved && !_edited,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: Scaffold(
      appBar: AppBar(title: Text.verbatim(tr('The plan for {name}', {'name': e.name}))),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(key: const ValueKey('study-proposal-list'), padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
            Text.verbatim(
              trCount(_p.sessions.length, '{n} session, {time} in all, until {day}', '{n} sessions, {time} in all, until {day}')
                  .replaceAll('{time}', _hours(sessionMinutes))
                  .replaceAll('{day}', l.formatMediumDate(e.exam)),
              key: const ValueKey('study-summary'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (s.learnLeftOver > 0)
              _note(
                  'study-short',
                  tr('About {time} of learning does not fit before the exam ({parts}). More time a day, fewer days off or fewer parts would help.',
                      {'time': _hours(s.learnLeftOver), 'parts': unitNames.join(', ')}),
                  scheme.errorContainer,
                  scheme.onErrorContainer),
            if (s.learnLeftOver == 0 && s.reviewLeftOver > 0)
              _note('study-no-review', tr('There is not enough time to go over everything a second time ({time} short).', {'time': _hours(s.reviewLeftOver)}), scheme.tertiaryContainer,
                  scheme.onTertiaryContainer),
            if (!widget.planner.writesCalendarOf(e))
              _note('study-elsewhere', tr('The calendar of this plan is on another device: the sessions are put in it there, the next time the app is open on it.'),
                  scheme.surfaceContainerHighest, scheme.onSurface),
            if (_p.calendarUnread)
              _note('study-unread', tr('The calendars could not be read, so their events were not taken into account.'), scheme.tertiaryContainer, scheme.onTertiaryContainer),
            if (_existing && !_p.hasChanges && !partsChanged && !examMoved) _note('study-unchanged', tr('Nothing changes.'), scheme.surfaceContainerHighest, scheme.onSurface),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsets.only(top: 10),
                child: OutlinedButton.icon(key: const ValueKey('study-add-session'), onPressed: _working ? null : () => _editSession(), icon: const Icon(Symbols.add), label: Text('Add a session')),
              ),
            ),
            if (events.isNotEmpty)
              SwitchListTile.adaptive(
                key: const ValueKey('study-show-events'),
                contentPadding: EdgeInsets.zero,
                value: _events,
                title: Text('Show calendar events'),
                onChanged: (v) => setState(() => _events = v),
              ),
            WeekSessions(state: _weeks, now: _now, entries: [
              for (final x in _p.sessions) _sessionEntry(context, x),
              for (final x in _p.removed) _removedEntry(context, x),
              if (_events)
                for (final (i, ev) in events.indexed) _eventEntry(context, i, ev),
            ]),
            BlockedTimes(plan: e, now: _now, onChange: _working ? null : _change),
          ]),
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          // (with large text the button goes on a line of its own)
          child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, runSpacing: 4, children: [
            Text.verbatim(_target, key: const ValueKey('study-target-label'), maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
            FilledButton(
              key: const ValueKey('study-approve'),
              onPressed: _working ? null : (canApprove ? _approve : () => Navigator.pop(context, false)),
              child: _working
                  ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text.verbatim(!canApprove ? tr('Close') : (_existing ? tr('Apply the changes') : (e.target.isNone ? tr('Add to my to-dos') : tr('Add to the calendar')))),
            ),
          ]),
        ),
      ),
      ),
    );
  }

  Widget _note(String key, String text, Color background, Color foreground) => Container(
        key: ValueKey(key),
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(8)),
        child: Text.verbatim(text, style: TextStyle(color: foreground)),
      );

  WeekEntry _eventEntry(BuildContext context, int i, DayEvent ev) {
    final theme = Theme.of(context);
    final when = '${MaterialLocalizations.of(context).formatMediumDate(ev.start)} · ${_time(context, ev.start)}-${_time(context, ev.end ?? ev.start)}';
    return WeekEntry(
      id: 'event-$i-${ev.start.toIso8601String()}',
      start: ev.start,
      build: (_, _) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Wrap(spacing: 8, children: [
          Text.verbatim(when, style: theme.textTheme.bodySmall),
          Text.verbatim(ev.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(color: theme.disabledColor)),
        ]),
      ),
    );
  }

  WeekEntry _removedEntry(BuildContext context, BookedSession x) {
    final theme = Theme.of(context);
    final when = '${MaterialLocalizations.of(context).formatMediumDate(x.session.start)} · ${_time(context, x.session.start)}-${_time(context, x.session.end)}';
    return WeekEntry(
      id: 'removed-${x.key}',
      start: x.session.start,
      changed: true,
      build: (_, _) => Padding(
        key: ValueKey('study-removed-${x.key}'),
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text.verbatim(when, style: theme.textTheme.bodySmall),
          Text.verbatim('${tr('Taken away')}: ${x.title}',
              maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyMedium?.copyWith(decoration: TextDecoration.lineThrough, color: theme.disabledColor)),
        ]),
      ),
    );
  }

  WeekEntry _sessionEntry(BuildContext context, ProposedSession x) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final e = _p.entry;
    final badge = switch (x.change) {
      SessionChange.added => _existing ? tr('New') : null,
      SessionChange.changed => tr('Changed'),
      SessionChange.same => null,
    };
    return WeekEntry(
      id: x.session.key,
      start: x.session.start,
      minutes: x.session.minutes,
      changed: badge != null,
      build: (open, toggle) => Card(
        key: ValueKey('study-session-${x.session.key}'),
        margin: const EdgeInsets.symmetric(vertical: 3),
        color: scheme.primaryContainer,
        clipBehavior: Clip.antiAlias,
        child: SessionLine(
          start: x.session.start,
          minutes: x.session.minutes,
          items: [for (final i in x.session.items) itemText(i, i.unitId == null ? null : e.unit(i.unitId!))],
          lead: switch (leadItemOf(x.session)) {
            final i? => itemText(i, i.unitId == null ? null : e.unit(i.unitId!)),
            null => null,
          },
          open: open,
          onTap: toggle,
          color: scheme.onPrimaryContainer,
          marks: [
            if (badge != null) SessionBadge(badge),
            if (x.pinned != null) Text('Set by you', key: ValueKey('study-pinned-${x.session.key}'), style: theme.textTheme.labelSmall?.copyWith(color: scheme.onPrimaryContainer)),
          ],
          // (a session that began is not changed any more)
          actions: [
            if (x.session.start.isAfter(_now)) ...[
              IconButton(
                key: ValueKey('study-change-${x.session.key}'),
                tooltip: tr('Change the session'),
                icon: Icon(Symbols.edit, color: scheme.onPrimaryContainer),
                onPressed: _working ? null : () => _editSession(x),
              ),
              IconButton(
                key: ValueKey('study-refuse-${x.session.key}'),
                tooltip: x.pinned == null ? tr('Not at this time') : tr('Remove'),
                icon: Icon(Symbols.close, color: scheme.onPrimaryContainer),
                onPressed: _working ? null : () => _refuse(x),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
