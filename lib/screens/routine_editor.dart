import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/routine.dart';
import '../style/platform_dialog.dart';

/// Opens the list of the study routines, to change them and say which one is used.
Future<void> openRoutines(BuildContext context, RoutineRepository routines) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => RoutinesScreen(routines: routines)));

/// What a kind of step is called.
String stepName(StepKind kind) => switch (kind) {
      StepKind.overview => tr('Overview'),
      StepKind.warmup => tr('Warm-up'),
      StepKind.slides => tr('Slides'),
      StepKind.coach => tr('Coach'),
      StepKind.cards => tr('Flashcards'),
      StepKind.quiz => tr('Quiz'),
      StepKind.mistakes => tr('Mistakes'),
      StepKind.own => tr('Your own step'),
    };

/// What a kind of step does.
String stepExplanation(StepKind kind) => switch (kind) {
      StepKind.overview => tr('The parts of the session and their summaries'),
      StepKind.warmup => tr('A few quick questions before you read'),
      StepKind.slides => tr('The pages of each part'),
      StepKind.coach => tr('Walk through the pages with the AI coach'),
      StepKind.cards => tr('The cards that are due'),
      StepKind.quiz => tr('Questions on the parts of the session'),
      StepKind.mistakes => tr('Lines of maths you got wrong before'),
      StepKind.own => tr('A text of your own, such as "take a break"'),
    };

IconData _stepIcon(StepKind kind) => switch (kind) {
      StepKind.overview => Symbols.summarize,
      StepKind.warmup => Symbols.lightbulb,
      StepKind.slides => Symbols.slideshow,
      StepKind.coach => Symbols.co_present,
      StepKind.cards => Symbols.style,
      StepKind.quiz => Symbols.quiz,
      StepKind.mistakes => Symbols.rule,
      StepKind.own => Symbols.edit_note,
    };

/// Whether a built-in routine is not as it was.
bool _changed(Routine r) => r.builtIn && jsonEncode(r.toData()) != jsonEncode(Routine.builtInOf(r.id)!.toData());

/// The name to keep for [r] when the person typed [typed]: a built-in routine that has its own name keeps none, so that it stays in the language in use.
String _nameToKeep(Routine r, String typed) {
  final name = typed.trim();
  return r.builtIn && name == Routine.builtInOf(r.id)!.title ? '' : name;
}

class RoutinesScreen extends StatefulWidget {
  final RoutineRepository routines;

  const RoutinesScreen({super.key, required this.routines});

  @override
  State<RoutinesScreen> createState() => _RoutinesScreenState();
}

class _RoutinesScreenState extends State<RoutinesScreen> {
  List<Routine>? _all;
  String _default = Routine.guided;
  StreamSubscription<void>? _sub;
  int _runs = 0;

  RoutineRepository get _routines => widget.routines;

  @override
  void initState() {
    super.initState();
    _sub = _routines.changes.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final run = ++_runs;
    final all = await _routines.all();
    // (the one that is used: a default that was deleted is not it any more)
    final used = (await _routines.resolve()).id;
    if (mounted && run == _runs) {
      setState(() {
        _all = all;
        _default = used;
      });
    }
  }

