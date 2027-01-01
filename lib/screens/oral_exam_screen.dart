import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/ai_service.dart';
import '../ai/text_provider.dart';
import '../app/app_services.dart' show AppScope;
import '../data/audio_repository.dart';
import '../data/card_repository.dart';
import '../data/note_repository.dart';
import '../data/repo_changes.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/ai_role.dart';
import '../review/mastery_repository.dart';
import '../review/mastery_service.dart';
import '../review/oral_exam.dart';
import '../review/quiz_generate.dart' show QuizModel;
import '../speech/mic_recorder.dart';
import '../speech/speech_to_text.dart';
import '../style/paper_tokens.dart';
import '../style/platform_dialog.dart';
import '../util/user_message.dart';
import 'quiz_editor.dart' show QuizPage, QuizText;
import 'speak_answer.dart';

/// What an oral exam works with. [model] null: the person marks. [sendsTo]: where the words would go, when they leave the device.
class OralExamHost {
  final NoteRepository repository;
  final CardRepository? cards;
  final MasteryRepository? mastery;
  final AudioRepository? audio;
  final QuizModel? model;
  final String? sendsTo;
  final SpeechToText? speech;
  final MicRecorder Function()? mic;
  final AiRole Function(String noteId)? roleOf;
  final DateTime Function()? clock;

  /// Opens a note at a page; null: no links.
  final void Function(String noteId, int? page)? onOpenNote;

  const OralExamHost({required this.repository, this.cards, this.mastery, this.audio, this.model, this.sendsTo, this.speech, this.mic, this.roleOf, this.clock, this.onOpenNote});

  /// The host of the app: its model where the AI is on and ready, its cards and log, and the part the assistant has in each course.
  static Future<OralExamHost> of(BuildContext context, {required NoteRepository repository, CardRepository? cards, MasteryRepository? mastery, void Function(String, int?)? onOpenNote}) async {
    final app = AppScope.maybeOf(context);
    final provider = app?.aiSwitch?.enabled == false ? null : app?.ai?.provider;
    final ready = provider != null && provider.state == ProviderState.ready;
    final offDevice = provider is OffDevice && (provider as OffDevice).sendsOffDevice ? (provider as OffDevice).destination : null;
    final courses = app?.courses?.courses.keys.toSet() ?? const <String>{};
    // (the app's own, which knows what was chosen a moment ago; read from the settings where there is none)
    final shared = app?.aiRoles;
    final roles = shared ?? AiRoleRepository(repository.settings);
    if (shared == null) await roles.load();
    final parents = {for (final f in await repository.listFolders()) f.id: f.parentId};
    final folders = {for (final n in await repository.listNotes()) n.id: n.folderId};
    final of = {for (final e in folders.entries) e.key: roles.roleIn(e.value, parents, courses)};
    if (shared == null) roles.dispose();
    return OralExamHost(
      repository: repository,
      cards: cards ?? app?.cards,
      mastery: mastery ?? app?.mastery,
      audio: app?.audio,
      model: ready ? (p, {maxTokens = 900, cancel}) => AiService.completeWhole(provider, p, maxTokens: maxTokens, cancel: cancel) : null,
      sendsTo: offDevice,
      speech: app?.speech,
      roleOf: (id) => of[id] ?? AiRole.youFirst,
      onOpenNote: onOpenNote,
    );
  }
}

/// Chooses the notes and the minutes, then takes the exam, then says how it went.
class OralExamScreen extends StatefulWidget {
  final OralExamHost host;

  /// The notes to choose from, id and title, in their order; all chosen to begin with.
  final List<({String id, String title})> notes;

  /// Of a note only these pages (zero-based, inclusive): the parts of a study plan.
  final Map<String, List<(int, int)>> pages;
  final int minutes;

  const OralExamScreen({super.key, required this.host, required this.notes, this.pages = const {}, this.minutes = 10});

  @override
  State<OralExamScreen> createState() => _OralExamScreenState();
}

class _OralExamScreenState extends State<OralExamScreen> {
  // (of a whole library the person picks; a course or a plan is all meant)
  late final Set<String> _chosen = {if (widget.notes.length <= 12) for (final n in widget.notes) n.id};
  late int _minutes = widget.minutes;
  OralExam? _exam;
  bool _starting = false;
  String? _problem;
  Timer? _tick;
  StreamSubscription<RepoChange>? _changes;
  final _field = TextEditingController();
  int _fieldFor = -1, _answersSeen = 0;
  int? _made;

  OralExamHost get host => widget.host;

  @override
  void initState() {
    super.initState();
    // (a note locked while its question is on the screen)
    _changes = RepoChanges.shared.stream.where((c) => c.kind == RepoKind.note).listen((_) => unawaited(_exam?.recheck()));
  }

