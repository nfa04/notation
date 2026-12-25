import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/study_edits.dart';
import '../review/study_material.dart';
import '../review/study_planner.dart';
import '../style/platform_dialog.dart';
import 'study_plan_screen.dart';

int _now(DateTime Function()? clock) => (clock ?? DateTime.now)().millisecondsSinceEpoch;

String _difficulty(Difficulty d) => switch (d) { Difficulty.easy => tr('Easy'), Difficulty.medium => tr('Medium'), Difficulty.hard => tr('Hard') };

/// Asks for the title, the time and the difficulty of a part, and returns the change (null: cancelled, or nothing was changed). [unit]
/// null: a new part written by hand.
Future<UnitEdit?> askForPart(BuildContext context, {StudyUnit? unit, DateTime Function()? clock}) async {
  final r = await showDialog<({String title, int minutes, Difficulty difficulty})>(context: context, builder: (_) => _PartDialog(unit: unit));
  if (r == null) return null;
  // (what is shown and asked for is the time at the part's difficulty; what is kept is the time at a medium pace)
  final minutes = (r.minutes / r.difficulty.factor).round();
  if (unit == null) {
    final added = StudyUnit(id: '$manualUnitPrefix${NoteRepository.newId()}', noteId: '', title: r.title, minutes: minutes, difficulty: r.difficulty, edited: true);
    return UnitEdit.add(NoteRepository.newId(), _now(clock), added);
  }
  final retimed = r.minutes != unit.learnMinutes;
  if (r.title == unit.title && !retimed && r.difficulty == unit.difficulty) return null;
  return UnitEdit.set(NoteRepository.newId(), _now(clock), unit.id,
      title: r.title == unit.title ? null : r.title, minutes: retimed ? minutes : null, difficulty: r.difficulty == unit.difficulty ? null : r.difficulty);
}

class _PartDialog extends StatefulWidget {
  final StudyUnit? unit;
  const _PartDialog({this.unit});

  @override
  State<_PartDialog> createState() => _PartDialogState();
}

class _PartDialogState extends State<_PartDialog> {
  late final _title = TextEditingController(text: widget.unit?.title ?? '');
  late final _minutes = TextEditingController(text: '${widget.unit?.learnMinutes ?? 30}');
  late Difficulty _level = widget.unit?.difficulty ?? Difficulty.medium;

  @override
  void dispose() {
    _title.dispose();
    _minutes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final minutes = int.tryParse(_minutes.text.trim());
    final ok = _title.text.trim().isNotEmpty && minutes != null && minutes >= 1 && minutes <= 6000;
    return PlatformAlertDialog(
      scrollable: true,
      title: Text(widget.unit == null ? 'Write a part' : 'Change the part'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        TextField(key: const ValueKey('part-title'), controller: _title, autofocus: widget.unit == null, onChanged: (_) => setState(() {}), decoration: InputDecoration(labelText: tr('Title'))),
        const SizedBox(height: 8),
        TextField(key: const ValueKey('part-minutes'), controller: _minutes, keyboardType: TextInputType.number, onChanged: (_) => setState(() {}), decoration: InputDecoration(labelText: tr('Minutes to learn it'))),
        const SizedBox(height: 12),
        Wrap(spacing: 6, runSpacing: 4, children: [
          for (final d in Difficulty.values)
            ChoiceChip(key: ValueKey('part-difficulty-${d.name}'), label: Text.verbatim(_difficulty(d)), selected: _level == d, onSelected: (_) => setState(() => _level = d)),
        ]),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancel')),
        FilledButton(key: const ValueKey('part-save'), onPressed: ok ? () => Navigator.pop(context, (title: _title.text.trim(), minutes: minutes, difficulty: _level)) : null, child: Text('Save')),
      ],
    );
  }
}

/// The time the included parts of [mine] (the parts of a note) would take, from the note as it is read now ([fresh]): its time, for
/// the share of the pages (or parts) that is included.
int suggestedTotalTime(List<StudyUnit> fresh, List<StudyUnit> mine) {
  int weight(Iterable<StudyUnit> units) => units.fold(0, (n, u) => n + math.max(1, u.pageCount));
  final time = fresh.fold<int>(0, (n, u) => n + u.learnMinutes);
  final all = weight(mine);
  return time == 0 || all == 0 ? 0 : math.max(1, (time * weight(mine.where((u) => u.included)) / all).round());
}