  Future<void> _open(Routine r) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => RoutineEditor(routines: _routines, routine: r)));

  Future<void> _new() async {
    final name = await _askName(context, title: tr('New routine'), confirm: tr('Create'));
    if (name == null) return;
    final r = await _routines.create(name, from: const Routine(id: '', steps: []));
    if (mounted) await _open(r);
  }

  Future<void> _menu(String what, Routine r) async {
    switch (what) {
      case 'default':
        await _routines.setDefault(r.id);
      case 'duplicate':
        await _routines.create(tr('{name} (copy)', {'name': r.title}), from: r);
      case 'rename':
        final name = await _askName(context, title: tr('Rename'), confirm: tr('Rename'), initial: r.title);
        if (name != null) await _routines.save(r.copyWith(name: _nameToKeep(r, name)));
      case 'reset':
        if (await _confirm(tr('Reset "{name}" to how it was?', {'name': r.title}), tr('Your changes to this routine are undone on all your devices.'), tr('Reset'))) await _routines.delete(r.id);
      case 'delete':
        if (await _confirm(tr('Delete the routine "{name}"?', {'name': r.title}), tr('The routine is deleted on all your devices.'), tr('Delete'))) await _routines.delete(r.id);
    }
  }

  Future<bool> _confirm(String title, String explain, String confirm) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => PlatformAlertDialog(
          scrollable: true,
          title: Text.verbatim(title),
          content: Text.verbatim(explain),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancel')),
            FilledButton(key: const ValueKey('routine-confirm'), onPressed: () => Navigator.pop(context, true), child: Text.verbatim(confirm)),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) {
    final all = _all;
    return Scaffold(
      appBar: AppBar(title: Text('Routines')),
      body: all == null
          ? const SizedBox.shrink()
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: ListView(key: const ValueKey('routine-list'), padding: const EdgeInsets.fromLTRB(8, 8, 8, 24), children: [
                  Padding(padding: const EdgeInsets.fromLTRB(8, 4, 8, 8), child: Text('A routine says in which steps a study session is gone through.')),
                  for (final r in all) _row(context, r),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: OutlinedButton.icon(key: const ValueKey('routine-new'), onPressed: _new, icon: const Icon(Symbols.add), label: Text('New routine')),
                    ),
                  ),
                ]),
              ),
            ),
    );
  }

  Widget _row(BuildContext context, Routine r) {
    final theme = Theme.of(context);
    final used = r.id == _default;
    return Card(
      key: ValueKey('routine-${r.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        onTap: () => _open(r),
        title: Text.verbatim(r.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text.verbatim(r.steps.isEmpty ? tr('No steps') : r.steps.map((s) => stepName(s.kind)).join(', '), maxLines: 3, overflow: TextOverflow.ellipsis),
          if (used)
            Padding(
              key: ValueKey('routine-is-default-${r.id}'),
              padding: const EdgeInsets.only(top: 4),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Symbols.check_circle, size: 16, color: theme.colorScheme.primary),
                const SizedBox(width: 4),
                Flexible(child: Text('Default', style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.primary))),
              ]),
            ),
        ]),
        trailing: PopupMenuButton<String>(
          key: ValueKey('routine-menu-${r.id}'),
          tooltip: tr('More'),
          onSelected: (v) => _menu(v, r),
          itemBuilder: (_) => [
            if (!used) PopupMenuItem(key: const ValueKey('routine-set-default'), value: 'default', child: Text('Set as default')),
            PopupMenuItem(key: const ValueKey('routine-duplicate'), value: 'duplicate', child: Text('Duplicate')),
            PopupMenuItem(key: const ValueKey('routine-rename'), value: 'rename', child: Text('Rename')),
            if (_changed(r)) PopupMenuItem(key: const ValueKey('routine-reset'), value: 'reset', child: Text('Reset')),
            if (!r.builtIn) PopupMenuItem(key: const ValueKey('routine-delete'), value: 'delete', child: Text('Delete')),
          ],
        ),
      ),
    );
  }
}

Future<String?> _askName(BuildContext context, {required String title, required String confirm, String initial = ''}) =>
    showDialog<String>(context: context, builder: (_) => _NameDialog(title: title, confirm: confirm, initial: initial));

class _NameDialog extends StatefulWidget {
  final String title, confirm, initial;

  const _NameDialog({required this.title, required this.confirm, required this.initial});

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = _name.text.trim();
    return PlatformAlertDialog(
      scrollable: true,
      title: Text.verbatim(widget.title),
      content: TextField(
        key: const ValueKey('routine-name'),
        controller: _name,
        autofocus: true,
        decoration: InputDecoration(labelText: tr('Name')),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => name.isEmpty ? null : Navigator.pop(context, name),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancel')),
        FilledButton(key: const ValueKey('routine-name-confirm'), onPressed: name.isEmpty ? null : () => Navigator.pop(context, name), child: Text.verbatim(widget.confirm)),
      ],
    );
  }
}

