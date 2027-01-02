import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart' hide Text;

import '../app/app_services.dart';
import '../coach/coach_state.dart';
import '../data/learning_repository.dart';
import '../review/focus.dart';
import 'focus_widgets.dart';

import '../data/card_repository.dart';
import 'package:notation_content/data/note_file.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/routine.dart';
import '../review/session_flow.dart';
import '../review/study_material.dart';
import '../review/study_generate.dart';
import '../review/study_planner.dart';
import '../review/study_practice.dart';
import '../review/study_schedule.dart';
import 'guided_steps.dart';
import 'markdown_editor_page.dart';
import 'note_pages.dart';
import 'review_view.dart';
import 'slide_pager.dart';
import 'study_session_screen.dart';
import 'oral_exam_screen.dart';

/// The clock of a guided session and where it is. A planned session is kept by the planner ([PlannedGuidedRun]), one without a plan only
/// as long as it is open ([MemoryGuidedRun]). It notifies when anything the screen shows changes.
abstract class GuidedRun implements Listenable {
  /// The slide in view of each slides step (its [Slide.id]), for as long as the app runs; not kept beyond that.
  Map<String, String> get slides;

  /// The parts (`<step>/<part>`) the coach went through to their end, for as long as the app runs.
  Set<String> get walked;

  /// The clock was started; [paused]; another session is running (starting this one stops it).
  bool get started;
  bool get paused;
  bool get other;
  Duration elapsed(DateTime now);
  Future<void> start();
  Future<void> pause(bool pause);

  /// The step in front, those gone through, and the routine switched to (null: none).
  String? get step;
  Set<String> get gone;
  String? get routine;

  /// Keeps the place; a run that was not started keeps nothing.
  Future<void> keep({String? step, Set<String>? gone, String? routine});
}

class PlannedGuidedRun implements GuidedRun {
  final StudyPlanner planner;
  final String planId, key;

  PlannedGuidedRun(this.planner, this.planId, this.key);

  // (the screen of the session goes away when the note is opened in the editor)
  static final _slides = <String, Map<String, String>>{};

  @override
  Map<String, String> get slides => _slides.putIfAbsent('$planId/$key', () => {});

  static final _walked = <String, Set<String>>{};
  @override
  Set<String> get walked => _walked.putIfAbsent('$planId/$key', () => {});

  RunningSession? get _mine {
    final r = planner.running;
    return r != null && r.planId == planId && r.key == key ? r : null;
  }

  @override
  void addListener(VoidCallback listener) => planner.addListener(listener);
  @override
  void removeListener(VoidCallback listener) => planner.removeListener(listener);
  @override
  bool get started => _mine != null;
  @override
  bool get paused => _mine?.paused ?? false;
  @override
  bool get other => planner.running != null && _mine == null;
  @override
  Duration elapsed(DateTime now) => _mine?.elapsed(now) ?? Duration.zero;
  @override
  Future<void> start() => planner.begin(planId, key);
  @override
  Future<void> pause(bool pause) => planner.pause(pause);
  @override
  String? get step => _mine?.step;
  @override
  Set<String> get gone => _mine?.gone ?? const {};
  @override
  String? get routine => _mine?.routine;
  @override
  Future<void> keep({String? step, Set<String>? gone, String? routine}) async {
    if (_mine != null) await planner.keepPlace(step: step, gone: gone, routine: routine);
  }
}

class MemoryGuidedRun extends ChangeNotifier implements GuidedRun {
  final DateTime Function() now;
  DateTime? _from, _pausedAt;
  Duration _pauses = Duration.zero;
  @override
  String? step;
  @override
  Set<String> gone = const {};
  @override
  String? routine;

  MemoryGuidedRun({DateTime Function()? clock}) : now = clock ?? DateTime.now;

  @override
  final slides = <String, String>{};
  @override
  final walked = <String>{};

  @override
  bool get started => _from != null;
  @override
  bool get paused => _pausedAt != null;
  @override
  bool get other => false;
  @override
  Duration elapsed(DateTime now) => _from == null ? Duration.zero : (_pausedAt ?? now).difference(_from!) - _pauses;
  @override
  Future<void> start() async {
    _from ??= now();
    notifyListeners();
  }

  @override
  Future<void> pause(bool pause) async {
    if (!started || paused == pause) return;
    if (!pause) _pauses += now().difference(_pausedAt!);
    _pausedAt = pause ? now() : null;
    notifyListeners();
  }

  @override
  Future<void> keep({String? step, Set<String>? gone, String? routine}) async {
    this.step = step ?? this.step;
    this.gone = gone ?? this.gone;
    this.routine = routine ?? this.routine;
  }
}

/// Chooses the routine of a plan ([value]: null, the default one).
class RoutinePicker extends StatefulWidget {
  final RoutineRepository routines;
  final String? value;
  final ValueChanged<String?> onChanged;

  const RoutinePicker({super.key, required this.routines, required this.value, required this.onChanged});

  @override
  State<RoutinePicker> createState() => _RoutinePickerState();
}