/// "40 slides · 20 min" for the parts of a note that are studied; a tap asks for another time for all of them, which [onTotal] is told.
class NoteTimeButton extends StatelessWidget {
  /// All parts of the note.
  final List<StudyUnit> units;

  /// The note read anew, for the time that is suggested.
  final Future<List<StudyUnit>> Function() fresh;
  final ValueChanged<int> onTotal;

  /// The note's name, where it is not said beside.
  final String? title;

  const NoteTimeButton({super.key, required this.units, required this.fresh, required this.onTotal, this.title});

  Future<int> _suggested() async {
    try {
      return suggestedTotalTime(await fresh(), units);
    } catch (e) {
      debugPrint('reading a note for the time it takes failed: $e');
      return 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final studied = [for (final u in units) if (u.included) u];
    if (studied.isEmpty) return const SizedBox();
    final pages = studied.fold<int>(0, (n, u) => n + u.pageCount);
    final minutes = studied.fold<int>(0, (n, u) => n + u.learnMinutes);
    return TextButton.icon(
      icon: const Icon(Symbols.timer, size: 18),
      label: Text.verbatim([?title, if (pages > 0) trCount(pages, '{n} slide', '{n} slides'), trCount(minutes, '{n} min', '{n} min')].join(' · ')),
      onPressed: () async {
        final total = await showDialog<int>(context: context, builder: (_) => _TotalTimeDialog(current: minutes, suggested: _suggested()));
        if (total != null) onTotal(total);
      },
    );
  }
}

/// Asks how many minutes a note is to take in all.
class _TotalTimeDialog extends StatefulWidget {
  final int current;
  final Future<int> suggested;
  const _TotalTimeDialog({required this.current, required this.suggested});

  @override
  State<_TotalTimeDialog> createState() => _TotalTimeDialogState();
}

class _TotalTimeDialogState extends State<_TotalTimeDialog> {
  late final _minutes = TextEditingController(text: '${widget.current}');

  /// What is suggested (0: not known, yet or at all).
  int _suggested = 0;

  @override
  void initState() {
    super.initState();
    widget.suggested.then((v) {
      if (mounted) setState(() => _suggested = v);
    });
  }

  @override
  void dispose() {
    _minutes.dispose();
    super.dispose();
  }

  void _set(int minutes) => setState(() => _minutes.text = '$minutes');

  @override
  Widget build(BuildContext context) {
    final minutes = int.tryParse(_minutes.text.trim());
    final ok = minutes != null && minutes >= 1 && minutes <= 6000;
    return PlatformAlertDialog(
      scrollable: true,
      title: Text('Time for this note'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        TextField(key: const ValueKey('total-minutes'), controller: _minutes, keyboardType: TextInputType.number, onChanged: (_) => setState(() {}), decoration: InputDecoration(labelText: tr('Minutes in all'))),
        const SizedBox(height: 12),
        Wrap(spacing: 6, runSpacing: 4, children: [
          for (final m in const [10, 20, 30, 45, 60])
            ChoiceChip(key: ValueKey('total-quick-$m'), label: Text.verbatim(trCount(m, '{n} min', '{n} min')), selected: minutes == m, onSelected: (_) => _set(m)),
        ]),
        if (_suggested > 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text.verbatim(tr('Suggested: {n} min', {'n': _suggested}), key: const ValueKey('total-suggested')),
              TextButton(key: const ValueKey('total-use-suggested'), onPressed: () => _set(_suggested), child: Text('Use it')),
            ]),
          ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancel')),
        FilledButton(key: const ValueKey('total-save'), onPressed: ok ? () => Navigator.pop(context, minutes) : null, child: Text('Save')),
      ],
    );
  }
}

