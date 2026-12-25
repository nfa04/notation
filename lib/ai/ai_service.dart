import 'ai_texts.dart';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../data/settings_repository.dart';
import 'ai_prompt.dart';
import 'document_index.dart' show chunkText;
import 'flashcards.dart';
import 'own_actions.dart';
import 'note_ai.dart' show NoteAi;
import 'text_provider.dart';
import '../l10n/language.dart';

/// The AI features of the app: which provider answers, what the prompts say, and
/// the features themselves (summaries for now). A feature builds an [AiPrompt]
/// and hands it to the chosen [TextModelProvider]; it never knows which one
/// answers, so a cloud provider is a new entry in [providers] and nothing else.
class AiService extends ChangeNotifier {
  static const _providerKey = 'ai_provider';
  static const _summaryKey = 'ai_summary_config';
  static const _inputKey = 'ai_input_size';

  final SettingsRepository? _settings;
  final List<TextModelProvider> providers;

  AiService({SettingsRepository? settings, required this.providers}) : _settings = settings {
    for (final p in providers) {
      p.addListener(notifyListeners);
    }
  }

  String? _providerId;
  SummaryConfig _summary = SummaryConfig.defaults;
  final Map<AiTask, PromptTemplate> _templates = {for (final t in AiTask.values) t: PromptTemplate.defaults(t)};

  SummaryConfig get summaryConfig => _summary;

  static const _ownKey = 'ai_own_actions';
  List<OwnAction> _ownActions = const [];

  /// The person's own actions on a selection (made in the settings).
  List<OwnAction> get ownActions => _ownActions;

  Future<void> setOwnActions(List<OwnAction> actions) async {
    _ownActions = List.unmodifiable(actions);
    notifyListeners();
    await _settings?.set(_ownKey, OwnAction.encode(actions));
  }

  /// Whether the model is a small one (on this device, with little room): it is only given the simple helpers on a selection.
  bool get smallModel {
    final p = provider;
    return p is ContextSized && (p as ContextSized).contextChars < 20000;
  }

  /// How long the next summary of a note is made, 0 (a few sentences) to 1 (40 % of the note); the slider in the assistant and in the
  /// list of what the AI makes of a note share it.
  final ValueNotifier<double> noteSummaryLength = ValueNotifier(0.35);

  /// The prompt of [task], as set in the Settings.
  PromptTemplate template(AiTask task) => _templates[task]!;

  /// The provider that answers: the one chosen, else the first.
  TextModelProvider? get provider {
    if (providers.isEmpty) return null;
    return providers.where((p) => p.id == _providerId).firstOrNull ?? providers.first;
  }

  Future<void> load() async {
    _providerId = await _settings?.get(_providerKey);
    _summary = SummaryConfig.decode(await _settings?.get(_summaryKey));
    _input = AiInputSize.byName(await _settings?.get(_inputKey));
    _ownActions = OwnAction.decode(await _settings?.get(_ownKey));
    for (final t in AiTask.values) {
      _templates[t] = PromptTemplate.decode(t, await _settings?.get(t.settingsKey));
      PromptTemplate.use(_templates[t]!); // (for the prompts made where no service is at hand: AiTask.template)
    }
    AiText.reset();
    for (final e in (await _settings?.withPrefix(_textPrefix) ?? const <String, String>{}).entries) {
      AiText.change(e.key.substring(_textPrefix.length), e.value);
    }
    notifyListeners();
  }

  AiInputSize _input = AiInputSize.balanced;

  /// How much of a note or a selection is handed to the model (see [AiInputSize]).
  AiInputSize get inputSize => _input;

  Future<void> setInputSize(AiInputSize size) async {
    _input = size;
    notifyListeners();
    await _settings?.set(_inputKey, size.name);
  }

  /// [text] cut to what [inputSize] allows for one selection (the start and the end are kept, the middle is left out).
  String fit(String text, {int base = SummaryConfig.maxTextLength}) => fitText(text, (base * _input.share).round());

  /// The text before and after a selection that is sent along with it.
  int get aroundChars => (700 * _input.share).round();