class _RoutinePickerState extends State<RoutinePicker> {
  List<Routine> _routines = const [];
  String _default = Routine.guided;
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = widget.routines.changes.listen((_) => _load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final all = await widget.routines.all(), id = await widget.routines.defaultId();
    if (mounted) {
      setState(() {
        _routines = all;
        _default = id;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_routines.isEmpty) return const SizedBox(height: 56);
    final name = (_routines.where((r) => r.id == _default).firstOrNull ?? _routines.first).title;
    final value = _routines.any((r) => r.id == widget.value) ? widget.value! : '';
    return KeyedSubtree(
      key: ValueKey('routine-$value-${_routines.length}'),
      child: DropdownButtonFormField<String>(
        key: const ValueKey('study-routine'),
        isExpanded: true,
        initialValue: value,
        decoration: InputDecoration(labelText: tr('Routine of the sessions')),
        items: [
          DropdownMenuItem(value: '', child: Text.verbatim(tr('Default ({name})', {'name': name}), overflow: TextOverflow.ellipsis)),
          for (final r in _routines) DropdownMenuItem(value: r.id, child: Text.verbatim(r.title, overflow: TextOverflow.ellipsis)),
        ],
        onChanged: (v) => widget.onChanged(v == null || v.isEmpty ? null : v),
      ),
    );
  }
}

String _clockText(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

/// A session that is led through: the steps of the routine, one after the other, with a clock that can be paused. Next marks a step as
/// gone through, Skip does not. At the end [onFinish] is called (a plan's session asks how it went).
class GuidedSession extends StatefulWidget {
  final String title;
  final GuidedRun run;
  final StudyPlanner planner;

  /// The routine of the plan (null: the default one).
  final String? routine;
  final List<GuidedPart> parts;

  /// What a planned session holds (empty without a plan).
  final List<SessionItem> items;

  /// The flashcards (null: there is no step for them), and the sources they are from (null: all).
  final CardRepository? cards;
  final Set<String>? cardSources;
  final Future<int?> Function()? newLimit;

  /// The summaries of the parts, and how one is written or changed (null: they are only read).
  final UnitMaterial? Function(String unitId) material;
  final Future<void> Function(String unitId)? onEditSummary;

  /// What the quiz of a step is kept for.
  final String Function(StudyUnit unit, double from, double to) quizKey;

  /// Opens a note at a page (null: no button for it).
  final void Function(String noteId, int? page)? onOpenNote;

  /// Goes through the pages [range] of a note with the coach (null: not offered).
  final void Function(String noteId, (int, int)? range, {String? focusTopic})? onWalkThrough;

  /// The items of the session that count as done after a step.
  final Future<void> Function(Set<int> items)? onDone;
  final VoidCallback onFinish;

  /// An item of the session that no step is for, in the list "Also planned".
  final Widget Function(BuildContext context, int item)? alsoItem;
  final VoidCallback? onShowList;

  /// Opens the routines to change them (null: not offered).
  final VoidCallback? onEditRoutines;

  /// The parts of the plan that are not in the session: what a warm-up asks about "earlier".
  final List<StudyUnit> earlier;

  /// What builds the warm-up and the quiz. It is its owner's to dispose: the session may be shown again with the same one.
  final GuidedSteps steps;
  final DateTime Function()? clock;

  /// What a focus stretch started from the session is for (the focus timer button shows where the app has one).
  final FocusPlace focusPlace;

  const GuidedSession({
    super.key,
    this.focusPlace = const FocusPlace(),
    required this.title,
    required this.run,
    required this.planner,
    required this.parts,
    required this.material,
    required this.quizKey,
    required this.onFinish,
    this.items = const [],
    this.routine,
    this.cards,
    this.cardSources,
    this.newLimit,
    this.onEditSummary,
    this.onOpenNote,
    this.onWalkThrough,
    this.onDone,
    this.alsoItem,
    this.onShowList,
    this.onEditRoutines,
    this.earlier = const [],
    this.steps = const GuidedSteps(),
    this.clock,
  });

  @override
  State<GuidedSession> createState() => _GuidedSessionState();
}

class _GuidedSessionState extends State<GuidedSession> {
  Timer? _tick;
  final _ticks = ValueNotifier<int>(0); // only the clock listens
  StreamSubscription<void>? _routinesChanged;

  List<Routine> _routines = const [];
  Routine? _routine;
  FlowFacts _facts = const FlowFacts();
  List<FlowStep> _flow = const [];
  int _at = 0, _load = 0;
  bool _loading = true, _busy = false;
  late String? _chosen = widget.run.routine;
  late final Set<String> _gone = {...widget.run.gone};
  late String? _step = widget.run.step;

  /// The cards due of the parts (for a flashcard step of today's cards).
  List<String> _partCards = const [];
  final _notes = <String, Future<ParsedNoteFile?>>{};
  final _coachedPages = <String, Future<Set<int>>>{};

  /// The slides step is gone through with the coach (kept on this device).
  bool _withCoach = false;
  static const _withCoachKey = 'study_slides_coach';

  DateTime _now() => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.run.started && !widget.run.paused) _ticks.value++;
    });
    widget.run.addListener(_runChanged);
    _routinesChanged = widget.planner.routines.changes.listen((_) => _read());
    _read();
  }

  @override
  void dispose() {
    _tick?.cancel();
    _ticks.dispose();
    _routinesChanged?.cancel();
    widget.run.removeListener(_runChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(GuidedSession old) {
    super.didUpdateWidget(old);
    // (the plan was changed under the session: its items are not the ones the steps were made for)
    if (!listEquals(old.items, widget.items)) _read();
  }

  void _runChanged() {
    if (mounted) setState(() {});
  }

  GuidedStepRequest _request(RoutineStep step, List<GuidedPart> parts, [String? stepId]) => GuidedStepRequest(
        sessionParts: widget.parts,
        earlier: widget.earlier,
        clock: widget.clock,
        asked: stepId == null ? null : () => _asked(stepId),
        planner: widget.planner,
        cards: widget.cards,
        step: step,
        parts: parts,
        items: widget.items,
        material: widget.material,
        quizKey: widget.quizKey,
        begin: widget.run.start,
      );

  /// Reads the routine and what there is to do, and makes the steps.
  Future<void> _read() async {
    final load = ++_load;
    final routines = await widget.planner.routines.all();
    final routine = await widget.planner.routines.resolve(_chosen ?? widget.routine);
    var due = 0;
    final partCards = <String>[];
    final mistakes = <String>{};
    final cards = widget.cards;
    for (final p in widget.parts) {
      if (p.unit.manual) continue;
      if ((await widget.planner.mistakesOf(p.unit)).isNotEmpty) mistakes.add(p.id);
      if (cards != null) {
        for (final c in await cards.all(source: p.unit.noteId, suspended: false)) {
          if (inUnit(p.unit, c.source, c.card.page) && (widget.cardSources?.contains(c.source) ?? true)) partCards.add(c.id);
        }
      }
    }
    var partDue = 0;
    if (cards != null) {
      final limit = await widget.newLimit?.call();
      due = await cards.dueCount(now: _now(), sources: widget.cardSources, newLimit: limit);
      partDue = (await cards.dueIds(partCards, now: _now(), newLimit: limit)).length;
    }
    var warmup = const <String>{}, quiz = const <String>{};
    for (final s in routine.steps.where((s) => s.asks)) {
      final builder = widget.steps.of(s.kind);
      if (builder == null) continue;
      final request = _request(s, widget.parts);
      builder.prepare(request);
      final units = await builder.unitsWith(request);
      s.kind == StepKind.warmup ? warmup = units : quiz = units;
    }
    if (!mounted || load != _load) return;
    final withCoach = await widget.planner.noteRepository?.settings.get(_withCoachKey) == '1';
    if (!mounted || load != _load) return;
    final facts = FlowFacts(dueCards: due, partCards: partDue, mistakes: mistakes, warmup: warmup, quiz: quiz);
    final flow = sessionFlow(routine, parts: widget.parts, items: widget.items, facts: facts, keep: {..._gone, ?_step});
    var at = flow.indexWhere((f) => f.id == _step);
    if (at < 0) at = flow.indexWhere((f) => !_gone.contains(f.id));
    setState(() {
      _routines = routines;
      _routine = routine;
      _facts = facts;
      _partCards = partCards;
      _flow = flow;
      _at = at < 0 ? 0 : at;
      _step = flow.isEmpty ? null : flow[_at].id; // (the step in front stays, also when there is nothing left of it)
      _loading = false;
      _withCoach = withCoach;
    });
    await _walkedThrough();
  }

  /// Marks the slides and coach steps whose every part the coach went through, as gone through with Next.
  Future<void> _walkedThrough() async {
    if (!widget.run.started || widget.run.walked.isEmpty) return;
    for (final step in List.of(_flow)) {
      if (step.kind != StepKind.slides && step.kind != StepKind.coach || _gone.contains(step.id)) continue;
      final parts = [for (final p in step.parts) if (!p.unit.hidden) p];
      if (parts.isEmpty || !parts.every((p) => widget.run.walked.contains('${step.id}/${p.id}'))) continue;
      if (_flow[_at].id == step.id) {
        await _leave(went: true);
      } else {
        _gone.add(step.id);
        await _keep();
        await widget.onDone?.call(doneItems(widget.items, _flow, _gone, _routine!, _facts));
      }
      if (!mounted) return;
    }
  }

  Future<void> _setWithCoach(bool value) async {
    setState(() => _withCoach = value);
    await widget.planner.noteRepository?.settings.set(_withCoachKey, value ? '1' : '0');
  }

  /// Goes through the pages of [p] with the coach.
  Future<void> _walk(GuidedPart p) async {
    if (!widget.run.started) await widget.run.start();
    await _keep();
    // (the pages of a part cut by their number are no topic)
    widget.onWalkThrough!(p.unit.noteId, pagesOfShare(p.unit, p.from, p.to), focusTopic: p.unit.plain ? null : p.unit.title);
  }

  /// The pages of [p] that were in front with the coach, of those [coached] of its note.
  int _coachedIn(GuidedPart p, Set<int> coached) {
    final pages = pagesOfShare(p.unit, p.from, p.to);
    return pages == null ? coached.length : coached.where((n) => n >= pages.$1 && n <= pages.$2).length;
  }

  Future<Set<int>>? _coachedOf(String noteId) {
    final notes = widget.planner.noteRepository;
    return notes == null ? null : (_coachedPages[noteId] ??= CoachStore.visitedPages(LearningRepository(notes.database), noteId));
  }

  /// The questions of the step [id] were gone through: it counts as done also when it is left with Skip.
  Future<void> _asked(String id) async {
    if (!mounted || !_gone.add(id)) return;
    await _keep();
    if (mounted) await widget.onDone?.call(doneItems(widget.items, _flow, _gone, _routine!, _facts));
  }

  Future<void> _keep() => widget.run.keep(step: _step, gone: {..._gone}, routine: _chosen);

  Future<void> _go(int to) async {
    setState(() => _at = to);
    _step = _flow[to].id;
    await _keep();
  }

  /// Leaves the step in front for the next one (or ends the session): [went] it was gone through.
  Future<void> _leave({required bool went}) async {
    if (_busy) return;
    _busy = true;
    try {
      final step = _flow[_at];
      if (went) _gone.add(step.id);
      final last = _at >= _flow.length - 1;
      if (!widget.run.started) await widget.run.start();
      if (!mounted) return;
      if (!last) {
        await _go(_at + 1);
      } else {
        await _keep();
      }
      if (went) await widget.onDone?.call(doneItems(widget.items, _flow, _gone, _routine!, _facts));
      if (last && mounted) widget.onFinish();
    } finally {
      _busy = false;
    }
  }

  Future<void> _switchTo(String id) async {
    _chosen = id;
    _step = null;
    await _read();
    await _keep();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final run = widget.run;
    final step = _flow.isEmpty ? null : _flow[_at];
    final slim = !_loading && step?.kind == StepKind.slides;
    return Scaffold(
      appBar: AppBar(
        title: Text.verbatim(widget.title, maxLines: 2),
        actions: [
          if (AppScope.maybeOf(context)?.focus case final focus?) ...[FocusChip(focus: focus), FocusStartButton(focus: focus, place: widget.focusPlace)],
          PopupMenuButton<String>(
            key: const ValueKey('guided-routines'),
            tooltip: tr('Routine'),
            icon: const Icon(Symbols.route),
            onSelected: (v) => v.isEmpty ? widget.onEditRoutines?.call() : _switchTo(v),
            itemBuilder: (_) => [
              for (final r in _routines) CheckedPopupMenuItem(key: ValueKey('guided-routine-${r.id}'), value: r.id, checked: r.id == _routine?.id, child: Text.verbatim(r.title)),
              if (widget.onEditRoutines != null) PopupMenuItem(key: const ValueKey('guided-edit-routines'), value: '', child: Text('Edit routines')),
            ],
          ),
          if (widget.onShowList != null) IconButton(key: const ValueKey('guided-list'), tooltip: tr('Show as list'), icon: const Icon(Symbols.checklist), onPressed: widget.onShowList),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(children: [
          if (step != null) LinearProgressIndicator(key: const ValueKey('guided-progress'), value: (_at + 1) / _flow.length, minHeight: 3),
          if (!slim)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Wrap(alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, runSpacing: 4, children: _clock(context, slim: false)),
            )
          else
            // one row on the slides step, so that the slide gets the height
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: SizedBox(
                width: double.infinity,
                child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
                  _stepTitle(context, step!),
                  Row(mainAxisSize: MainAxisSize.min, children: _clock(context, slim: true)),
                ]),
              ),
            ),
          if (run.other)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text('Another session is running. Starting this one stops its clock.', textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)),
            ),
          if (step != null && !slim)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: _stepTitle(context, step),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator.adaptive())
                : step == null
                    ? Center(child: Padding(padding: const EdgeInsets.all(32), child: Text('There is nothing to do in this routine now.', key: const ValueKey('guided-nothing'), textAlign: TextAlign.center)))
                    : KeyedSubtree(key: ValueKey('guided-step-${step.id}'), child: _content(context, step)),
          ),
          if (step != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: SizedBox(
                width: double.infinity,
                child: OverflowBar(alignment: MainAxisAlignment.spaceBetween, overflowAlignment: OverflowBarAlignment.end, spacing: 8, children: [
                  TextButton(key: const ValueKey('guided-back'), onPressed: _at == 0 ? null : () => _go(_at - 1), child: Text('Back')),
                  TextButton(key: const ValueKey('guided-skip'), onPressed: () => _leave(went: false), child: Text('Skip')),
                  FilledButton(key: const ValueKey('guided-next'), onPressed: () => _leave(went: true), child: Text(_at >= _flow.length - 1 ? 'Finish' : 'Next')),
                ]),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _stepTitle(BuildContext context, FlowStep step) => Text.verbatim(tr('Step {n} of {all}: {step}', {'n': _at + 1, 'all': _flow.length, 'step': stepName(step.kind)}),
      key: const ValueKey('guided-step-name'), style: Theme.of(context).textTheme.titleMedium);

  /// The clock with its buttons ([slim]: in one row with the name of the step).
  List<Widget> _clock(BuildContext context, {required bool slim}) {
    final theme = Theme.of(context);
    final run = widget.run;
    Future<void> start() async {
      await run.start();
      await _keep();
    }

    return [
      ValueListenableBuilder<int>(
        valueListenable: _ticks,
        builder: (context, _, _) => Text.verbatim(
          _clockText(run.elapsed(_now())),
          key: const ValueKey('session-clock'),
          style: (slim ? theme.textTheme.titleMedium : theme.textTheme.headlineMedium)?.copyWith(fontFeatures: const [FontFeature.tabularFigures()], color: run.paused ? theme.colorScheme.outline : null),
        ),
      ),
      if (!run.started)
        slim
            ? IconButton(key: const ValueKey('session-start'), tooltip: tr('Start the session'), onPressed: start, icon: const Icon(Symbols.play_arrow))
            : OutlinedButton.icon(key: const ValueKey('session-start'), onPressed: start, icon: const Icon(Symbols.play_arrow), label: Text('Start the session'))
      else if (run.paused)
        IconButton.filledTonal(key: const ValueKey('session-resume'), tooltip: tr('Go on'), onPressed: () => run.pause(false), icon: const Icon(Symbols.play_arrow))
      else
        IconButton.outlined(key: const ValueKey('session-pause'), tooltip: tr('Pause'), onPressed: () => run.pause(true), icon: const Icon(Symbols.pause)),
      slim
          ? IconButton(key: const ValueKey('session-finish'), tooltip: tr('Finish'), onPressed: widget.onFinish, icon: const Icon(Symbols.flag))
          : TextButton.icon(key: const ValueKey('session-finish'), onPressed: widget.onFinish, icon: const Icon(Symbols.flag), label: Text('Finish')),
    ];
  }

  Widget _content(BuildContext context, FlowStep step) => switch (step.kind) {
        StepKind.overview => _overview(context, step.parts),
        StepKind.slides => _slides(context, step),
        StepKind.coach => _coachStep(context, step.parts),
        StepKind.cards => _cards(context, step.step!),
        StepKind.mistakes => _mistakes(context, step.parts),
        StepKind.quiz || StepKind.warmup => widget.steps.of(step.kind!)!.build(context, _request(step.step!, step.parts, step.id)),
        StepKind.own => _own(context, step.step!),
        StepKind.oral => _oralStep(context, step.step!, step.parts),
        null => _also(context, step.items),
      };

  Widget _list(List<Widget> children) => ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: children);

  Widget _overview(BuildContext context, List<GuidedPart> parts) {
    final theme = Theme.of(context);
    return _list([
      for (final p in parts) ...[
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Padding(padding: const EdgeInsets.only(top: 8), child: Text.verbatim(p.unit.title, style: theme.textTheme.titleMedium))),
          if (widget.onEditSummary != null && (widget.material(p.id)?.points.isNotEmpty ?? false))
            IconButton(key: ValueKey('guided-summary-${p.id}'), tooltip: tr('Edit'), icon: const Icon(Symbols.edit), onPressed: () => widget.onEditSummary!(p.id)),
        ]),
        const SizedBox(height: 4),
        for (final point in widget.material(p.id)?.points ?? const <String>[])
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(padding: const EdgeInsetsDirectional.only(top: 2, end: 8), child: Text.verbatim('•')),
              Expanded(child: WrittenText(point, selectable: false)),
            ]),
          ),
        if (widget.onEditSummary != null && (widget.material(p.id)?.points.isEmpty ?? true))
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(key: ValueKey('guided-summary-${p.id}'), onPressed: () => widget.onEditSummary!(p.id), icon: const Icon(Symbols.edit), label: Text('Write a summary')),
          ),
        const SizedBox(height: 16),
      ],
    ]);
  }

  Widget _slides(BuildContext context, FlowStep step) {
    final notes = widget.planner.noteRepository;
    return _SlidesStep(
      key: const ValueKey('guided-slides'),
      parts: step.parts,
      read: notes == null ? null : (id) => _notes[id] ??= readNotePages(notes, id),
      initial: widget.run.slides[step.id],
      onPlace: (slide) => widget.run.slides[step.id] = slide,
      onPastEnd: () => _leave(went: true),
      title: _partTitle,
      // reading the slides is the first step, so opening the note or the coach there is where the clock starts
      onWalkThrough: widget.onWalkThrough == null ? null : _walk,
      withCoach: _withCoach,
      onWithCoach: _setWithCoach,
      walked: {for (final p in step.parts) if (widget.run.walked.contains('${step.id}/${p.id}')) p.id},
      coached: (p) => _coachedOf(p.unit.noteId)?.then((pages) => _coachedIn(p, pages)),
      onOpen: widget.onOpenNote == null
          ? null
          : (p, page) async {
              if (!widget.run.started) await widget.run.start();
              await _keep();
              widget.onOpenNote!(p.unit.noteId, page);
            },
    );
  }

  /// An oral exam on [parts], each note asked about on the pages its parts cover.
  Future<void> _takeOral(List<GuidedPart> parts, int minutes) async {
    final repository = widget.planner.noteRepository;
    if (repository == null) return;
    if (!widget.run.started) await widget.run.start();
    await _keep();
    final titles = {for (final n in await repository.listNotes()) n.id: n.shownTitle};
    final ids = {for (final p in parts) if (titles.containsKey(p.unit.noteId)) p.unit.noteId};
    // (of a part spread over sessions only this one's share; a part of the written document has no pages, its note is asked about as a whole)
    final whole = {for (final p in parts) if (!p.unit.hasPages) p.unit.noteId};
    final pages = {
      for (final id in ids)
        if (!whole.contains(id)) id: [for (final p in parts) if (p.unit.noteId == id) ?pagesOfShare(p.unit, p.from, p.to)],
    };
    if (!mounted) return;
    final open = widget.onOpenNote;
    final host = await OralExamHost.of(context, repository: repository, cards: widget.cards, onOpenNote: open);
    if (!mounted) return;
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => OralExamScreen(host: host, notes: [for (final id in ids) (id: id, title: titles[id]!)], pages: pages, minutes: minutes)));
  }

  Widget _oralStep(BuildContext context, RoutineStep step, List<GuidedPart> parts) => _list([
        for (final p in parts) Padding(padding: const EdgeInsets.only(bottom: 4), child: Text.verbatim(_partTitle(p), style: Theme.of(context).textTheme.titleMedium)),
        const SizedBox(height: 12),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.icon(
            key: const ValueKey('guided-oral-start'),
            icon: const Icon(Symbols.mic),
            label: const Text('Start the oral exam'),
            onPressed: () => _takeOral(parts, step.minutes),
          ),
        ),
      ]);

  Widget _coachStep(BuildContext context, List<GuidedPart> parts) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return _list([
      for (final p in parts)
        FutureBuilder<Set<int>>(
          future: _coachedOf(p.unit.noteId),
          builder: (context, snap) {
            final visited = _coachedIn(p, snap.data ?? const {});
            return Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.verbatim(_partTitle(p), style: theme.textTheme.titleMedium),
                    if (visited > 0) ...[
                      const SizedBox(height: 4),
                      Text.verbatim(
                        trCount(visited, '{n} slide coached', '{n} slides coached'),
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                    const SizedBox(height: 12),
                    if (widget.onWalkThrough != null && !p.unit.hidden)
                      FilledButton.icon(
                        key: ValueKey('guided-coach-step-${p.id}'),
                        icon: const Icon(Symbols.co_present),
                        label: Text(visited > 0 ? 'Continue coaching' : 'Walk me through'),
                        onPressed: () => _walk(p),
                      )
                    else if (widget.onWalkThrough == null) ...[
                      Text(
                        'The coach is not available here. You can open the slides instead.',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                      if (widget.onOpenNote != null) ...[
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          key: ValueKey('guided-coach-open-${p.id}'),
                          icon: const Icon(Symbols.open_in_new),
                          label: Text('Open in the editor'),
                          onPressed: () async {
                            if (!widget.run.started) await widget.run.start();
                            await _keep();
                            widget.onOpenNote!(p.unit.noteId, pagesOfShare(p.unit, p.from, p.to)?.$1);
                          },
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            );
          },
        ),
    ]);
  }

  /// The part's title, and the pages when the session is about some of them only.
  String _partTitle(GuidedPart p) {
    final pages = pagesOfShare(p.unit, p.from, p.to);
    return pages == null || p.from <= 1e-6 && p.to >= 1 - 1e-6 ? p.unit.title : '${p.unit.title} (${pagesTitle(pages.$1, pages.$2)})';
  }

  Widget _cards(BuildContext context, RoutineStep step) {
    final due = step.todayOnly ? _facts.partCards : _facts.dueCards;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text.verbatim(trCount(due, '{n} flashcard is due', '{n} flashcards are due'), textAlign: TextAlign.center),
          const SizedBox(height: 12),
          FilledButton.tonalIcon(
            key: const ValueKey('guided-review'),
            icon: const Icon(Symbols.style),
            label: Text('Review the cards'),
            onPressed: () async {
              if (!widget.run.started) await widget.run.start();
              await _keep();
              final limit = await widget.newLimit?.call();
              if (!context.mounted) return;
              await Navigator.push(
                context,
                MaterialPageRoute<void>(
                    builder: (_) => ReviewScreen(
                        cards: widget.cards!, sources: widget.cardSources, cardIds: step.todayOnly ? {..._partCards} : null, clock: widget.clock, newLimit: limit)),
              );
              if (mounted) await _read();
            },
          ),
        ]),
      ),
    );
  }

  Widget _mistakes(BuildContext context, List<GuidedPart> parts) => _list([
        for (final p in parts)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text.verbatim(p.unit.title),
            trailing: FilledButton.tonal(
              key: ValueKey('guided-mistakes-${p.id}'),
              onPressed: () async {
                if (!widget.run.started) await widget.run.start();
                await _keep();
                final lines = await widget.planner.mistakesOf(p.unit);
                if (!context.mounted) return;
                final open = await Navigator.push<int?>(context, MaterialPageRoute(builder: (_) => MistakesPage(title: p.unit.title, mistakes: lines, canOpen: widget.onOpenNote != null)));
                if (open != null && mounted) widget.onOpenNote!(p.unit.noteId, open);
              },
              child: Text('Show the lines'),
            ),
          ),
      ]);

  Widget _own(BuildContext context, RoutineStep step) => _list([
        WrittenText(step.text),
        const SizedBox(height: 12),
        Text.verbatim(trCount(step.minutes, '{n} minute', '{n} minutes'), style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ]);

  Widget _also(BuildContext context, List<int> items) => _list([
        for (final i in items) widget.alsoItem?.call(context, i) ?? const SizedBox.shrink(),
      ]);
}

