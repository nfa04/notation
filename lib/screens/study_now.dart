import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../data/card_repository.dart';
import '../data/note_data.dart';
import '../data/note_repository.dart';
import '../app_services.dart';
import '../features/feature.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/session_flow.dart';
import '../review/study_material.dart';
import '../review/study_planner.dart';
import '../review/study_practice.dart';
import 'guided_session.dart';
import 'guided_questions.dart';
import 'guided_steps.dart';
import 'note_picker_dialog.dart';
import 'routine_editor.dart';
import 'study_session_screen.dart';

/// What builds the warm-up and the quiz of a "Study now" session: the one place to change when it gets other builders than the plan's
/// sessions have (it is the same as [StudySessionScreen]'s).
GuidedSteps studyNowSteps(StudyPlanner planner) => switch (switch (planner.facts) { final StudyQuestions f => f.questions, _ => null }) { final q? => questionSteps(q), null => const GuidedSteps() };

/// What a "Study now" session's quizzes are kept for (there is no plan: they are all kept under this one, by part).
const studyNowKey = 'now';

/// Opens "Study now": a note (or several, those of a course) is studied step by step without a plan, an exam or a calendar. [noteIds] are
/// the notes taken at first, [inScope] says which notes may be added (null: any note that is not locked).
Future<void> openStudyNow(BuildContext context,
        {required StudyPlanner planner,
        required NoteRepository repository,
        CardRepository? cards,
        OpenNoteAt? onOpenNoteAt,
        List<String> noteIds = const [],
        bool Function(String noteId)? inScope,
        DateTime Function()? clock}) =>
    Navigator.push(
      context,
      MaterialPageRoute<void>(
          builder: (_) => StudyNowScreen(planner: planner, repository: repository, cards: cards, onOpenNoteAt: onOpenNoteAt, noteIds: noteIds, inScope: inScope, clock: clock)),
    );

/// The set-up of a session without a plan: the notes, which of their parts to go through (and about how long that takes), and the routine.
class StudyNowScreen extends StatefulWidget {
  final StudyPlanner planner;
  final NoteRepository repository;
  final CardRepository? cards;
  final OpenNoteAt? onOpenNoteAt;
  final List<String> noteIds;
  final bool Function(String noteId)? inScope;
  final DateTime Function()? clock;

  const StudyNowScreen({super.key, required this.planner, required this.repository, this.cards, this.onOpenNoteAt, this.noteIds = const [], this.inScope, this.clock});

  @override
  State<StudyNowScreen> createState() => _StudyNowScreenState();
}

class _StudyNowScreenState extends State<StudyNowScreen> {
  /// The notes that may be studied (not locked, in scope), and the ones taken.
  Map<String, NoteSummary> _notes = const {};
  final _chosen = <String>[];
  final _units = <String, List<StudyUnit>>{};
  final _off = <String>{};
  String? _routine;
  bool _loading = true, _starting = false;
  late final _steps = studyNowSteps(widget.planner);