  /// Whether [e] says the request was too large for the service (HTTP 413, or a limit of tokens per minute or of the context).
  static bool tooLarge(Object e) => RegExp(r'\b413\b|too large|too long|tokens per minute|\bTPM\b|context.{0,12}(length|window)|maximum context|reduce the length', caseSensitive: false).hasMatch('$e');

  /// Runs [run] with the text as it is; when the service refuses it as too large, once more with half of it (and none of the background).
  Future<String> _shrinking(String text, String context, Future<String> Function(String text, String context) run) async {
    final t = fit(text);
    try {
      return await run(t, context);
    } catch (e) {
      if (!tooLarge(e) || t.length < 600) rethrow;
      return run(fitText(t, t.length ~/ 2), '');
    }
  }

  Future<void> chooseProvider(String id) async {
    _providerId = id;
    notifyListeners();
    await _settings?.set(_providerKey, id);
  }

  Future<void> setSummaryConfig(SummaryConfig config) async {
    _summary = config;
    notifyListeners();
    await _settings?.set(_summaryKey, config.encode());
  }

  Future<void> setTemplate(PromptTemplate template) async {
    _templates[template.task] = template;
    PromptTemplate.use(template);
    notifyListeners();
    await _settings?.set(template.task.settingsKey, template.encode());
  }

  static const _textPrefix = 'ai_text:';

  /// Changes the instruction [id] (see [AiText]); null or empty goes back to the standard wording.
  Future<void> setText(String id, String? text) async {
    AiText.change(id, text);
    notifyListeners();
    final changed = AiText.changed(id);
    if (changed == null) {
      await _settings?.remove('$_textPrefix$id');
    } else {
      await _settings?.set('$_textPrefix$id', changed);
    }
  }

  /// Whether summaries can be offered at all (a provider that can work here).
  bool get canSummarize => provider != null && provider!.state != ProviderState.unavailable;

  /// A summary of [text], written by the provider with the prompt of the settings. A text that is longer than one call takes (see
  /// [fit]) is read part by part first ([condense]), so that its middle counts as much as its start and end; [onProgress] says which
  /// part is being read.
  Future<String> summarize(
    String text, {
    void Function(String partial)? onPartial,
    void Function(String progress)? onProgress,
    AiCancel? cancel,
    int maxTokens = 800,
  }) async {
    final p = provider;
    if (p == null) throw StateError(tr('No AI provider is set up.'));
    final budget = (SummaryConfig.maxTextLength * _input.share).round();
    var t = text;
    if (text.trim().length > budget && budget >= 600) {
      t = await condense(splitParts(text, budget), budget: budget, onProgress: onProgress, cancel: cancel);
      onProgress?.call(tr('Writing the summary...'));
    }
    return _shrinking(t, '', (t, _) => completeWhole(p, _summary.promptFor(t), maxTokens: _enough(maxTokens), onPartial: onPartial, cancel: cancel));
  }

  /// The most parts a text that does not fit one call is read in (a longer one is read as an even spread of its parts).
  static const maxParts = 8;

  /// How much of a note a task that reads all of it takes at most: what [maxParts] calls can read (and not more than a book).
  int get readLimit => math.min(contextChars * maxParts, 400000);

  /// [text] cut into parts of about [budget] characters (at paragraph and sentence breaks), at most [maxParts] of them: of a longer
  /// text an even spread of its parts is kept, the first and the last among them.
  static List<String> splitParts(String text, int budget) {
    final parts = <String>[];
    final current = StringBuffer();
    for (final c in chunkText('', null, text, maxLength: math.min(700, budget ~/ 2))) {
      if (current.length > 0 && current.length + c.text.length + 1 > budget) {
        parts.add(current.toString());
        current.clear();
      }
      if (current.length > 0) current.write('\n');
      current.write(c.text);
    }
    if (current.length > 0) parts.add(current.toString());
    return evenly(parts);
  }

