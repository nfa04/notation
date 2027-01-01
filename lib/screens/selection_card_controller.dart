import 'dart:async';

import 'package:flutter/foundation.dart';

import '../ai/ai_prompt.dart';
import '../ai/ai_service.dart';
import '../ai/ai_texts.dart';
import '../ai/selection_reading.dart';
import '../ai/text_provider.dart';
import '../ai/translation.dart' show translationPrompt;
import '../ink/ink_recognizer.dart' show DownloadableModel;
import '../l10n/language.dart';
import '../util/user_message.dart';
import 'lookup_panel.dart' show translateLanguages;
import 'selection_card_actions.dart';

/// What the card needs of the place the selection is in (the editor). A callback that is null is not offered.
class SelectionCardHost {
  /// Reads the selection now, when nothing of it is read yet (handwriting).
  final Future<SelectionReading> Function()? read;

  /// Reads selected handwriting as maths, one line for each row.
  final Future<List<String>> Function()? readMaths;

  /// A picture of just the selection (handwriting, a figure); only asked for when the model can see.
  final Future<AiImage?> Function()? picture;

  /// What the selection is part of: the note's title, the nearest heading, the text around it (see [aiContextFor]).
  final Future<String> Function()? background;

  /// Puts an answer in the note.
  final Future<void> Function(String text)? add;

  /// Puts a rewrite in the place of the selected text. Returns why not (the text changed meanwhile), or null.
  final Future<String?> Function(String text)? replace;

  /// Keeps a card; [reading] is what it is made from.
  final Future<void> Function(SelectionReading reading, String question, String answer)? keepCard;

  /// Makes cards of the picture of the selection (when there are no words to make one of).
  final VoidCallback? pictureCards;

  /// Opens the assistant with the selection quoted and what was said in the card.
  final void Function(SelectionReading reading, List<({String question, String answer})> said)? openChat;

  /// The person corrected the reading (of handwriting).
  final void Function(String text, {required bool maths})? corrected;

  /// The corrected line of a wrong step was shown.
  final VoidCallback? solutionShown;

  const SelectionCardHost({this.read, this.readMaths, this.picture, this.background, this.add, this.replace, this.keepCard, this.pictureCards, this.openChat, this.corrected, this.solutionShown});
}

/// The ways to write selected text again.
enum RewriteWay {
  shorter('Shorter'),
  clearer('Clearer'),
  fix('Fix mistakes');

  final String label;
  const RewriteWay(this.label);

  AiText get wording => switch (this) { shorter => AiTexts.rewriteShorter, clearer => AiTexts.rewriteClearer, fix => AiTexts.rewriteFix };
}

/// What was got for one action (kept while the card is open).
class CardAnswer {
  String text = '';
  String status = '';
  String? error;
  bool busy = false;

  /// The whole answer is there.
  bool done = false;

  /// Worked out by the app itself, not by a model.
  bool byApp = false;

  /// The model has to be downloaded first.
  bool needsDownload = false;

  /// The hints so far, when the answer is hints; [hintsReady] are the ones the app made, to be shown one at a time.
  final hints = <String>[];
  List<String>? hintsReady;

  /// Questions typed (or a quiz's answers) and what was said to each.
  final said = <({String question, String answer})>[];

  /// The quiz's question waits for an answer.
  bool awaiting = false;

  /// The prompt the answer was written to, for what follows it.
  AiPrompt? prompt;
}

/// The state of the card beside a selection: which action is shown, what was got for each, and the request that runs.
class SelectionCardController extends ChangeNotifier {
  final AiService? ai;
  final SelectionCardHost host;
  final bool cardsOn, checkOn, solveOn;

  /// Whether the selection is shapes or pictures rather than writing.
  final bool drawing;

  SelectionReading reading;
  CardActions actions;
  SelectionContent content;

  /// What is shown; null: only the field to ask in.
  CardAction? action;

  /// The card shows the making of a flashcard.
  bool makingCard = false;

  RewriteWay? way;
  String language;

  final _answers = <String, CardAnswer>{};
  AiCancel? _cancel;
  CardAnswer? _running;
  List<String>? _lines;
  Future<AiImage?>? _picture;
  Future<String>? _background;
  final _asked = <String>[];
  bool _disposed = false;

  SelectionCardController({
    required this.ai,
    required this.reading,
    required this.host,
    this.cardsOn = false,
    this.checkOn = true,
    this.solveOn = true,
    this.drawing = false,
    this.language = 'en',
  })  : content = contentOf(reading, drawing: drawing),
        actions = (primary: const [], more: const []) {
    _setActions();
  }