/// Asks where [unit] is to be cut; null: cancelled.
Future<UnitEdit?> _askForCut(BuildContext context, StudyUnit unit, DateTime Function()? clock) async {
  // (the first page of the second part for a part with pages, else the minutes of the first part)
  final min = unit.hasPages ? unit.fromPage! + 1 : 1, max = unit.hasPages ? unit.toPage! : unit.minutes - 1;
  var value = (min + max + 1) ~/ 2;
  final cut = await showDialog<int>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, set) => PlatformAlertDialog(
        scrollable: true,
        title: Text('Split the part'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text.verbatim(
            unit.hasPages
                ? '${pagesTitle(unit.fromPage!, value - 1)}  |  ${pagesTitle(value, unit.toPage!)}'
                : tr('{a} and {b}', {'a': trCount(value, '{n} minute', '{n} minutes'), 'b': trCount(unit.minutes - value, '{n} minute', '{n} minutes')}),
            key: const ValueKey('split-preview'),
            textAlign: TextAlign.center,
          ),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton(key: const ValueKey('split-less'), tooltip: tr('Less in the first part'), icon: const Icon(Symbols.remove), onPressed: value > min ? () => set(() => value--) : null),
            IconButton(key: const ValueKey('split-more'), tooltip: tr('More in the first part'), icon: const Icon(Symbols.add), onPressed: value < max ? () => set(() => value++) : null),
          ]),
          if (max > min) Slider(min: min.toDouble(), max: max.toDouble(), value: value.toDouble(), onChanged: (v) => set(() => value = v.round())),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancel')),
          FilledButton(key: const ValueKey('split-confirm'), onPressed: () => Navigator.pop(context, value), child: Text('Split')),
        ],
      ),
    ),
  );
  if (cut == null) return null;
  final newId = '${unit.manual ? manualUnitPrefix : '${unit.noteId}#m'}${NoteRepository.newId()}';
  return UnitEdit.split(NoteRepository.newId(), _now(clock), unit.id, newId, page: unit.hasPages ? cut : null, share: unit.hasPages ? null : cut / unit.minutes);
}

/// Opens the list of the parts of [entry] to change them; [onChanged] is told the plan after each change (nothing is kept here).
Future<void> openUnitEditor(BuildContext context, StudyPlanEntry entry, {required ValueChanged<StudyPlanEntry> onChanged, Map<String, String> noteTitles = const {}, DateTime Function()? clock}) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => StudyUnitEditor(entry: entry, onChanged: onChanged, noteTitles: noteTitles, clock: clock)));

/// Changes the parts of a plan that is approved, and then shows the plan as it would be: nothing is written before that is approved.
class EditPartsButton extends StatelessWidget {
  final StudyPlanner planner;
  final StudyPlanEntry plan;
  final DateTime Function()? clock;

  const EditPartsButton({super.key, required this.planner, required this.plan, this.clock});

  Future<void> _edit(BuildContext context) async {
    var edited = plan;
    final navigator = Navigator.of(context);
    await openUnitEditor(context, plan, onChanged: (e) => edited = e, clock: clock);
    if (identical(edited, plan)) return;
    final proposal = await planner.propose(edited);
    if (!navigator.mounted) return;
    await navigator.push<bool>(MaterialPageRoute(builder: (_) => StudyProposalPage(planner: planner, proposal: proposal, unsaved: true, clock: clock)));
  }

  @override
  Widget build(BuildContext context) => Align(
        alignment: AlignmentDirectional.centerStart,
        child: OutlinedButton.icon(key: const ValueKey('plan-edit-parts'), onPressed: () => _edit(context), icon: const Icon(Symbols.edit), label: Text('Edit the parts')),
      );
}

/// The parts of a plan in the order they are studied: write, change, cut, put together, reorder and mark as done.
class StudyUnitEditor extends StatefulWidget {
  final StudyPlanEntry entry;
  final ValueChanged<StudyPlanEntry> onChanged;
  final Map<String, String> noteTitles;
  final DateTime Function()? clock;

  const StudyUnitEditor({super.key, required this.entry, required this.onChanged, this.noteTitles = const {}, this.clock});

  @override
  State<StudyUnitEditor> createState() => _StudyUnitEditorState();
}

class _StudyUnitEditorState extends State<StudyUnitEditor> {
  late StudyPlanEntry _e = widget.entry;

  void _apply(UnitEdit? edit) {
    if (edit == null || !mounted) return;
    final next = applyEdit(_e, edit);
    if (identical(next, _e)) return;
    setState(() => _e = next);
    widget.onChanged(next);
  }

  void _move(int from, int to) {
    final ids = [for (final u in _e.units) u.id];
    if (to < 0 || to >= ids.length || from == to) return;
    ids.insert(to, ids.removeAt(from));
    _apply(UnitEdit.order(NoteRepository.newId(), _now(widget.clock), ids));
  }