  /// [parts] when there are at most [maxParts], else [maxParts] of them spread evenly over the list (the first and the last included).
  static List<String> evenly(List<String> parts) {
    if (parts.length <= maxParts) return parts;
    return [for (var i = 0; i < maxParts; i++) parts[(i * (parts.length - 1) / (maxParts - 1)).round()]];
  }

  /// The notes on a long text that is read in [parts] (each at most [budget] characters): the model writes notes on every part, and
  /// when the notes together are still more than [budget] they are read again the same way, so that what comes out fits one call. A
  /// text that fits is returned as it is. Honours [cancel] (stops with an error, nothing is half done); [onProgress] gets a line like
  /// "Reading part 2 of 5...".
  Future<String> condense(List<String> parts, {required int budget, void Function(String progress)? onProgress, AiCancel? cancel}) async {
    final p = _need();
    final stop = cancel ?? AiCancel();
    var current = [for (final t in parts) if (t.trim().isNotEmpty) t.trim()];
    for (var round = 0;; round++) {
      final joined = current.join('\n\n');
      if (joined.length <= budget) return joined;
      if (round >= 3) return fitText(joined, budget);
      if (round > 0) current = splitParts(joined, budget);
      final words = ((budget / 6) * 0.8 / current.length).floor().clamp(40, 400);
      final notes = <String>[];
      for (var i = 0; i < current.length; i++) {
        if (stop.cancelled) throw StateError(tr('(stopped)'));
        onProgress?.call(tr('Reading part {i} of {n}...', {'i': '${i + 1}', 'n': '${current.length}'}));
        final prompt = AiPrompt(
          system: AiTexts.condense.fill(),
          user: '${AiTexts.condensePart.fill({'i': '${i + 1}', 'n': '${current.length}', 'words': '$words'})}\n\nPart ${i + 1}:\n${current[i]}',
        );
        final note = (await completeWhole(p, prompt, maxTokens: words * 2 + 150, cancel: stop)).trim();
        if (stop.cancelled) throw StateError(tr('(stopped)'));
        if (note.isNotEmpty) notes.add(note);
      }
      if (notes.isEmpty) return fitText(joined, budget);
      current = notes;
    }
  }

  /// The answer to [prompt] that does not stop in the middle: one that ran into its limit is asked for again with room for twice as
  /// much, and if that still runs into it, what is half written at its end is left out (as for the note's own summaries).
  static Future<String> completeWhole(
    TextModelProvider p,
    AiPrompt prompt, {
    required int maxTokens,
    void Function(String partial)? onPartial,
    AiCancel? cancel,
  }) async {
    final stop = AiCancel(cancel);
    var text = await p.complete(prompt, maxTokens: maxTokens, onPartial: onPartial, cancel: stop);
    if (stop.cutOff && !stop.cancelled) {
      stop.cutOff = false;
      text = await p.complete(prompt, maxTokens: maxTokens * 2, onPartial: onPartial, cancel: stop);
      if (stop.cutOff && !stop.cancelled) {
        text = NoteAi.withoutLastPiece(text);
        onPartial?.call(text);
      }
    }
    return text;
  }

  /// The most a service in the cloud is given at once in Balanced (enough for most notes to be read whole).
  static const balancedChars = 120000;

  /// The size the shares of Compact and of writing study material are taken of at most, however much the model takes.
  static const _usualChars = 48000;

  /// How much text (characters) the chosen provider should be given at once.
  int get contextChars {
    final p = provider;
    final room = p is ContextSized ? (p as ContextSized).contextChars : 6000;
    switch (_input) {
      case AiInputSize.compact:
        final usual = math.min(room, _usualChars);
        return (usual * _input.share).round().clamp(1500, math.max(1500, usual));
      case AiInputSize.full:
        return room;
      case AiInputSize.balanced:
        // (a server on this computer, such as Ollama, often silently cuts what is too long: only a share of its size)
        if (p is OffDevice && (p as OffDevice).sendsOffDevice) return math.min(room, balancedChars);
        // (a model that takes little anyway is not cut further)
        return math.min(math.max(math.min(room, 6000), (room * _input.share).round()), balancedChars);
    }
  }