  @override
  void dispose() {
    _changes?.cancel();
    _tick?.cancel();
    _exam?.removeListener(_changed);
    _exam?.dispose();
    _field.dispose();
    super.dispose();
  }

  void _changed() {
    final exam = _exam!;
    if (!exam.over && (exam.index != _fieldFor || exam.current.answers.length != _answersSeen)) {
      _fieldFor = exam.index;
      _answersSeen = exam.current.answers.length;
      _field.clear();
    }
    setState(() {});
  }

  /// The words leave the device only after the person says so; without their yes the exam goes on without the model.
  Future<bool> _maySend(String destination) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => PlatformAlertDialog(
          title: const Text('Send to the AI service?'),
          content: Text.verbatim(tr('The words of the pages asked about and of your answers go to {destination}, to write and mark the questions. Sound never leaves this device.', {'destination': destination})),
          actions: [
            TextButton(key: const ValueKey('oral-without-ai'), onPressed: () => Navigator.pop(context, false), child: const Text('Without AI')),
            FilledButton(key: const ValueKey('oral-send'), onPressed: () => Navigator.pop(context, true), child: const Text('Send')),
          ],
        ),
      ) ??
      false;

  Future<void> _start() async {
    setState(() {
      _starting = true;
      _problem = null;
    });
    try {
      final titles = {for (final n in widget.notes) n.id: n.title};
      final places = await oralPlaces(host.repository, [for (final n in widget.notes) if (_chosen.contains(n.id)) n.id], titles, pages: widget.pages);
      final cards = await host.cards?.all() ?? const <ReviewCard>[];
      final mastery = MasteryService(cards: host.cards, log: host.mastery);
      await mastery.refresh();
      final index = mastery.index;
      mastery.dispose();
      if (!mounted) return;
      var model = host.model;
      if (model != null && host.sendsTo != null && !await _maySend(host.sendsTo!)) model = null;
      if (!mounted) return;
      final questions = pickQuestions(places, cards, index, (host.clock ?? DateTime.now)(), questionsFor(_minutes), model: model != null);
      if (questions.isEmpty) {
        setState(() {
          _starting = false;
          _problem = tr('There is nothing to ask about in these notes yet. Headings, definitions and flashcards give questions.');
        });
        return;
      }
      final exam = OralExam(questions,
          minutes: _minutes,
          model: model,
          log: oralLog(host.repository, host.mastery),
          roleOf: host.roleOf,
          readable: (id) async => await host.repository.noteExists(id) && await host.repository.locks.lockModeOf(id) == 0,
          now: host.clock);
      exam.addListener(_changed);
      _tick = Timer.periodic(const Duration(seconds: 10), (_) => setState(() {}));
      setState(() {
        _exam = exam;
        _starting = false;
      });
      await exam.prepare();
    } catch (e) {
      if (mounted) {
        setState(() {
          _starting = false;
          _problem = userMessage(e);
        });
      }
    }
  }

  Future<void> _keepSound(String noteId, Uint8List audio, Duration length) async {
    final now = (host.clock ?? DateTime.now)();
    String two(int n) => n.toString().padLeft(2, '0');
    try {
      // (nothing is added to a note locked in the meantime)
      if (await host.repository.locks.lockModeOf(noteId) != 0) return;
      await host.audio?.add(noteId, audio, title: tr('Oral answer {date}', {'date': '${now.year}-${two(now.month)}-${two(now.day)} ${two(now.hour)}:${two(now.minute)}'}), duration: length);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(userMessage(e))));
    }
  }

  TextStyle? get _quiet => Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);

  String _where(OralPlace p) => p.page == null ? p.noteTitle : tr('{title}, page {n}', {'title': p.noteTitle, 'n': p.page! + 1});

  @override
  Widget build(BuildContext context) {
    final exam = _exam;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Oral exam'),
        actions: [
          if (exam != null && !exam.over) TextButton(key: const ValueKey('oral-end'), onPressed: () => unawaited(exam.end()), child: const Text('End')),
        ],
      ),
      body: SafeArea(child: exam == null ? _setup() : (exam.over ? _summary(exam) : _question(exam))),
    );
  }

  Widget _setup() => QuizPage(children: [
        const Text('Questions about the places you know least come first. Answer aloud or in writing.'),
        const SizedBox(height: Paper.gapM),
        for (final n in widget.notes)
          CheckboxListTile.adaptive(
            key: ValueKey('oral-note-${n.id}'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _chosen.contains(n.id),
            onChanged: (v) => setState(() => v == true ? _chosen.add(n.id) : _chosen.remove(n.id)),
            title: Text.verbatim(n.title),
          ),
        const SizedBox(height: Paper.gapM),
        const Text('Minutes'),
        Wrap(spacing: Paper.gapM, children: [
          for (final m in {5, 10, 20, 30, widget.minutes}.toList()..sort())
            ChoiceChip(key: ValueKey('oral-minutes-$m'), label: Text.verbatim('$m'), selected: _minutes == m, onSelected: (_) => setState(() => _minutes = m)),
        ]),
        const SizedBox(height: Paper.gapM),
        if (host.model == null) Text('No AI model is ready: you compare your answers with the page and mark yourself.', style: _quiet),
        if (_problem != null) Text.verbatim(_problem!, key: const ValueKey('oral-problem'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
        const SizedBox(height: Paper.gapM),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.icon(
              key: const ValueKey('oral-start'), onPressed: _starting || _chosen.isEmpty ? null : () => unawaited(_start()), icon: const Icon(Symbols.play_arrow), label: const Text('Start')),
        ),
      ]);

  Widget _points(List<OralPoint> points, OralPlace place) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final p in points)
          Padding(
            padding: const EdgeInsets.only(bottom: Paper.gapS),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(
                switch (p.state) { PointState.said => Symbols.check_circle, PointState.half => Symbols.contrast, PointState.missing => Symbols.circle },
                size: 18,
                semanticLabel: switch (p.state) { PointState.said => tr('Said'), PointState.half => tr('Half right'), PointState.missing => tr('Missing') },
              ),
              const SizedBox(width: Paper.gapS),
              Expanded(
                child: Text.verbatim(switch (p.state) {
                  PointState.said => tr('Said: {point}', {'point': p.text}),
                  PointState.half => tr('Half right: {point}', {'point': p.text}),
                  PointState.missing => tr('Missing: {point}', {'point': p.text}),
                }),
              ),
            ]),
          ),
        if (points.any((p) => p.state != PointState.said)) _link(place),
      ]);

  Widget _link(OralPlace place) => host.onOpenNote == null
      ? Text.verbatim(_where(place), style: _quiet)
      : Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(onPressed: () => host.onOpenNote!(place.noteId, place.page), icon: const Icon(Symbols.description, size: 18), label: Text.verbatim(_where(place))),
        );

  Widget _boxed(String label, String text, {Key? key}) => Container(
        key: key,
        margin: const EdgeInsets.only(top: Paper.gapM),
        padding: const EdgeInsets.all(Paper.gapM),
        decoration: BoxDecoration(border: Border.all(color: Theme.of(context).colorScheme.outlineVariant), borderRadius: BorderRadius.circular(Paper.radius)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text.verbatim(label, style: _quiet), QuizText(text)]),
      );

  Widget _question(OralExam exam) {
    final item = exam.current, q = item.question;
    final minutes = (exam.left.inSeconds / 60).ceil();
    final open = !item.answered || (item.followUpOpen && !item.selfCheck);
    final last = exam.index + 1 >= exam.items.length || exam.left == Duration.zero;
    return QuizPage(children: [
      Text.verbatim(tr('Question {n} of {total}', {'n': exam.index + 1, 'total': exam.items.length}) + (minutes > 0 ? ' · ${tr('{n} min left', {'n': minutes})}' : ' · ${tr('time is up')}'),
          key: const ValueKey('oral-position'), style: _quiet),
      const SizedBox(height: Paper.gapM),
      if (item.locked) ...[
        const Text('This question is left out: its note was locked.', key: ValueKey('oral-locked')),
        const SizedBox(height: Paper.gapL),
        Align(alignment: AlignmentDirectional.centerEnd, child: OutlinedButton(key: const ValueKey('oral-next'), onPressed: () => unawaited(exam.next()), child: Text(last ? 'Finish' : 'Next question'))),
      ] else if (!exam.ready)
        const Center(child: CircularProgressIndicator.adaptive())
      else ...[
        KeyedSubtree(key: const ValueKey('oral-prompt'), child: QuizText(q.prompt)),
        if (exam.offersExample)
          Align(alignment: AlignmentDirectional.centerStart, child: TextButton(key: const ValueKey('oral-example'), onPressed: () => unawaited(exam.showExample()), child: const Text('Show an example answer first'))),
        if (item.exampleShown && !item.selfCheck) _boxed(tr('Example answer'), exam.example, key: const ValueKey('oral-example-text')),
        for (final (i, a) in item.answers.indexed)
          if (a.isNotEmpty) _boxed(i == 0 ? tr('Your answer') : tr('Follow-up {n}: {question}', {'n': i, 'question': item.followUps[i - 1]}), a),
        if (item.points.isNotEmpty) Padding(padding: const EdgeInsets.only(top: Paper.gapM), child: _points(item.points, q.place)),
        if (item.followUpOpen && !exam.busy) _boxed(tr('Follow-up {n} of {total}', {'n': item.followUps.length, 'total': maxFollowUps}), item.followUps.last, key: const ValueKey('oral-follow-up')),
        if (exam.problem != null) Text.verbatim(exam.problem!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        const SizedBox(height: Paper.gapM),
        if (exam.busy && exam.model != null)
          Wrap(spacing: Paper.gapM, crossAxisAlignment: WrapCrossAlignment.center, children: [
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
            Text('Marking...', style: _quiet),
            TextButton(key: const ValueKey('oral-stop'), onPressed: exam.stopMarking, child: const Text('Stop')),
          ])
        else if (item.selfCheck) ...[
          _boxed(tr('What the note says'), [if (q.expected.isNotEmpty) q.expected, q.place.text].join('\n\n'), key: const ValueKey('oral-page-text')),
          _link(q.place),
          const SizedBox(height: Paper.gapM),
          Wrap(spacing: Paper.gapM, runSpacing: Paper.gapS, children: [
            for (final (state, label) in [(PointState.said, tr('I was right')), (PointState.half, tr('Half right')), (PointState.missing, tr('I was wrong'))])
              ChoiceChip(key: ValueKey('oral-self-${state.name}'), label: Text.verbatim(label), selected: item.own == state, onSelected: (_) => exam.markOwn(state)),
          ]),
        ] else if (open) ...[
          TextField(
            key: const ValueKey('oral-field'),
            controller: _field,
            minLines: 2,
            maxLines: 8,
            decoration: InputDecoration(labelText: tr('Your answer'), border: const OutlineInputBorder()),
          ),
          const SizedBox(height: Paper.gapS),
          ListenableBuilder(
            listenable: _field,
            builder: (context, _) => Wrap(spacing: Paper.gapM, runSpacing: Paper.gapS, children: [
              SpeakButton(
                  field: _field, speech: host.speech, mic: host.mic, keep: host.audio == null ? null : (audio, length) => _keepSound(q.place.noteId, audio, length)),
              FilledButton(
                key: const ValueKey('oral-check'),
                onPressed: exam.model != null && _field.text.trim().isEmpty ? null : () => unawaited(exam.answer(_field.text)),
                child: Text(exam.model != null ? 'Check' : 'Compare with the note'),
              ),
            ]),
          ),
        ],
        const SizedBox(height: Paper.gapL),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: OutlinedButton(key: const ValueKey('oral-next'), onPressed: () => unawaited(exam.next()), child: Text(last ? 'Finish' : (item.answered ? 'Next question' : 'Skip'))),
        ),
        Text('Speech is written down on this device. The sound is deleted unless you keep it.', style: _quiet),
      ],
    ]);
  }

  Future<void> _makeCards(OralExam exam) async {
    final cards = host.cards;
    if (cards == null || _made != null) return;
    setState(() => _made = 0);
    var made = 0;
    for (final c in missedCards(exam.gone)) {
      if (!await host.repository.noteExists(c.noteId) || await host.repository.locks.lockModeOf(c.noteId) != 0) continue;
      await cards.createCard(c.noteId, c.front, c.back, page: c.page);
      made++;
    }
    if (mounted) setState(() => _made = made);
  }

  Widget _summary(OralExam exam) {
    final gone = exam.gone;
    final missed = missedCards(gone).length;
    return QuizPage(children: [
      Text.verbatim(trCount(gone.where((i) => i.answered).length, '{n} question answered', '{n} questions answered'),
          key: const ValueKey('oral-summary'), style: Theme.of(context).textTheme.titleMedium),
      if (exam.leftOut > 0)
        Text.verbatim(trCount(exam.leftOut, '{n} question is left out: its note was locked.', '{n} questions are left out: their notes were locked.'), key: const ValueKey('oral-left-out'), style: _quiet),
      for (final item in gone) ...[
        const Divider(height: Paper.gapL * 2),
        QuizText(item.question.prompt),
        const SizedBox(height: Paper.gapS),
        if (!item.answered)
          Text('The example answer was shown and no answer given.', style: _quiet)
        else if (item.points.isNotEmpty)
          _points(item.points, item.question.place)
        else ...[
          Text(switch (item.own) { PointState.said => 'You marked it right.', PointState.half => 'You marked it half right.', PointState.missing => 'You marked it wrong.', null => 'It was not marked.' }, style: _quiet),
          if (item.own != PointState.said) _link(item.question.place),
        ],
      ],
      const SizedBox(height: Paper.gapL),
      if (missed > 0 && host.cards != null)
        _made == null || _made == 0
            ? Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                    key: const ValueKey('oral-make-cards'),
                    onPressed: _made == null ? () => unawaited(_makeCards(exam)) : null,
                    icon: const Icon(Symbols.style, size: 18),
                    label: Text.verbatim(trCount(missed, 'Make a card of what was missed', 'Make {n} cards of what was missed'))),
              )
            : Text.verbatim(trCount(_made!, '{n} card made', '{n} cards made'), key: const ValueKey('oral-cards-made')),
    ]);
  }
}