/// The slides of a session's parts as one deck, read one at a time. A part of a written document is one slide with its text.
class _SlidesStep extends StatefulWidget {
  final List<GuidedPart> parts;

  /// Reads a note with its files (null: there is nothing to read from).
  final Future<ParsedNoteFile?> Function(String noteId)? read;

  /// The slide to start with, and the one in view when it changes.
  final String? initial;
  final ValueChanged<String> onPlace;
  final VoidCallback onPastEnd;
  final String Function(GuidedPart) title;
  final void Function(GuidedPart)? onWalkThrough;
  final void Function(GuidedPart, int? page)? onOpen;

  /// The step is gone through with the coach (where it can be), and how that is changed; the parts already gone through to their end,
  /// and how many pages of a part the coach had in front.
  final bool withCoach;
  final ValueChanged<bool> onWithCoach;
  final Set<String> walked;
  final Future<int>? Function(GuidedPart) coached;

  const _SlidesStep(
      {super.key,
      required this.parts,
      required this.read,
      required this.initial,
      required this.onPlace,
      required this.onPastEnd,
      required this.title,
      this.onWalkThrough,
      this.onOpen,
      required this.withCoach,
      required this.onWithCoach,
      required this.walked,
      required this.coached});

  @override
  State<_SlidesStep> createState() => _SlidesStepState();
}