  bool get hasAi => ai != null && ai!.canSummarize;
  bool get small => ai?.smallModel ?? false;

  void _setActions() {
    content = contentOf(reading, drawing: drawing);
    actions = cardActions(content: content, ai: hasAi, small: small, checkOn: checkOn, solveOn: solveOn, cards: cardsOn, own: ai?.ownActions ?? const []);
  }

  String get _key => switch (action?.help) {
        null => 'ask',
        SelectionHelp.rewrite => 'rewrite-${way?.name}',
        SelectionHelp.translate => 'translate-$language',
        _ => action!.id,
      };

  CardAnswer get answer => _answers.putIfAbsent(_key, CardAnswer.new);

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  /// Shows [next] and asks for it, unless it was got already. A request for another one is cancelled.
  Future<void> show(CardAction? next) async {
    _stop();
    makingCard = false;
    action = next;
    notifyListeners();
    if (next == null || next.help == SelectionHelp.makeCards) {
      if (next != null) await showCardMaker();
      return;
    }
    if (next.help == SelectionHelp.rewrite && way == null) return; // (which way is chosen first)
    final a = answer;
    if (!a.done && !a.busy) await _run(a);
  }

  Future<void> rewrite(RewriteWay w) async {
    way = w;
    await show(action);
  }

  /// The person says what the handwriting says: everything is asked anew from that.
  Future<void> correct(String text) async {
    _stop();
    final maths = content == SelectionContent.maths;
    _lines = maths ? mathLines(text) : null;
    reading = SelectionReading(kind: reading.kind, text: text, latex: maths ? text : null, noteId: reading.noteId, page: reading.page, bounds: reading.bounds, strokeIds: reading.strokeIds);
    _setActions();
    _answers.clear();
    host.corrected?.call(text, maths: maths);
    await show(action);
  }

  Future<void> translateTo(String code) async {
    language = code;
    await show(action);
  }

  /// Asks again what failed.
  Future<void> retry() async {
    _stop();
    _answers.remove(_key);
    await show(action);
  }

  Future<void> download() async {
    final provider = ai?.provider;
    if (provider == null) return;
    final a = answer..needsDownload = false;
    a.busy = true;
    a.status = tr('Downloading the model...');
    notifyListeners();
    await provider.prepare();
    a.busy = false;
    a.status = '';
    if (provider.state != ProviderState.ready) {
      final problem = provider is DownloadableModel ? (provider as DownloadableModel).error : null;
      a.error = problem == null ? tr('The download did not finish.') : tr('The download failed: {error}', {'error': problem});
      notifyListeners();
      return;
    }
    if (_answers[_key] == a) await retry();
  }

  /// Cancels the running request; a half-written answer is dropped, so that it is asked for again.
  void _stop() {
    _cancel?.cancel();
    final running = _running;
    if (running != null && !running.done) _answers.removeWhere((_, a) => a == running && a.hints.isEmpty && a.said.isEmpty);
    running?.busy = false;
    _running = null;
    _cancel = null;
  }

  /// "Stop": what there is stays.
  void stop() {
    _cancel?.cancel();
    notifyListeners();
  }

  // ---- what goes into a request

  /// Reads the selection when nothing of it is read yet.
  Future<void> _ensureRead() async {
    if (reading.isEmpty && host.read != null) {
      final read = await host.read!();
      if (_disposed || read.isEmpty) return;
      reading = read;
      _setActions();
    }
  }

  Future<List<String>> _mathLines() async {
    final kept = _lines;
    if (kept != null) return kept;
    var lines = const <String>[];
    if (host.readMaths != null) {
      try {
        lines = await host.readMaths!();
      } catch (e) {
        debugPrint('reading the selection as maths failed: $e');
      }
    }
    if (lines.isEmpty) {
      await _ensureRead();
      lines = mathLines(reading.latex?.trim().isNotEmpty ?? false ? reading.latex! : reading.text);
    }
    if (!_disposed && lines.isNotEmpty) _lines = lines;
    return lines;
  }

  /// What the card says was read: the lines of maths when they were read, else the text.
  String get readAs => _lines != null && content == SelectionContent.maths ? _lines!.join('; ') : reading.quote;