/// One routine: its name, whether it goes part by part, and its steps. Every change is saved as it is made.
class RoutineEditor extends StatefulWidget {
  final RoutineRepository routines;
  final Routine routine;

  const RoutineEditor({super.key, required this.routines, required this.routine});

  @override
  State<RoutineEditor> createState() => _RoutineEditorState();
}

class _RoutineEditorState extends State<RoutineEditor> {
  late Routine _r = widget.routine;
  late final _name = TextEditingController(text: widget.routine.title);

  /// A key for each step, which goes with it when it is moved (a step has no id of its own).
  late final List<int> _keys = [for (var i = 0; i < widget.routine.steps.length; i++) i];
  late int _nextKey = _keys.length;

  /// The writes, one after the other, so that the last change is what stays.
  Future<void> _writing = Future.value();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save(Routine r) {
    setState(() => _r = r);
    _writing = _writing.then((_) => widget.routines.save(r)).catchError((Object e) => debugPrint('routine not saved: $e'));
  }

  void _setStep(int at, RoutineStep step) => _save(_r.copyWith(steps: [..._r.steps]..[at] = step));

  void _move(int from, int to) {
    if (to < 0 || to >= _r.steps.length || from == to) return;
    final steps = [..._r.steps];
    steps.insert(to, steps.removeAt(from));
    _keys.insert(to, _keys.removeAt(from));
    _save(_r.copyWith(steps: steps));
  }

  void _remove(int at) {
    _keys.removeAt(at);
    _save(_r.copyWith(steps: [..._r.steps]..removeAt(at)));
  }

