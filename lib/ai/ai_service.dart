import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../data/settings_repository.dart';
import 'ai_prompt.dart';
import 'flashcards.dart';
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
    for (final t in AiTask.values) {
      _templates[t] = PromptTemplate.decode(t, await _settings?.get(t.settingsKey));
      PromptTemplate.use(_templates[t]!); // (for the prompts made where no service is at hand: AiTask.template)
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

  /// Whether summaries can be offered at all (a provider that can work here).
  bool get canSummarize => provider != null && provider!.state != ProviderState.unavailable;

  /// A summary of [text], written by the provider with the prompt of the settings.
  Future<String> summarize(
    String text, {
    void Function(String partial)? onPartial,
    AiCancel? cancel,
    int maxTokens = 400,
  }) {
    final p = provider;
    if (p == null) throw StateError(tr('No AI provider is set up.'));
    return _shrinking(text, '', (t, _) => _whole(p, _summary.promptFor(t), maxTokens, onPartial, cancel));
  }

  /// The answer to [prompt] that does not stop in the middle: one that ran into its limit is asked for again with room for twice as
  /// much, and if that still runs into it, what is half written at its end is left out (as for the note's own summaries).
  static Future<String> _whole(TextModelProvider p, AiPrompt prompt, int maxTokens, void Function(String)? onPartial, AiCancel? cancel) async {
    final stop = cancel ?? AiCancel();
    stop.cutOff = false;
    var text = await p.complete(prompt, maxTokens: maxTokens, onPartial: onPartial, cancel: stop);
    if (stop.cutOff && !stop.cancelled) {
      stop.cutOff = false;
      text = await p.complete(prompt, maxTokens: maxTokens * 2, onPartial: onPartial, cancel: stop);
      if (stop.cutOff && !stop.cancelled) text = NoteAi.withoutLastPiece(text);
    }
    return text;
  }

  /// How much text (characters) the chosen provider should be given at once.
  int get contextChars {
    final p = provider;
    final room = p is ContextSized ? (p as ContextSized).contextChars : 6000;
    // (a model that takes little anyway is not cut further, except in Compact: the setting is for services that take far more than a question needs)
    return _input == AiInputSize.compact ? (room * _input.share).round().clamp(1500, math.max(1500, room)) : math.max(math.min(room, 6000), (room * _input.share).round());
  }

  /// How long an answer of the assistant may be (tokens): a service in the cloud writes a summary of a long note whole, a model on the
  /// device is slow and gets less room.
  int get answerTokens => contextChars >= 20000 ? 1500 : 700;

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
    int maxTokens = 400,
  }) =>
      _need().complete(
        conversePrompt(excerpts, question, history: history),
        maxTokens: maxTokens,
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
    int maxTokens = 450,
  }) =>
      _need().complete(
        converseNotesPrompt(passages, question, history: history),
        maxTokens: maxTokens,
        onPartial: onPartial,
        cancel: cancel,
      );

  /// Flashcards: the model's answer to the request for [count] cards from [passages], for [parseFlashcards].
  Future<String> flashcards(
    String passages,
    int count, {
    void Function(String partial)? onPartial,
    AiCancel? cancel,
  }) =>
      _need().complete(flashcardPrompt(passages, count), maxTokens: 120 * count + 150, onPartial: onPartial, cancel: cancel);

  /// An explanation of [text] ("Tell me more").
  Future<String> explain(
    String text, {
    void Function(String partial)? onPartial,
    AiCancel? cancel,
    int maxTokens = 600,
    String context = '',
  }) =>
      _shrinking(text, context, (t, c) => _whole(_need(), template(AiTask.explain).promptFor(t, context: c), maxTokens, onPartial, cancel));

  /// The answer to [question] about [text].
  Future<String> ask(
    String text,
    String question, {
    void Function(String partial)? onPartial,
    AiCancel? cancel,
    int maxTokens = 600,
    String context = '',
  }) =>
      _shrinking(text, context, (t, c) => _whole(_need(), template(AiTask.ask).promptFor(t, question: question, context: c), maxTokens, onPartial, cancel));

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
      whole ? _whole(_need(), prompt, maxTokens, onPartial, cancel) : _need().complete(prompt, maxTokens: maxTokens, onPartial: onPartial, cancel: cancel);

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
  balanced(0.5, 'Balanced', 'Enough for most questions (the default).'),
  full(1, 'Full', 'As much as the model can take. Slower, and a free service may refuse it as too large.');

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