  /// How much text one request that writes study material (cards, quiz questions) is given: not the whole of a large [contextChars],
  /// as several calls write more and better than one enormous one.
  int get writeChars => math.min(contextChars, (_usualChars * _input.share).round());

  /// How long an answer of the assistant may be (tokens): a service in the cloud writes a summary of a long note whole, a model on the
  /// device is slow and gets less room.
  int get answerTokens {
    final p = provider;
    final room = p is ContextSized ? (p as ContextSized).contextChars : 6000;
    return room >= 20000 ? 4096 : 1200;
  }

  int _enough(int base) {
    final p = provider;
    return p is ContextSized && (p as ContextSized).contextChars >= 20000 ? math.max(base, 1200) : base;
  }

  /// The prompt of [converse].
  AiPrompt conversePrompt(String excerpts, String question, {List<AiTurn> history = const [], List<AiImage> images = const []}) =>
      template(AiTask.assistant).promptFor(excerpts, question: question, history: history, maxText: contextChars + 2000).withImages(images);

  /// The prompt of [converseNotes].
  AiPrompt converseNotesPrompt(String passages, String question, {List<AiTurn> history = const [], List<AiImage> images = const []}) =>
      template(AiTask.notesAssistant).promptFor(passages, question: question, history: history, maxText: contextChars + 2000).withImages(images);

  /// The answer to [question] in a conversation about a document: [excerpts]
  /// are the passages that matter for it, [history] what was said before.
  Future<String> converse(
    String excerpts,
    String question, {
    List<AiTurn> history = const [],
    void Function(String partial)? onPartial,
    AiCancel? cancel,
    int maxTokens = 800,
  }) =>
      completeWhole(
        _need(),
        conversePrompt(excerpts, question, history: history),
        maxTokens: _enough(maxTokens),
        onPartial: onPartial,
        cancel: cancel,
      );

  /// The answer to [question] from [passages] taken from several of the user's notes, each marked [Note - Page].
  Future<String> converseNotes(
    String passages,
    String question, {
    List<AiTurn> history = const [],
    void Function(String partial)? onPartial,
    AiCancel? cancel,
    int maxTokens = 900,
  }) =>
      completeWhole(
        _need(),
        converseNotesPrompt(passages, question, history: history),
        maxTokens: _enough(maxTokens),
        onPartial: onPartial,
        cancel: cancel,
      );

  /// Flashcards: the model's answer to the request for [count] cards from [passages], for [parseFlashcards]. [passages] longer than one
  /// call takes ([writeChars]) are read part by part, each part asked for its share of the cards, and the cards of the parts are
  /// handed back one from each part in turn, so that the cards cover the whole text and not only its start.
  Future<String> flashcards(
    String passages,
    int count, {
    void Function(String partial)? onPartial,
    void Function(String progress)? onProgress,
    AiCancel? cancel,
  }) async {
    final p = _need();
    final budget = writeChars;
    if (passages.length <= budget || budget < 600) {
      return completeWhole(p, flashcardPrompt(passages, count), maxTokens: 160 * count + 250, onPartial: onPartial, cancel: cancel);
    }
    final stop = cancel ?? AiCancel();
    final parts = splitParts(passages, budget);
    final each = (count / parts.length).ceil().clamp(1, count);
    final lists = <List<String>>[];
    for (var i = 0; i < parts.length; i++) {
      if (stop.cancelled) break;
      onProgress?.call(tr('Reading part {i} of {n}...', {'i': '${i + 1}', 'n': '${parts.length}'}));
      final answer = await completeWhole(p, flashcardPrompt(parts[i], each), maxTokens: 160 * each + 250, cancel: stop);
      lists.add([for (final b in answer.split(RegExp(r'\n\s*\n(?=\s*(?:[-*]\s*)?(?:\d+[.)]\s*)?(?:Q|Question|Front|Frage|Vorderseite)\b)', caseSensitive: false))) if (b.trim().isNotEmpty) b.trim()]);
    }
    final out = <String>[];
    for (var k = 0; lists.any((l) => k < l.length); k++) {
      for (final l in lists) {
        if (k < l.length) out.add(l[k]);
      }
    }
    return out.join('\n\n');
  }