  String get _passage {
    final lines = _lines;
    final t = content == SelectionContent.maths && lines != null ? lines.map((l) => '\$$l\$').join('\n') : reading.quote;
    return ai!.fit(t);
  }

  Future<List<AiImage>> _images() async {
    if (content == SelectionContent.text && reading.kind != SelectionKind.ink) return const [];
    if (small || !(ai?.canSeeImages ?? false) || host.picture == null) return const [];
    try {
      final image = await (_picture ??= host.picture!());
      return image == null ? const [] : [image];
    } catch (e) {
      debugPrint('no picture of the selection: $e');
      return const [];
    }
  }

  /// The prompt of [task] about the selection, with what it is part of and, for handwriting and figures, its picture.
  Future<AiPrompt> _prompt(AiTask task, {Map<String, String> values = const {}, String? system, String? user, List<AiTurn> history = const []}) async {
    final images = await _images();
    final passage = _passage;
    final text = passage.isEmpty ? AiTexts.selectionPictureOnly.fill() : passage;
    var prompt = system == null ? ai!.template(task).fill({...values, 'text': text}) : AiPrompt(system: system, user: '${user!}\n\n$text');
    final background = await (_background ??= host.background?.call() ?? Future.value(''));
    var body = prompt.user;
    if (background.trim().isNotEmpty) body = '$body\n\n${AiTexts.aboutBackground.fill()}\n$background';
    if (images.isNotEmpty) body = '$body\n\n${AiTexts.selectionPicture.fill()}';
    return AiPrompt(system: prompt.system, user: body, noThinking: prompt.noThinking, images: images, history: history);
  }

  /// The answer to [prompt]; without the picture where the model turns out not to take one.
  Future<String> _generate(AiPrompt prompt, AiCancel cancel, void Function(String) partial) async {
    try {
      return await ai!.generate(prompt, maxTokens: ai!.answerTokens, cancel: cancel, onPartial: partial);
    } on ImagesNotSupported {
      final plain = prompt.withoutImages();
      return ai!.generate(AiPrompt(system: plain.system, user: plain.user.replaceAll('\n\n${AiTexts.selectionPicture.fill()}', ''), history: plain.history, noThinking: plain.noThinking), maxTokens: ai!.answerTokens, cancel: cancel, onPartial: partial);
    }
  }

  // ---- the answers

  /// Runs [body] as the card's one request. [write] gets the answer as it grows.
  Future<void> _request(CardAnswer a, String status, Future<void> Function(AiCancel cancel, bool Function() live) body) async {
    _stop();
    final cancel = _cancel = AiCancel();
    _running = a;
    a
      ..busy = true
      ..error = null
      ..status = status;
    notifyListeners();
    bool live() => !_disposed && _running == a && _cancel == cancel;
    try {
      await body(cancel, live);
    } catch (e) {
      if (live()) a.error = userMessage(e);
    } finally {
      if (live()) {
        a.busy = false;
        a.status = '';
        _running = null;
        notifyListeners();
      }
    }
  }

  /// Whether a model can be asked now; else [a] says why (or offers the download).
  bool _model(CardAnswer a) {
    final provider = ai?.provider;
    if (!hasAi || provider == null) {
      a.error = tr('The app cannot do this by itself, and no AI is set up.');
      return false;
    }
    if (provider.state != ProviderState.ready) {
      a.needsDownload = true;
      return false;
    }
    return true;
  }

  Future<void> _run(CardAnswer a) => _request(a, tr('Reading the text...'), (cancel, live) async {
        final help = action!.help;
        final maths = content == SelectionContent.maths;
        if (maths) {
          final lines = await _mathLines();
          if (!live()) return;
          if (lines.isNotEmpty && _byApp(a, help, lines)) return;
        } else {
          await _ensureRead();
          if (!live()) return;
          // (read now, and it is maths after all: the actions are those of maths)
          if (content == SelectionContent.maths && !actions.primary.contains(action) && !actions.more.contains(action)) {
            action = actions.primary.firstOrNull;
            scheduleMicrotask(() => show(action));
            return;
          }
        }
        if (!_model(a)) return;
        if (reading.isEmpty && (_lines?.isEmpty ?? true) && (await _images()).isEmpty) {
          a.error = tr('Nothing could be read from this.');
          return;
        }
        if (!live()) return;
        a.status = tr('Thinking about it...');
        notifyListeners();
        void partial(String t) {
          if (!live() || help == SelectionHelp.hint) return;
          a.text = t;
          notifyListeners();
        }

        String text;
        AiPrompt? prompt;
        if (help == SelectionHelp.summarise) {
          text = await ai!.summarize(reading.quote, cancel: cancel, onPartial: partial, onProgress: (line) {
            if (!live()) return;
            a.status = line;
            notifyListeners();
          });
        } else {
          prompt = await _promptFor(a, help);
          if (!live()) return;
          text = await _generate(prompt, cancel, partial);
        }
        if (!live()) return;
        text = text.trim();
        if (text.isEmpty) {
          a.error = tr('The model gave no answer.');
          return;
        }
        if (help == SelectionHelp.hint) {
          a.hints.add(text);
        } else {
          a.text = text;
        }
        if (help == SelectionHelp.quiz) {
          a.awaiting = true;
          _asked.add(text);
        }
        a.prompt = prompt;
        a.done = true;
      });