class _SlidesStepState extends State<_SlidesStep> {
  /// The notes of the parts, once all of them are read (null for one that cannot be shown).
  Map<String, ParsedNoteFile?>? _files;
  Set<String> _ids = const {};

  /// The slide in view, and one picked in the coach's grid (read without changing what was chosen).
  late String? _place = widget.initial;
  bool _peek = false;

  /// Below this height the switch is a button above the slide, so that the slide gets the room.
  static const _switchFrom = 420.0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_SlidesStep old) {
    super.didUpdateWidget(old);
    if (!setEquals(_ids, {for (final p in widget.parts) p.unit.noteId})) _load();
  }

  Future<void> _load() async {
    final ids = _ids = {for (final p in widget.parts) p.unit.noteId};
    final read = widget.read;
    final files = <String, ParsedNoteFile?>{};
    await Future.wait([
      for (final id in ids)
        if (read != null) read(id).then((f) => files[id] = f, onError: (Object _) => null),
    ]);
    if (mounted && identical(ids, _ids)) setState(() => _files = files);
  }

  @override
  Widget build(BuildContext context) {
    final files = _files;
    if (files == null) return Center(child: Icon(Symbols.hourglass_empty, color: Theme.of(context).colorScheme.outline));
    final paged = [
      for (final id in {for (final p in widget.parts) if (pagesOfShare(p.unit, p.from, p.to) != null) p.unit.noteId})
        if (files[id] != null) id,
    ];
    // one builder per note around the one deck
    Widget open(int i, Map<String, NotePages> pages) => i == paged.length
        ? _pager(files, pages)
        : NotePagesBuilder(key: ValueKey('guided-note-${paged[i]}'), file: files[paged[i]]!, keepRendered: false, builder: (context, shown) => open(i + 1, {...pages, paged[i]: shown}));
    return open(0, const {});
  }

  /// The coach is offered where there is one and some part has pages to go through.
  bool get _coachable => widget.onWalkThrough != null && widget.parts.any(_hasCoachPages);

  bool _hasCoachPages(GuidedPart p) => !p.unit.hidden && pagesOfShare(p.unit, p.from, p.to) != null;

  void _choose(bool coach) {
    setState(() => _peek = false);
    widget.onWithCoach(coach);
  }

  Widget _switch() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: SegmentedButton<bool>(
          key: const ValueKey('guided-slides-mode'),
          showSelectedIcon: false,
          style: const ButtonStyle(visualDensity: VisualDensity.compact, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
          segments: [
            ButtonSegment(value: false, label: Text('Read myself', key: const ValueKey('guided-slides-read'), textAlign: TextAlign.center)),
            ButtonSegment(value: true, label: Text('With coach', key: const ValueKey('guided-slides-coach'), textAlign: TextAlign.center)),
          ],
          selected: {widget.withCoach && !_peek},
          onSelectionChanged: (v) => _choose(v.first),
        ),
      );

  /// The button that starts the walk of each part, above all the slides.
  Widget _coach(List<Slide> slides) => SlideGrid(
        slides: slides,
        onTap: (i) => setState(() {
          _place = slides[i].id;
          widget.onPlace(slides[i].id);
          _peek = true;
        }),
        header: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _switch(),
            for (final p in widget.parts)
              if (_hasCoachPages(p)) _start(p),
            const SizedBox(height: 8),
          ]),
        ),
      );

  Widget _start(GuidedPart p) {
    final several = widget.parts.where(_hasCoachPages).length > 1;
    return FutureBuilder<int>(
      future: widget.coached(p),
      builder: (context, snap) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: FilledButton.icon(
          key: ValueKey('guided-coach-start-${p.id}'),
          onPressed: () => widget.onWalkThrough!(p),
          icon: Icon(widget.walked.contains(p.id) ? Symbols.check_circle : Symbols.co_present),
          label: several
              ? Text.verbatim(widget.title(p), textAlign: TextAlign.center)
              : Text((snap.data ?? 0) > 0 ? 'Continue coaching' : 'Walk me through', textAlign: TextAlign.center),
        ),
      ),
    );
  }

  Widget _pager(Map<String, ParsedNoteFile?> files, Map<String, NotePages> pages) {
    final slides = <Slide>[];
    final of = <GuidedPart>[]; // the part of each slide
    for (final p in widget.parts) {
      final file = files[p.unit.noteId];
      final range = pagesOfShare(p.unit, p.from, p.to);
      if (file == null) {
        slides.add(Slide.other(p.id, (context) => widget.read == null ? const SizedBox.shrink() : Text('This note cannot be shown here. It may be locked.')));
      } else if (range == null) {
        slides.add(Slide.other(p.id, (context) => _text(p.unit, file)));
      } else {
        for (var i = range.$1; i <= range.$2; i++) {
          slides.add(Slide.page('${p.id}:$i', pages[p.unit.noteId]!, i));
          of.add(p);
        }
        continue;
      }
      of.add(p);
    }
    if (_coachable && widget.withCoach && !_peek) return _coach(slides);
    Widget pager(bool low) => SlidePager(
          slides: slides,
          initial: _place,
          onPlace: (slide) {
            _place = slide;
            widget.onPlace(slide);
          },
          onPastEnd: widget.onPastEnd,
          header: (context, i) => _header(context, of[i], slides[i].pages == null ? pagesOfShare(of[i].unit, of[i].from, of[i].to)?.$1 : slides[i].page, low: low),
        );
    if (!_coachable) return pager(false);
    return LayoutBuilder(builder: (context, box) {
      final low = box.maxHeight < _switchFrom;
      return Column(children: [
        if (!low) _switch(),
        Expanded(child: pager(low)),
      ]);
    });
  }

  /// The part of the slide in view, and what can be done with it.
  Widget _header(BuildContext context, GuidedPart p, int? page, {bool low = false}) => LayoutBuilder(builder: (context, box) {
        final narrow = box.maxWidth < 560;
        Widget action(String key, IconData icon, String label, VoidCallback onPressed) => narrow
            ? IconButton(key: ValueKey(key), tooltip: tr(label), onPressed: onPressed, icon: Icon(icon))
            : TextButton.icon(key: ValueKey(key), onPressed: onPressed, icon: Icon(icon, size: 18), label: Text(label));
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(children: [
            Expanded(child: Text.verbatim(widget.title(p), maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleSmall)),
            // (where there is no room for the switch)
            if (low) IconButton(key: const ValueKey('guided-mode-coach'), tooltip: tr('With coach'), onPressed: () => _choose(true), icon: const Icon(Symbols.school)),
            if (widget.onWalkThrough != null && !p.unit.hidden) action('guided-coach-${p.id}', Symbols.co_present, 'Walk me through', () => widget.onWalkThrough!(p)),
            if (widget.onOpen != null) action('guided-open-${p.id}', Symbols.open_in_new, 'Open in the editor', () => widget.onOpen!(p, page)),
          ]),
        );
      });

  /// The text of a part of the written document.
  Widget _text(StudyUnit unit, ParsedNoteFile file) {
    // (a part of a note that was locked since goes by a name that says nothing: its section is not known any more)
    final text = unit.hidden ? '' : {for (final s in unit.sections.isEmpty ? [unit.title] : unit.sections) textOfSection(file.note.documentText, s).trim()}.join('\n\n');
    return WrittenText(text, selectable: false);
  }
}