  /// The part the one at [at] can be put together with: the next one when it fits, else the one before.
  StudyUnit? _neighbour(int at) {
    final u = _e.units[at];
    for (final i in [at + 1, at - 1]) {
      if (i >= 0 && i < _e.units.length && canMergeUnits(u, _e.units[i])) return _e.units[i];
    }
    return null;
  }

  Future<void> _menu(String what, StudyUnit u, int at) async {
    final key = NoteRepository.newId();
    switch (what) {
      case 'change':
        _apply(await askForPart(context, unit: u, clock: widget.clock));
      case 'split':
        _apply(await _askForCut(context, u, widget.clock));
      case 'merge':
        final other = _neighbour(at)!;
        final first = _e.units.indexOf(other) > at;
        _apply(UnitEdit.merge(key, _now(widget.clock), first ? u.id : other.id, first ? other.id : u.id));
      case 'up':
        _move(at, at - 1);
      case 'down':
        _move(at, at + 1);
      case 'done':
        _apply(UnitEdit.done(key, _now(widget.clock), u.id, !_isDone(u)));
      case 'delete':
        _apply(UnitEdit.remove(key, _now(widget.clock), u.id));
    }
  }

  bool _isDone(StudyUnit u) => (_e.progress[u.id]?.learned ?? 0) >= 0.999 && (_e.progress[u.id]?.reviewed ?? 0) >= 0.999;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text('Parts')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ReorderableListView.builder(
            key: const ValueKey('part-list'),
            buildDefaultDragHandles: false,
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 24),
            itemCount: _e.units.length,
            onReorderItem: _move,
            footer: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  key: const ValueKey('part-add'),
                  onPressed: () async => _apply(await askForPart(context, clock: widget.clock)),
                  icon: const Icon(Symbols.add),
                  label: Text('Write a part'),
                ),
              ),
            ),
            itemBuilder: (context, at) {
              final u = _e.units[at];
              final note = u.manual ? tr('Your own part') : widget.noteTitles[u.noteId];
              final done = _isDone(u);
              return Row(key: ValueKey('part-${u.id}'), children: [
                Checkbox(
                  key: ValueKey('part-on-${u.id}'),
                  value: u.included,
                  onChanged: (v) => _apply(UnitEdit.set(NoteRepository.newId(), _now(widget.clock), u.id, included: v ?? true)),
                ),
                Expanded(
                  child: InkWell(
                    onTap: () => _menu('change', u, at),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text.verbatim(u.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: u.included ? theme.textTheme.bodyLarge : theme.textTheme.bodyLarge?.copyWith(color: theme.disabledColor)),
                        Text.verbatim(
                          [?note, if (u.hasPages && !u.plain) pagesTitle(u.fromPage!, u.toPage!), trCount(u.learnMinutes, '{n} min', '{n} min'), _difficulty(u.difficulty), if (done) tr('Done')].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                      ]),
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  key: ValueKey('part-menu-${u.id}'),
                  tooltip: tr('More'),
                  onSelected: (v) => _menu(v, u, at),
                  itemBuilder: (_) => [
                    PopupMenuItem(key: const ValueKey('part-change'), value: 'change', child: Text('Change the part')),
                    if (canSplitUnit(u)) PopupMenuItem(key: const ValueKey('part-split'), value: 'split', child: Text('Split')),
                    if (_neighbour(at) case final other?)
                      PopupMenuItem(key: const ValueKey('part-merge'), value: 'merge', child: Text.verbatim(tr('Merge with "{part}"', {'part': other.title}), maxLines: 2, overflow: TextOverflow.ellipsis)),
                    if (at > 0) PopupMenuItem(key: const ValueKey('part-up'), value: 'up', child: Text('Move up')),
                    if (at < _e.units.length - 1) PopupMenuItem(key: const ValueKey('part-down'), value: 'down', child: Text('Move down')),
                    PopupMenuItem(key: const ValueKey('part-done'), value: 'done', child: Text(done ? 'Mark as not done' : 'Mark as done')),
                    if (u.manual) PopupMenuItem(key: const ValueKey('part-delete'), value: 'delete', child: Text('Delete')),
                  ],
                ),
                ReorderableDragStartListener(index: at, child: const Padding(padding: EdgeInsets.all(8), child: Icon(Symbols.drag_indicator))),
              ]);
            },
          ),
        ),
      ),
    );
  }
}