  /// An explanation of [text] ("Tell me more").
  Future<String> explain(
    String text, {
    void Function(String partial)? onPartial,
    AiCancel? cancel,
    int maxTokens = 600,
    String context = '',
  }) =>
      _shrinking(text, context, (t, c) => completeWhole(_need(), template(AiTask.explain).promptFor(t, context: c), maxTokens: _enough(maxTokens), onPartial: onPartial, cancel: cancel));

  /// The answer to [question] about [text].
  Future<String> ask(
    String text,
    String question, {
    void Function(String partial)? onPartial,
    AiCancel? cancel,
    int maxTokens = 600,
    String context = '',
  }) =>
      _shrinking(text, context, (t, c) => completeWhole(_need(), template(AiTask.ask).promptFor(t, question: question, context: c), maxTokens: _enough(maxTokens), onPartial: onPartial, cancel: cancel));

  /// The answer to a prompt that is not one of the usual tasks (what the extension maker asks for). [whole] false: the answer as the
  /// model gave it, cut off or not (for callers that look at [AiCancel.cutOff] themselves, such as the chat's "Continue", or need
  /// the exact text, such as tool calls and code, where dropping the last piece would break it).
  Future<String> generate(
    AiPrompt prompt, {
    void Function(String partial)? onPartial,
    AiCancel? cancel,
    int maxTokens = 1800,
    bool whole = true,
  }) =>
      whole ? completeWhole(_need(), prompt, maxTokens: maxTokens, onPartial: onPartial, cancel: cancel) : _need().complete(prompt, maxTokens: maxTokens, onPartial: onPartial, cancel: cancel);

  /// Whether the model can be given tools with the request (and so does not have to write its calls as text).
  bool get canCallTools => provider is ToolCalling;

  /// Whether the active provider supports sending images alongside prompts.
  bool get canSeeImages {
    final p = provider;
    return p is VisionCapable && (p as VisionCapable).supportsImages;
  }

  /// The answer to [prompt] when the model may call [tools].
  Future<AiToolReply> generateWithTools(
    AiPrompt prompt,
    List<AiToolSpec> tools, {
    void Function(String partial)? onPartial,
    AiCancel? cancel,
    int maxTokens = 1800,
  }) {
    final p = _need();
    if (p is! ToolCalling) throw ToolsNotSupported(tr('This model cannot call tools.'));
    return (p as ToolCalling).completeWithTools(prompt, tools, maxTokens: maxTokens, onPartial: onPartial, cancel: cancel);
  }

  TextModelProvider _need() {
    final p = provider;
    if (p == null) throw StateError(tr('No AI provider is set up.'));
    return p;
  }

  @override
  void dispose() {
    for (final p in providers) {
      p.removeListener(notifyListeners);
    }
    super.dispose();
  }
}


/// How much of the user's text goes to the AI at once: a smaller share is faster, cheaper and stays under the limits of free services.
enum AiInputSize {
  compact(0.25, 'Compact', 'Only what is needed: a short selection with a little around it, a few passages for the assistant.'),
  balanced(0.5, 'Balanced', 'Enough for most notes to be read whole (the default).'),
  full(1, 'Full', 'As much as the model can take. Slower, costs more, and a free service may refuse it as too large.');

  const AiInputSize(this.share, this.label, this.help);

  /// The share of the usual amount that is sent.
  final double share;
  final String label, help;

  static AiInputSize byName(Object? name) => values.where((v) => v.name == name).firstOrNull ?? balanced;
}

/// [text] in at most [max] characters: the start and the end, with the middle left out (a long text says what it is about at both ends).
String fitText(String text, int max) {
  final t = text.trim();
  if (t.length <= max || max < 200) return t.length <= max ? t : t.substring(0, max);
  final head = (max * 0.6).round(), tail = max - head;
  return '${t.substring(0, head).trimRight()}\n[...]\n${t.substring(t.length - tail).trimLeft()}';
}