  Future<void> _add() async {
    final kind = await showDialog<StepKind>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('Add a step'),
        children: [
          for (final k in StepKind.values)
            ListTile(
              key: ValueKey('routine-add-${k.name}'),
              leading: Icon(_stepIcon(k)),
              title: Text.verbatim(stepName(k)),
              subtitle: Text.verbatim(stepExplanation(k)),
              onTap: () => Navigator.pop(context, k),
            ),
        ],
      ),
    );
    if (kind == null || !mounted || _r.steps.length >= maxSteps) return;
    _keys.add(_nextKey++);
    _save(_r.copyWith(steps: [..._r.steps, RoutineStep(kind)]));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Routine')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ReorderableListView.builder(
            key: const ValueKey('routine-steps'),
            buildDefaultDragHandles: false,
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 24),
            itemCount: _r.steps.length,
            onReorderItem: _move,
            header: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: TextField(
                    key: const ValueKey('routine-title'),
                    controller: _name,
                    decoration: InputDecoration(labelText: tr('Name')),
                    onChanged: (v) => _save(_r.copyWith(name: _nameToKeep(_r, v))),
                  ),
                ),
                SwitchListTile.adaptive(
                  key: const ValueKey('routine-by-part'),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  title: Text('Go through it part by part'),
                  subtitle: Text.verbatim(_r.byPart ? tr('All steps for one part, then for the next') : tr('Each step for all parts, then the next step')),
                  value: _r.byPart,
                  onChanged: (v) => _save(_r.copyWith(byPart: v)),
                ),
              ]),
            ),
            footer: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (_r.steps.isEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('No steps')),
                OutlinedButton.icon(key: const ValueKey('routine-add-step'), onPressed: _r.steps.length < maxSteps ? _add : null, icon: const Icon(Symbols.add), label: Text('Add a step')),
              ]),
            ),
            itemBuilder: _step,
          ),
        ),
      ),
    );
  }

  Widget _step(BuildContext context, int at) {
    final theme = Theme.of(context);
    final step = _r.steps[at];
    return Card(
      key: ValueKey('step-${_keys[at]}'),
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(_stepIcon(step.kind), size: 20),
            const SizedBox(width: 10),
            Expanded(child: Text.verbatim(stepName(step.kind), key: ValueKey('step-title-$at'), style: theme.textTheme.titleSmall)),
            PopupMenuButton<String>(
              key: ValueKey('step-menu-$at'),
              tooltip: tr('More'),
              onSelected: (v) => switch (v) {
                'up' => _move(at, at - 1),
                'down' => _move(at, at + 1),
                _ => _remove(at),
              },
              itemBuilder: (_) => [
                if (at > 0) PopupMenuItem(key: const ValueKey('step-up'), value: 'up', child: Text('Move up')),
                if (at < _r.steps.length - 1) PopupMenuItem(key: const ValueKey('step-down'), value: 'down', child: Text('Move down')),
                PopupMenuItem(key: const ValueKey('step-remove'), value: 'remove', child: Text('Remove')),
              ],
            ),
            ReorderableDragStartListener(index: at, child: const Padding(padding: EdgeInsets.all(8), child: Icon(Symbols.drag_indicator))),
          ]),
          Padding(padding: const EdgeInsets.only(right: 8), child: Text.verbatim(stepExplanation(step.kind), style: theme.textTheme.bodySmall)),
          ..._settings(at, step),
        ]),
      ),
    );
  }

  List<Widget> _settings(int at, RoutineStep step) {
    Widget choice(String key, String label, bool selected, VoidCallback onSelected) => ChoiceChip(key: ValueKey('$key-$at'), label: Text.verbatim(label), selected: selected, onSelected: (_) => onSelected());
    Widget chips(List<Widget> children) => Padding(padding: const EdgeInsets.only(top: 8), child: Wrap(spacing: 6, runSpacing: 4, children: children));
    Widget count() => Row(children: [
          Expanded(child: Text('Number of questions')),
          IconButton(key: ValueKey('step-less-$at'), tooltip: tr('Fewer questions'), icon: const Icon(Symbols.remove), onPressed: step.count > 1 ? () => _setStep(at, step.copyWith(count: step.count - 1)) : null),
          Text.verbatim('${step.count}', key: ValueKey('step-count-$at')),
          IconButton(key: ValueKey('step-more-$at'), tooltip: tr('More questions'), icon: const Icon(Symbols.add), onPressed: step.count < maxQuestions ? () => _setStep(at, step.copyWith(count: step.count + 1)) : null),
        ]);
    return switch (step.kind) {
      StepKind.overview || StepKind.slides || StepKind.coach || StepKind.mistakes => const [],
      StepKind.warmup => [
          count(),
          chips([
            for (final f in WarmupFrom.values)
              choice(
                  'step-from-${f.name}',
                  switch (f) { WarmupFrom.today => tr("Today's content"), WarmupFrom.earlier => tr('Earlier sessions'), WarmupFrom.both => tr('Both') },
                  step.from == f,
                  () => _setStep(at, step.copyWith(from: f))),
          ]),
        ],
      StepKind.cards => [
          chips([
            choice('step-all-due', tr('All that are due'), !step.todayOnly, () => _setStep(at, step.copyWith(todayOnly: false))),
            choice('step-today-only', tr("Only today's parts"), step.todayOnly, () => _setStep(at, step.copyWith(todayOnly: true))),
          ]),
        ],
      StepKind.quiz => [
          count(),
          SwitchListTile.adaptive(
            key: ValueKey('step-again-$at'),
            contentPadding: const EdgeInsets.only(right: 8),
            title: Text('Ask the warm-up questions again'),
            value: step.again,
            onChanged: (v) => _setStep(at, step.copyWith(again: v)),
          ),
        ],
      StepKind.own => [
          Padding(
            padding: const EdgeInsets.only(top: 8, right: 8),
            child: TextFormField(
              key: ValueKey('step-text-$at'),
              initialValue: step.text,
              minLines: 1,
              maxLines: 6,
              maxLength: 2000,
              decoration: InputDecoration(labelText: tr('What to do'), counterText: ''),
              onChanged: (v) => _setStep(at, _r.steps[at].copyWith(text: v)),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 8, right: 8),
            child: TextFormField(
              key: ValueKey('step-minutes-$at'),
              initialValue: '${step.minutes}',
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: tr('Minutes')),
              onChanged: (v) {
                final min = int.tryParse(v.trim());
                if (min != null && min >= 1 && min <= 240) _setStep(at, _r.steps[at].copyWith(minutes: min));
              },
            ),
          ),
        ],
    };
  }
}