  /// What the app can do itself; false: a model is needed.
  bool _byApp(CardAnswer a, SelectionHelp help, List<String> lines) {
    final app = AppMaths(lines);
    String? text;
    switch (help) {
      case SelectionHelp.hint:
        final hints = app.hints();
        if (hints == null) return false;
        a
          ..hintsReady = hints
          ..hints.add(hints.first);
      case SelectionHelp.check:
        text = app.check();
      case SelectionHelp.nextStep:
        text = app.nextStep();
      case SelectionHelp.solve:
        text = app.solve();
      default:
        return false;
    }
    if (help != SelectionHelp.hint) {
      if (text == null) return false;
      a.text = text;
    }
    a
      ..byApp = true
      ..done = true;
    return true;
  }

  Future<AiPrompt> _promptFor(CardAnswer a, SelectionHelp help) {
    switch (help) {
      case SelectionHelp.explain:
        return _prompt(AiTask.explain);
      case SelectionHelp.simplify:
        return _prompt(AiTask.selectionSimplify);
      case SelectionHelp.example:
        return _prompt(AiTask.selectionExample);
      case SelectionHelp.rewrite:
        return _prompt(AiTask.selectionRewrite, values: {'question': way!.wording.fill()});
      case SelectionHelp.translate:
        final passage = reading.quote;
        return Future.value(translationPrompt(ai!.fit(passage), translateLanguages[language] ?? 'English'));
      case SelectionHelp.quiz:
        return _prompt(AiTask.selectionQuizQuestion).then((p) => _asked.isEmpty ? p : AiPrompt(system: p.system, user: '${p.user}\n\n${AiTexts.selectionAgain.fill({'questions': _asked.join('\n')})}', noThinking: p.noThinking, images: p.images));
      case SelectionHelp.hint:
        return _prompt(AiTask.selectionHint, values: {'question': AiTexts.selectionHintLevel.fill({'n': '${a.hints.length + 1}'})}, history: [
          for (final h in a.hints) ...[const AiTurn(true, '...'), AiTurn(false, h)],
        ]);
      case SelectionHelp.check:
        return _prompt(AiTask.selectionCheck);
      case SelectionHelp.nextStep:
        return _prompt(AiTask.selectionNextStep);
      case SelectionHelp.solve:
        return _prompt(AiTask.selectionSolve);
      case SelectionHelp.similar:
        return _prompt(AiTask.selectionSimilar);
      case SelectionHelp.describe:
        return _prompt(AiTask.selectionDescribe);
      case SelectionHelp.own:
        return _prompt(AiTask.explain, system: AiTexts.ownActionRole.fill(), user: action!.mine!.prompt);
      case SelectionHelp.summarise || SelectionHelp.makeCards || SelectionHelp.followUp:
        throw StateError('no prompt');
    }
  }

  /// How many hints there are.
  static const hintCount = 3;

  bool get hasMoreHints => action?.help == SelectionHelp.hint && answer.hints.isNotEmpty && answer.hints.length < hintCount;

  Future<void> nextHint() async {
    final a = answer;
    if (a.busy || !hasMoreHints) return;
    final ready = a.hintsReady;
    if (ready != null) {
      a.hints.add(ready[a.hints.length]);
      if (a.hints.length == hintCount) host.solutionShown?.call();
      notifyListeners();
      return;
    }
    await _request(a, tr('Thinking about it...'), (cancel, live) async {
      if (!_model(a)) return;
      final prompt = await _promptFor(a, SelectionHelp.hint);
      final text = (await _generate(prompt, cancel, (_) {})).trim();
      if (live() && text.isNotEmpty) a.hints.add(text);
    });
  }

