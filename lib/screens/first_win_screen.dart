import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/flashcards.dart' show Flashcard;
import '../algebra/checker.dart';
import '../data/card_repository.dart';
import '../data/note_repository.dart';
import '../features/feature.dart';
import '../ink/ink_recognizer.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../templates/first_win.dart';
import '../widgets/needs_model.dart';
import '../widgets/paper.dart';

/// What the first wins need from the app: the settings of the tools and uses, the notes and cards, the models a step may need, and the
/// ways to open a note and the learning hub.
class FirstWinDeps {
  final FeatureSettings features;
  final NoteRepository repository;
  final CardRepository? cards;

  /// The models of the steps done by hand on the page; null: the app has none of them.
  final DownloadableModel? handwriting, math;
  final ValueChanged<String> onOpenNote;
  final VoidCallback? onOpenLearning;

  const FirstWinDeps({required this.features, required this.repository, required this.onOpenNote, this.cards, this.handwriting, this.math, this.onOpenLearning});

  FirstWinStore get store => FirstWinStore(repository.settings);
}

/// Opens the steps of [area]'s first win (the example note is made the first time).
Future<void> openFirstWin(BuildContext context, FirstWinDeps deps, UseArea area) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => FirstWinScreen(deps: deps, area: area)));

/// The card on the notes page that offers the first win of a use the person chose, until it is finished or skipped.
class FirstWinOffer extends StatefulWidget {
  final FirstWinDeps deps;

  const FirstWinOffer({super.key, required this.deps});

  @override
  State<FirstWinOffer> createState() => _FirstWinOfferState();
}

