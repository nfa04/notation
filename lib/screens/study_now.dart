import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../data/card_repository.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../app/app_services.dart';
import '../features/feature.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../navigation/navigation_requests.dart';
import '../review/session_flow.dart';
import '../review/study_edits.dart';
import '../review/study_generate.dart';
import '../review/study_material.dart';
import '../review/study_planner.dart';
import '../review/study_practice.dart';
import 'guided_session.dart';
import 'guided_questions.dart';
import 'guided_steps.dart';
import '../widgets/note_picker_dialog.dart';
import 'routine_editor.dart';
import 'study_plan_screen.dart';
import 'study_session_screen.dart';
import 'study_unit_editor.dart';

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
  final _dueCounts = <String, int>{};
  final _off = <String>{};

  /// The minutes a note was given in all (none: as estimated).
  final _totals = <String, int>{};
  String? _routine;
  double _minutesPerPage = minutesPerPdfPage;
  bool _skipNonImportant = true;
  int _paceLoad = 0;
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
    final savedPace = double.tryParse(await widget.repository.settings.get('study_minutes_per_page') ?? '');
    if (savedPace != null) _minutesPerPage = savedPace.clamp(0.5, 6.0);
    final all = await widget.repository.listNotes();
    final notes = {for (final n in all) if (!n.locked && (widget.inScope?.call(n.id) ?? true)) n.id: n};
    final first = [for (final id in widget.noteIds) if (notes.containsKey(id)) id];
    for (final id in first) {
      final units = await _unitsOf(id);
      _units[id] = units;
      await _loadDue(id, units);
    }
    if (!mounted) return;
    setState(() {
      _notes = notes;
      _chosen.addAll(first);
      _loading = false;
    });
  }

  Future<List<StudyUnit>> _unitsOf(String id) async => _timed(id, [
        for (final u in await widget.planner.unitsOf(id, perPage: _minutesPerPage, skipNonImportant: _skipNonImportant))
          if (!u.manual && u.included) u,
      ]);

  /// [units] with the time the note [id] was given shared over the ticked ones.
  List<StudyUnit> _timed(String id, List<StudyUnit> units) {
    final total = _totals[id];
    if (total == null) return units;
    final timed = {for (final u in withTotalTime([for (final u in units) if (!_off.contains(u.id)) u], total)) u.id: u};
    return [for (final u in units) timed[u.id] ?? u];
  }

  Future<void> _loadDue(String id, List<StudyUnit> units) async {
    final cards = widget.cards;
    if (cards == null) return;
    final allCards = await cards.all(source: id, suspended: false);
    final dueCards = await cards.dueIds([for (final c in allCards) c.id], now: _now());
    for (final u in units) {
      _dueCounts[u.id] = dueCards.where((c) => inUnit(u, c.source, c.card.page)).length;
    }
  }

  Future<void> _setPace(double value) async {
    final next = value.clamp(0.5, 6.0);
    if ((next - _minutesPerPage).abs() < 1e-6) return;
    final prev = _minutesPerPage;
    final load = ++_paceLoad;
    setState(() {
      _minutesPerPage = next;
      for (final id in _chosen) {
        final list = _units[id];
        if (list != null) {
          _units[id] = rescalePageUnits(list, fromPerPage: prev, toPerPage: next);
        }
      }
    });
    await widget.repository.settings.set('study_minutes_per_page', next.toStringAsFixed(1));
    final reloaded = <String, List<StudyUnit>>{};
    for (final id in _chosen) {
      reloaded[id] = await _unitsOf(id);
    }
    if (!mounted || load != _paceLoad) return;
    setState(() {
      for (final e in reloaded.entries) {
        if (_chosen.contains(e.key)) _units[e.key] = e.value;
      }
    });
  }

  Future<void> _setSkipNonImportant(bool value) async {
    final load = ++_paceLoad;
    setState(() => _skipNonImportant = value);
    final reloaded = <String, List<StudyUnit>>{};
    for (final id in _chosen) {
      reloaded[id] = await _unitsOf(id);
    }
    if (!mounted || load != _paceLoad) return;
    setState(() {
      for (final e in reloaded.entries) {
        if (_chosen.contains(e.key)) _units[e.key] = e.value;
      }
    });
  }

  UnitMaterial? _materialOf(String unitId) {
    final u = _units.values.expand((l) => l).where((x) => x.id == unitId).firstOrNull;
    return u == null ? null : widget.planner.sharedMaterialOf(u);
  }

  Future<void> _add() async {
    final choices = [for (final n in _notes.values) if (!_chosen.contains(n.id)) n];
    final id = await showDialog<String>(context: context, builder: (_) => NotePickerDialog(notes: choices, title: tr('A note to study')));
    if (id == null || !_notes.containsKey(id)) return;
    final units = await _unitsOf(id);
    await _loadDue(id, units);
    if (!mounted) return;
    setState(() {
      _units[id] = units;
      _chosen.add(id);
    });
  }

  Future<void> _bundleIntoPlan(BuildContext context, List<StudyUnit> units) async {
    final firstTitle = _chosen.isNotEmpty ? (_notes[_chosen.first]?.shownTitle ?? '') : '';
    final name = _chosen.length == 1
        ? firstTitle
        : _chosen.isNotEmpty
            ? tr('{name} +{n}', {'name': firstTitle, 'n': _chosen.length - 1})
            : tr('Study plan');
    final draft = widget.planner.draft(name: name, exam: _now().add(const Duration(days: 14))).copyWith(
          units: units,
          cardSources: () => {..._chosen},
          minutesPerPage: _minutesPerPage,
          skipNonImportant: _skipNonImportant,
        );
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => StudyPlanSetup(
          planner: widget.planner,
          repository: widget.repository,
          entry: draft,
          isNew: true,
          clock: widget.clock,
        ),
      ),
    );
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
            routine: _routine,
            parts: parts,
            cards: widget.cards,
            cardSources: {..._chosen},
            material: _materialOf,
            quizKey: (unit, from, to) => quizKeyOf(studyNowKey, unit.id, from, to),
            onOpenNote: widget.onOpenNoteAt,
            onWalkThrough: widget.onOpenNoteAt != null && (AppScope.maybeOf(context)?.features?.on(Feature.coach) ?? false)
                ? (noteId, range, {focusTopic}) {
                    AppScope.of(context).navigation.go(AtCoach(noteId, range: range, focusTopic: focusTopic));
                    Navigator.popUntil(context, (r) => r.isFirst);
                    widget.onOpenNoteAt!(noteId, range?.$1);
                  }
                : null,
            onEditRoutines: () => openRoutines(sessionContext, widget.planner.routines),
            onFinish: () {
              if (finished) return;
              finished = true;
              final selectedUnits = [for (final p in parts) p.unit];
              Navigator.of(sessionContext).pushReplacement(MaterialPageRoute<void>(
                  builder: (doneContext) => StudyNowDone(
                        minutes: (run.elapsed(_now()).inSeconds / 60).ceil(),
                        parts: [for (final p in parts) p.unit.title],
                        steps: run.gone.length,
                        onBundle: selectedUnits.isEmpty ? null : () => _bundleIntoPlan(doneContext, selectedUnits),
                      )));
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
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          key: const ValueKey('study-now-add'),
                          onPressed: _notes.length > _chosen.length ? _add : null,
                          icon: const Icon(Symbols.add),
                          label: Text(_chosen.isEmpty ? 'Choose a note' : 'Add a note'),
                        ),
                        if (_chosen.isNotEmpty)
                          OutlinedButton.icon(
                            key: const ValueKey('study-now-bundle'),
                            onPressed: () => _bundleIntoPlan(context, [for (final p in parts) p.unit]),
                            icon: const Icon(Symbols.event_note),
                            label: Text('Bundle into exam plan'),
                          ),
                      ],
                    ),
                    if (_units.values.expand((l) => l).any((u) => u.hasPages)) ...[
                      const SizedBox(height: 16),
                      _paceSection(context),
                    ],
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

  Widget _paceSection(BuildContext context) {
    final paceLabel = _minutesPerPage.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
    return Column(
      key: const ValueKey('study-now-pace'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.verbatim(tr('Pace: {n} min / slide', {'n': paceLabel}), style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final pace in StudyPace.values)
              ChoiceChip(
                key: ValueKey('study-now-pace-${pace.minutesPerPage.toStringAsFixed(0)}'),
                label: Text(switch (pace) {
                  StudyPace.skim => 'Skim',
                  StudyPace.lecture => 'Lecture',
                  StudyPace.deep => 'Deep',
                }),
                selected: (_minutesPerPage - pace.minutesPerPage).abs() < 0.01,
                onSelected: (_) => _setPace(pace.minutesPerPage),
              ),
          ],
        ),
        Slider.adaptive(
          key: const ValueKey('study-now-pace-slider'),
          min: 0.5,
          max: 6.0,
          divisions: 11,
          value: _minutesPerPage.clamp(0.5, 6.0),
          onChanged: _setPace,
        ),
        SwitchListTile.adaptive(
          key: const ValueKey('study-now-skip-non-important'),
          contentPadding: EdgeInsets.zero,
          value: _skipNonImportant,
          title: Text('Skip intro, outline and reference slides'),
          onChanged: _setSkipNonImportant,
        ),
      ],
    );
  }

  String _unitSubtitle(StudyUnit u) {
    final parts = <String>[trCount(u.minutes, '{n} minute', '{n} minutes')];
    final recall = widget.planner.masteryIndex.forUnit(u, _now()).recall;
    if (recall != null) parts.add(tr('recall {n} %', {'n': (recall * 100).round()}));
    final due = _dueCounts[u.id] ?? 0;
    if (due > 0) parts.add(trCount(due, '{n} card due', '{n} cards due'));
    return parts.join(' · ');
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
                    AppScope.of(context).navigation.go(AtCoach(n.id));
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
                  _totals.remove(n.id);
                }),
              ),
            ]),
            NoteTimeButton(
              key: ValueKey('study-now-time-${n.id}'),
              units: [for (final u in units) u.copyWith(included: !_off.contains(u.id))],
              fresh: () => widget.planner.unitsOf(n.id, perPage: _minutesPerPage, skipNonImportant: _skipNonImportant),
              onTotal: (total) {
                if (!mounted || !_chosen.contains(n.id)) return;
                setState(() {
                  _totals[n.id] = total;
                  _units[n.id] = _timed(n.id, _units[n.id] ?? const []);
                });
              },
            ),
            if (units.isEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('Nothing to study was found in that note.')),
            for (final u in units)
              CheckboxListTile(
                key: ValueKey('study-now-unit-${u.id}'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: !_off.contains(u.id),
                onChanged: (v) => setState(() {
                  v == true ? _off.remove(u.id) : _off.add(u.id);
                  // (a time given for the note goes with the parts that are ticked: leaving one out takes its time with it)
                  if (_totals.containsKey(n.id)) _totals[n.id] = units.where((x) => !_off.contains(x.id)).fold<int>(0, (s, x) => s + x.minutes);
                }),
                title: Text.verbatim(u.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text.verbatim(_unitSubtitle(u)),
              ),
          ]),
        ),
      );
}

/// The end of a session without a plan: how long it took and what was gone through. Nothing of it is kept.
class StudyNowDone extends StatelessWidget {
  final int minutes, steps;
  final List<String> parts;
  final VoidCallback? onBundle;

  const StudyNowDone({super.key, required this.minutes, required this.parts, required this.steps, this.onBundle});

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
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                FilledButton(key: const ValueKey('study-now-done-close'), onPressed: () {
                  // (this page took the place of the session, which was opened from the set-up: both go)
                  final navigator = Navigator.of(context);
                  navigator.pop();
                  navigator.pop();
                }, child: Text('Done')),
                if (onBundle != null)
                  OutlinedButton.icon(
                    key: const ValueKey('study-now-done-bundle'),
                    onPressed: onBundle,
                    icon: const Icon(Symbols.event_note),
                    label: Text('Bundle into exam plan'),
                  ),
              ],
            ),
          ],
        ),
      );
}