  /// A question typed under the answer (or, for a quiz that waits, the answer to it).
  Future<void> ask(String typed) async {
    final q = typed.trim();
    final a = answer;
    if (q.isEmpty || a.busy) return;
    final marking = action?.help == SelectionHelp.quiz && a.awaiting;
    await _request(a, tr('Thinking about it...'), (cancel, live) async {
      await _ensureRead();
      if (!live() || !_model(a)) return;
      final AiPrompt prompt;
      if (marking) {
        prompt = await _prompt(AiTask.selectionQuizMark, values: {'question': a.text, 'answer': q});
      } else {
        final first = a.hints.isNotEmpty ? a.hints.join('\n\n') : a.text;
        final said = a.said.length > 3 ? a.said.sublist(a.said.length - 3) : a.said;
        prompt = await _prompt(AiTask.selectionFollowUp, values: {'question': q}, history: [
          if (first.isNotEmpty) ...[AiTurn(true, action?.label ?? ''), AiTurn(false, first)],
          for (final s in said) ...[AiTurn(true, s.question), AiTurn(false, s.answer)],
        ]);
      }
      if (!live()) return;
      final at = a.said.length;
      a.said.add((question: q, answer: ''));
      try {
        final text = await _generate(prompt, cancel, (t) {
          if (!live()) return;
          a.said[at] = (question: q, answer: t);
          notifyListeners();
        });
        if (!live()) return;
        a.said[at] = (question: q, answer: text.trim());
        if (marking) a.awaiting = false;
        a.done = true;
      } finally {
        if (a.said.length > at && a.said[at].answer.isEmpty) a.said.removeAt(at);
      }
    });
  }

  Future<void> nextQuestion() async {
    _stop();
    _answers.remove(_key);
    await show(action);
  }

  // ---- what is done with an answer

  /// The answer that "Add to note" and "Replace" take: the last one shown.
  String get taken {
    final a = answer;
    if (a.busy) return '';
    if (a.said.isNotEmpty && action?.help != SelectionHelp.quiz) return a.said.last.answer;
    if (a.hints.isNotEmpty) return a.hints.join('\n\n');
    return action?.help == SelectionHelp.quiz ? '' : a.text;
  }

  /// What was said in the card, as questions and answers, for the chat.
  List<({String question, String answer})> get said {
    final a = _answers[_key];
    if (a == null || a.busy) return const [];
    final first = a.hints.isNotEmpty ? a.hints.join('\n\n') : a.text;
    return [
      if (first.isNotEmpty) (question: action?.label ?? '', answer: first),
      ...a.said,
    ];
  }

  Future<String?> replace() async {
    final text = answer.text;
    if (host.replace == null || text.isEmpty || answer.busy) return null;
    return host.replace!(text);
  }

  // ---- a flashcard

  /// The question and answer of the card being made (the widget keeps them in its fields).
  String question = '', back = '';
  bool suggesting = false;
  String? cardError;
  final _suggested = <String>[];

  Future<void> showCardMaker() async {
    _stop();
    await _ensureRead();
    if (_disposed) return;
    if (reading.isEmpty && host.pictureCards != null) {
      host.pictureCards!();
      return;
    }
    makingCard = true;
    back = reading.quote;
    notifyListeners();
    if (question.isEmpty) await suggest();
  }

  /// Asks the model for a question whose answer is the selection; without a model the field stays empty.
  Future<void> suggest() async {
    if (!hasAi || ai!.provider!.state != ProviderState.ready || suggesting) return;
    _stop();
    final cancel = _cancel = AiCancel();
    suggesting = true;
    cardError = null;
    notifyListeners();
    try {
      var prompt = await _prompt(AiTask.selectionCardQuestion);
      if (_suggested.isNotEmpty) prompt = AiPrompt(system: prompt.system, user: '${prompt.user}\n\n${AiTexts.selectionAgain.fill({'questions': _suggested.join('\n')})}', noThinking: prompt.noThinking, images: prompt.images);
      final q = (await _generate(prompt, cancel, (_) {})).trim();
      if (!_disposed && !cancel.cancelled && q.isNotEmpty) {
        question = q;
        _suggested.add(q);
      }
    } catch (e) {
      cardError = userMessage(e);
    } finally {
      suggesting = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _cancel?.cancel();
    _disposed = true;
    super.dispose();
  }
}