class _FirstWinOfferState extends State<FirstWinOffer> {
  UseArea? _area;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final area = await widget.deps.store.nextOffer(widget.deps.features.areas);
      final started = area != null && await widget.deps.store.noteOf(area) != null;
      if (mounted) {
        setState(() {
          _area = area;
          _started = started;
        });
      }
    } catch (_) {
      // (nothing is offered when the settings cannot be read)
    }
  }

  @override
  Widget build(BuildContext context) {
    final area = _area;
    if (area == null) return const SizedBox.shrink();
    final win = firstWinFor(area);
    final theme = Theme.of(context);
    return Card(
      key: const ValueKey('first-win-offer'),
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(area.icon, color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.verbatim(win.noteTitle, style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text.verbatim(win.intro, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                FilledButton(
                  key: const ValueKey('first-win-start'),
                  onPressed: () async {
                    await openFirstWin(context, widget.deps, area);
                    if (mounted) _load();
                  },
                  child: Text.verbatim(tr(_started ? 'Continue' : 'Show me')),
                ),
                TextButton(
                  key: const ValueKey('first-win-skip'),
                  onPressed: () async {
                    await widget.deps.store.markDone(area);
                    if (mounted) _load();
                  },
                  child: Text.verbatim(tr('Skip')),
                ),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// The steps of one first win, with the example note made for the use. It can be left at any time and found again under Help.
class FirstWinScreen extends StatefulWidget {
  final FirstWinDeps deps;
  final UseArea area;

  const FirstWinScreen({super.key, required this.deps, required this.area});

  @override
  State<FirstWinScreen> createState() => _FirstWinScreenState();
}

class _FirstWinScreenState extends State<FirstWinScreen> {
  late final FirstWin _win = firstWinFor(widget.area);
  String? _noteId;
  Set<String> _ticked = {};
  List<(String, Verdict)>? _marks;

  FirstWinDeps get _deps => widget.deps;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  /// The example note: made the first time, found again after that (made again if it was deleted).
  Future<void> _prepare() async {
    final store = _deps.store;
    var id = await store.noteOf(widget.area);
    if (id == null || await _deps.repository.loadNote(id) == null) {
      id = await _deps.repository.createNote(title: _win.noteTitle);
      final note = (await _deps.repository.loadNote(id))!;
      fillFirstWinNote(note, _win);
      await _deps.repository.saveNote(note);
      await store.keepNote(widget.area, id);
    }
    final ticked = await store.stepsDone(widget.area);
    if (mounted) {
      setState(() {
        _noteId = id;
        _ticked = ticked;
      });
    }
  }

  Future<void> _tick(FirstWinStep step) async {
    await _deps.store.tick(widget.area, step.id);
    if (mounted) setState(() => _ticked = {..._ticked, step.id});
  }

  /// The line the person wrote under "Your line" (the example if they did not change it).
  Future<String> _line() async {
    final note = _noteId == null ? null : await _deps.repository.loadNote(_noteId!);
    final quote = RegExp(r'^> (.+)$', multiLine: true).allMatches(note?.documentText ?? '').map((m) => m.group(1)!.trim()).where((l) => l.isNotEmpty);
    return quote.firstOrNull ?? _win.exampleLine ?? '';
  }

  Future<void> _run(FirstWinStep step) async {
    final id = _noteId;
    if (id == null) return;
    switch (step.action) {
      case FirstWinAction.openNote:
        await _tick(step);
        if (!mounted) return;
        Navigator.of(context).pop();
        _deps.onOpenNote(id);
      case FirstWinAction.favourite:
        await _deps.repository.setFavorite(id, true);
        await _tick(step);
      case FirstWinAction.makeCard:
        final line = await _line();
        final split = RegExp(r'^(.+?)\s*(?::| = )\s*(.+)$').firstMatch(line);
        final card = split == null ? Flashcard(tr('What does your line say?'), line) : Flashcard(split.group(1)!, split.group(2)!);
        await _deps.cards!.addAll(id, [card]);
        await _tick(step);
      case FirstWinAction.review:
        await _tick(step);
        if (!mounted) return;
        Navigator.of(context).pop();
        _deps.onOpenLearning!();
      case FirstWinAction.checkExample:
        final checks = checkLines(firstWinSum);
        setState(() => _marks = [for (var i = 0; i < firstWinSum.length; i++) (firstWinSum[i], checks[i].verdict ?? Verdict.wrong)]);
        await _tick(step);
      case FirstWinAction.hint:
        await _tick(step);
    }
  }

  /// What the button of [step] says.
  String _button(FirstWinStep step) => tr(switch (step.action) {
        FirstWinAction.openNote => 'Open the note',
        FirstWinAction.favourite => 'Add to favourites',
        FirstWinAction.makeCard => 'Make the card',
        FirstWinAction.review => 'Open the learning hub',
        FirstWinAction.checkExample => 'Try it on the example',
        FirstWinAction.hint => 'I did this',
      });

  /// Whether the app can do what the step's button says here (no card store, or no way to the hub: the person ticks it instead).
  FirstWinAction _actionOf(FirstWinStep step) => switch (step.action) {
        FirstWinAction.makeCard when _deps.cards == null => FirstWinAction.hint,
        FirstWinAction.review when _deps.onOpenLearning == null => FirstWinAction.hint,
        _ => step.action,
      };

  DownloadableModel? _modelFor(FirstWinStep step) => switch (step.needs) {
        FirstWinNeeds.handwriting => _deps.handwriting,
        FirstWinNeeds.math => _deps.math,
        FirstWinNeeds.none => null,
      };

  String _needsMessage(FirstWinNeeds needs) => needs == FirstWinNeeds.math ? tr('Marking handwritten maths needs the formula model.') : tr('Reading handwriting needs the handwriting model.');

  Future<void> _finish() async {
    await _deps.store.markDone(widget.area);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text.verbatim(_win.noteTitle)),
      body: _noteId == null
          ? const Center(child: CircularProgressIndicator.adaptive())
          : ListView(
              key: const ValueKey('first-win-steps'),
              padding: const EdgeInsets.all(16),
              children: [
                Text.verbatim(_win.intro, style: theme.textTheme.bodyLarge),
                const SizedBox(height: 16),
                for (final (i, step) in _win.steps.indexed) ...[
                  _stepCard(theme, i, step),
                  const SizedBox(height: 12),
                ],
                const SizedBox(height: 8),
                Row(children: [
                  FilledButton(key: const ValueKey('first-win-finish'), onPressed: _finish, child: Text.verbatim(tr('Finish'))),
                  const SizedBox(width: 8),
                  TextButton(key: const ValueKey('first-win-skip-all'), onPressed: _finish, child: Text.verbatim(tr('Skip'))),
                ]),
                const SizedBox(height: 8),
                Text.verbatim(tr('You can find these steps again under Help in the settings.'), style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ],
            ),
    );
  }

  Widget _stepCard(ThemeData theme, int i, FirstWinStep step) {
    final done = _ticked.contains(step.id);
    final model = _modelFor(step);
    return Card(
      key: ValueKey('first-win-step-${step.id}'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(done ? Symbols.check_circle : Symbols.radio_button_unchecked, color: done ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(child: Text.verbatim('${i + 1}. ${step.title}', style: theme.textTheme.titleSmall)),
          ]),
          const SizedBox(height: 6),
          Text.verbatim(step.body),
          if (step.action == FirstWinAction.checkExample && _marks != null) ...[
            const SizedBox(height: 8),
            for (final (line, verdict) in _marks!)
              Text.verbatim(
                '$line    ${switch (verdict) { Verdict.right => '✓', Verdict.rounded => '≈', _ => '✗' }}',
                key: ValueKey('first-win-mark-$line'),
                style: theme.textTheme.bodyMedium?.copyWith(color: verdict == Verdict.wrong ? theme.colorScheme.error : null),
              ),
          ],
          if (model != null) ...[
            const SizedBox(height: 8),
            NeedsModelCard(model: model, message: _needsMessage(step.needs)),
          ],
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              key: ValueKey('first-win-action-${step.id}'),
              onPressed: () => _run(FirstWinStep(step.id, step.title, step.body, _actionOf(step), needs: step.needs)),
              child: Text.verbatim(_button(FirstWinStep(step.id, step.title, step.body, _actionOf(step)))),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Settings, Help: the first wins of the uses, to do again or for the first time.
class FirstWinHelp extends StatelessWidget {
  final FirstWinDeps deps;

  const FirstWinHelp({super.key, required this.deps});

  @override
  Widget build(BuildContext context) {
    final chosen = deps.features.areas;
    final areas = [for (final a in UseArea.values) if (chosen.contains(a)) a, for (final a in UseArea.values) if (!chosen.contains(a)) a];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      PaperSection('Help'),
      ExpansionTile(
        key: const ValueKey('first-win-help'),
        tilePadding: EdgeInsets.zero,
        title: Text.verbatim(tr('First steps for your use')),
        subtitle: Text.verbatim(tr('A short example note and three steps for what you use Notation for.')),
        children: [
          for (final a in areas)
            ListTile(
              key: ValueKey('first-win-help-${a.name}'),
              contentPadding: EdgeInsets.zero,
              leading: Icon(a.icon),
              title: Text.verbatim(tr(a.title)),
              onTap: () => openFirstWin(context, deps, a),
            ),
        ],
      ),
    ]);
  }
}