  DateTime _now() => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _steps.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final all = await widget.repository.listNotes();
    final notes = {for (final n in all) if (!n.locked && (widget.inScope?.call(n.id) ?? true)) n.id: n};
    final first = [for (final id in widget.noteIds) if (notes.containsKey(id)) id];
    for (final id in first) {
      _units[id] = await _unitsOf(id);
    }
    if (!mounted) return;
    setState(() {
      _notes = notes;
      _chosen.addAll(first);
      _loading = false;
    });
  }

  Future<List<StudyUnit>> _unitsOf(String id) async => [for (final u in await widget.planner.unitsOf(id)) if (!u.manual && u.included) u];

  Future<void> _add() async {
    final choices = [for (final n in _notes.values) if (!_chosen.contains(n.id)) n];
    final id = await showDialog<String>(context: context, builder: (_) => NotePickerDialog(notes: choices, title: tr('A note to study')));
    if (id == null || !_notes.containsKey(id)) return;
    final units = await _unitsOf(id);
    if (!mounted) return;
    setState(() {
      _units[id] = units;
      _chosen.add(id);
    });
  }

  List<GuidedPart> get _parts => [for (final id in _chosen) for (final u in _units[id] ?? const <StudyUnit>[]) if (!_off.contains(u.id)) GuidedPart(u)];

  Future<void> _start() async {
    if (_starting) return;
    _starting = true;
    try {
      final parts = _parts;
      final run = MemoryGuidedRun(clock: widget.clock);
      var finished = false;
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (sessionContext) => GuidedSession(
            title: tr('Study now'),
            run: run,
            planner: widget.planner,
            parts: parts,
            cards: widget.cards,
            cardSources: {..._chosen},
            material: (_) => null,
            quizKey: (unit, from, to) => quizKeyOf(studyNowKey, unit.id, from, to),
            onOpenNote: widget.onOpenNoteAt,
            onEditRoutines: () => openRoutines(sessionContext, widget.planner.routines),
            onFinish: () {
              if (finished) return;
              finished = true;
              Navigator.of(sessionContext).pushReplacement(MaterialPageRoute<void>(
                  builder: (_) => StudyNowDone(minutes: (run.elapsed(_now()).inSeconds / 60).ceil(), parts: [for (final p in parts) p.unit.title], steps: run.gone.length)));
            },
            steps: _steps,
            clock: widget.clock,
          ),
        ),
      );
    } finally {
      _starting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final parts = _parts;
    final minutes = parts.fold<int>(0, (n, p) => n + p.unit.minutes);
    return Scaffold(
      appBar: AppBar(title: Text('Study now')),
      body: _loading
          ? const Center(child: CircularProgressIndicator.adaptive())
          : Column(children: [
              Expanded(
                child: ListView(
                  key: const ValueKey('study-now-list'),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  children: [
                    Text('Go through a note step by step, without a plan or an exam date. Nothing is put in the calendar; the flashcards and quiz answers count towards what you know as always.',
                        style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
                    const SizedBox(height: 12),
                    for (final id in _chosen) _note(context, _notes[id]!, _units[id] ?? const []),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: OutlinedButton.icon(
                        key: const ValueKey('study-now-add'),
                        onPressed: _notes.length > _chosen.length ? _add : null,
                        icon: const Icon(Symbols.add),
                        label: Text(_chosen.isEmpty ? 'Choose a note' : 'Add a note'),
                      ),
                    ),
                    const SizedBox(height: 16),
                    RoutinePicker(routines: widget.planner.routines, value: _routine, onChanged: (v) => setState(() => _routine = v)),
                  ],
                ),
              ),
              // (the start is always in reach, however many parts there are)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, runSpacing: 4, children: [
                    if (parts.isNotEmpty) Text.verbatim(tr('About {time}', {'time': trCount(minutes, '{n} minute', '{n} minutes')}), key: const ValueKey('study-now-minutes')),
                    FilledButton.icon(key: const ValueKey('study-now-start'), onPressed: parts.isEmpty ? null : _start, icon: const Icon(Symbols.play_arrow), label: Text('Start the session')),
                  ]),
                ),
              ),
            ]),
    );
  }

  Widget _note(BuildContext context, NoteSummary n, List<StudyUnit> units) => Card(
        key: ValueKey('study-now-note-${n.id}'),
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 4, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text.verbatim(n.shownTitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleSmall)),
              if (widget.onOpenNoteAt != null && (AppScope.maybeOf(context)?.features?.on(Feature.coach) ?? false))
                IconButton(
                  key: ValueKey('study-now-coach-${n.id}'),
                  tooltip: tr('Coach me through it'),
                  icon: const Icon(Symbols.co_present),
                  onPressed: () {
                    AppScope.of(context).navigation.requestCoach(n.id);
                    Navigator.popUntil(context, (r) => r.isFirst);
                    widget.onOpenNoteAt!(n.id, null);
                  },
                ),
              IconButton(
                key: ValueKey('study-now-remove-${n.id}'),
                tooltip: tr('Remove'),
                icon: const Icon(Symbols.close),
                onPressed: () => setState(() {
                  _chosen.remove(n.id);
                  _units.remove(n.id);
                }),
              ),
            ]),
            if (units.isEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('Nothing to study was found in that note.')),
            for (final u in units)
              CheckboxListTile(
                key: ValueKey('study-now-unit-${u.id}'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: !_off.contains(u.id),
                onChanged: (v) => setState(() => v == true ? _off.remove(u.id) : _off.add(u.id)),
                title: Text.verbatim(u.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text.verbatim(trCount(u.minutes, '{n} minute', '{n} minutes')),
              ),
          ]),
        ),
      );
}

/// The end of a session without a plan: how long it took and what was gone through. Nothing of it is kept.
class StudyNowDone extends StatelessWidget {
  final int minutes, steps;
  final List<String> parts;

  const StudyNowDone({super.key, required this.minutes, required this.parts, required this.steps});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('Study now')),
        body: ListView(
          key: const ValueKey('study-now-done'),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            Text.verbatim(tr('Well done: {time} of studying.', {'time': trCount(minutes, '{n} minute', '{n} minutes')}), key: const ValueKey('study-now-done-minutes'), style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text.verbatim(trCount(steps, '{n} step gone through', '{n} steps gone through'), key: const ValueKey('study-now-done-steps')),
            const SizedBox(height: 16),
            Text('What you went through', style: Theme.of(context).textTheme.titleSmall),
            for (final p in parts) Padding(padding: const EdgeInsets.only(top: 4), child: Text.verbatim('• $p')),
            const SizedBox(height: 24),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton(key: const ValueKey('study-now-done-close'), onPressed: () {
                // (this page took the place of the session, which was opened from the set-up: both go)
                final navigator = Navigator.of(context);
                navigator.pop();
                navigator.pop();
              }, child: Text('Done')),
            ),
          ],
        ),
      );
}
