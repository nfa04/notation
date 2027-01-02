import 'unread_ink_line.dart';
import 'scope_row.dart';
import 'selection_actions.dart';
import '../app/app_services.dart';
import '../util/availability.dart';
import '../widgets/when_loaded.dart';
import '../transcript/spoken.dart' show spokenMark;
import '../transcript/transcript.dart' show clockText;
import '../widgets/delete_rule.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart' hide Text;
import '../ai/work_check.dart';
import '../margin/margin_work.dart' show WorkResultList;
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/motion.dart';
import '../style/paper_tokens.dart';
import 'package:flutter/services.dart';

import '../ai/ai_image_util.dart';
import '../ai/ai_prompt.dart' show AiImage;
import '../ai/ai_service.dart';
import '../ai/assistant_chat.dart';
import '../ai/citations.dart';
import '../ai/flashcards.dart' show Flashcard;
import '../ai/note_agent.dart';
import '../ai/note_lookup.dart';
import '../ai/openai_provider.dart' show OpenAiProvider;
import '../ai/text_provider.dart';
import '../ink/ink_recognizer.dart' show DownloadableModel;
import '../web_search/web_search.dart';
import '../web_search/web_search_settings.dart';
import '../widgets/chat_text.dart';
import '../widgets/open_link.dart';
import '../ai/selection_reading.dart';
import 'add_to_note.dart';
import 'assistant_asking.dart';
import 'assistant_steps.dart';
import 'flashcard_view.dart';
import 'job_card.dart';
import 'job_desk.dart';
import 'job_start.dart';
import 'made_open.dart';
import 'web_view.dart';
import 'openai_model_switcher.dart';
import 'tutor_question.dart';

export '../widgets/chat_text.dart' show ChatText;

/// Questions and answers about the whole document, beside it (or over it on a
/// narrow screen). Who answers is the AI provider chosen in the Settings.
class AssistantPanel extends StatefulWidget {
  final AiService ai;
  final AssistantChat chat;
  /// Closes the panel (it sits beside a note, or in a window); null: it is a page of its own and has no close button.
  final VoidCallback? onClose;

  /// Takes the reader to a page (zero-based) an answer points at.
  final ValueChanged<int>? onJumpToPage;

  /// Goes to a page and lights up [quote] (a few words of it) there: where an answer's source is.
  final void Function(int page, String quote)? onShowPassage;

  /// Shows what was read of the handwriting a citation rests on, beside the writing ([noteId] null: the open note); null: not offered.
  final void Function(String? noteId, int? page, String quote)? onShowReading;

  /// Puts an answer on the note.
  final AddToNote? onAddToNote;

  /// Whether the flashcards are offered.
  final bool flashcards;

  /// Keeps flashcards for spaced repetition; null: not offered.
  final Future<int> Function(List<Flashcard> cards)? onKeepCards;

  /// For a conversation about all notes: takes the reader to the note (and page, zero-based) an answer drew on.
  final void Function(String noteId, int? page, {String? quote})? onOpenSource;

  /// Plays a cited moment of a recording ([noteId] is null for the open note).
  final void Function(String? noteId, String audioId, int ms)? onPlayMoment;

  /// The "Made" tab: what the AI made of the note and what it can make (a summary, slides, a study guide, a quiz, action items,
  /// flashcards). Null: the panel is only the conversation.
  final WidgetBuilder? made;

  /// Whether the "Made" tab is the one shown; set from outside to open it (after something was kept with the note, for one). Null: the
  /// panel keeps that itself.
  final ValueNotifier<bool>? showMade;

  /// How long the note is, for the length slider of the summary (null: the slider shows no percentage).

  /// The heading, the line that invites a question and the suggestions, when they are not about one document.
  final String? title;
  final String? invitation;
  final List<String>? suggestions;

  /// A question put in the field from elsewhere (the graph's "Ask the assistant"), to finish and send; it is taken (set back to
  /// null) as soon as it is in the field.
  final ValueNotifier<String?>? draft;

  /// Picks images to attach to the next question (defaults to the system file picker).
  final Future<List<AiImage>> Function()? onPickImages;

  /// What the person selected and wants to ask about ("Ask about this"): shown above the field and sent with the next question, with its
  /// place. It is cleared when the question is sent or the person takes it off.
  final ValueNotifier<SelectionReading?>? quote;

  /// "Make cards" and "Link to..." on words selected in an answer (Ask, Explain and Copy are the panel's own); null: not offered.
  final void Function(SelectionReading reading)? onAnswerCards, onAnswerLink;
  /// Says how much of the note's handwriting was not read yet (null: no line).
  final UnreadInk? unread;

  /// Opens the coach on the note; null: not offered (not in a note, or the tool is off).
  final VoidCallback? onCoach;

  /// Shows in the note what a step changed (its row is tapped); null: the rows are not tappable.
  final void Function(AgentStep step)? onShowChange;

  /// What an empty conversation offers while the tutor is on (ways to start it).
  final WidgetBuilder? tutorEmpty;

  /// What the tutor knows about the person, shown in place of the conversation until [onBack]; null: not offered.
  final Widget Function(BuildContext context, VoidCallback onBack)? tutorKnows;

  /// Goes to a line of a checked page; null: the rows of the list are not tappable.
  final void Function(WorkLine line)? onShowWork;

  /// Whether Web is offered: the panel is drawn again when it changes. Null: the app's own, when there is an app around it.
  final WebSearchSettings? webSettings;

  /// What the jobs are shown and started with; null: no jobs here.
  final JobDesk? desk;

  const AssistantPanel({
    super.key,
    required this.ai,
    required this.chat,
    this.onClose,
    this.onJumpToPage,
    this.onShowPassage,
    this.onShowReading,
    this.onAddToNote,
    this.flashcards = true,
    this.onKeepCards,
    this.onOpenSource,
    this.onPlayMoment,
    this.made,
    this.showMade,
    this.onCoach,
    this.title,
    this.invitation,
    this.suggestions,
    this.draft,
    this.onPickImages,
    this.quote,
    this.onAnswerCards,
    this.onAnswerLink,
    this.unread,
    this.onShowChange,
    this.tutorEmpty,
    this.tutorKnows,
    this.onShowWork,
    this.desk,
    this.webSettings,
  });

  @override
  State<AssistantPanel> createState() => _AssistantPanelState();
}

class _AssistantPanelState extends State<AssistantPanel> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  int _shown = 0;
  bool _wasBusy = false;

  /// Whether the view goes along with what is written: it does while the person is at the bottom (within [_atBottom]).
  bool _following = true;
  static const _atBottom = 48.0;

  /// A finger (or a trackpad) is moving the conversation: it is not moved from under it.
  bool _dragging = false;

  /// What the tutor knows is shown in place of the conversation.
  bool _knows = false;

  /// What says when Web comes or goes: the settings are read after the app has started, and may be changed while the panel is open.
  WebSearchSettings? _webSettings;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _webSettings = widget.webSettings ?? context.getInheritedWidgetOfExactType<AppScope>()?.services.webSearch;
  }

  /// The card with the search words and what stands in its field, kept here so that it stays while the list is drawn again.
  WebAsk? _webFor;
  final _webWords = TextEditingController();

  /// The question being changed switched Web on, and giving up switches it off again.
  bool _webForEdit = false;

  /// The question being changed, and its field; null: none is.
  ChatMessage? _editing;
  TextEditingController? _editInput;
  final _editFocus = FocusNode();

  /// The answers whose folded steps are opened.
  final _openSteps = <ChatMessage>{};

  /// The "Made" tab is shown, when the panel keeps that itself (see [AssistantPanel.showMade]).
  late final ValueNotifier<bool> _ownMade = ValueNotifier(false);
  ValueNotifier<bool> get _made => widget.showMade ?? _ownMade;

  /// Questions to start with; what the AI can make of the note (a summary, ...) is offered apart from them.
  static const _suggestions = ['What are the key points?', 'What are the key terms and what do they mean?', 'What is unclear or missing?'];

  /// The change offered next to two questions, about all notes and about one.
  static const _notesChangeSuggestion = 'Make a note that sums up my notes about exams', _noteChangeSuggestion = 'Fix the spelling mistakes';

  /// What to start with: two questions and, when the assistant may edit, one change.
  List<String> _starters(AssistantChat chat) {
    final questions = widget.suggestions ?? _suggestions;
    if (questions.isEmpty || chat.agent == null || !chat.mayEdit) return questions;
    return [...questions.take(2), _allNotes ? _notesChangeSuggestion : _noteChangeSuggestion];
  }

  /// Whether the panel is about all notes, not one.
  bool get _allNotes => widget.title != null;

  final _ownQuote = ValueNotifier<SelectionReading?>(null);

  /// What is quoted above the field.
  ValueNotifier<SelectionReading?> get _quote => widget.quote ?? _ownQuote;

  /// The menu of words selected in an answer: the actions every selection has.
  List<ContextMenuButtonItem> _answerMenu(String selected, VoidCallback hide, [List<WebSource> web = const []]) {
    final reading = SelectionReading(kind: SelectionKind.answer, text: webSelected(selected, web).trim(), noteId: widget.chat.scoping?.here ?? '');
    VoidCallback run(VoidCallback f) => () {
          hide();
          f();
        };
    final asks = widget.ai.canSummarize;
    final handlers = SharedHandlers(
      ask: asks ? run(() => _quote.value = reading) : null,
      explain: asks ? run(() => unawaited(widget.chat.ask(tr('Explain this'), quote: reading))) : null,
      makeCards: widget.onAnswerCards == null ? null : run(() => widget.onAnswerCards!(reading)),
      link: widget.onAnswerLink == null ? null : run(() => widget.onAnswerLink!(reading)),
      copy: run(() => Clipboard.setData(ClipboardData(text: reading.quote))),
    );
    return [for (final (_, i) in sharedItems(reading, handlers)) ContextMenuButtonItem(label: i.label, onPressed: i.onPressed)];
  }

  @override
  void initState() {
    super.initState();
    _wasBusy = widget.chat.busy;
    widget.chat.addListener(_followAnswer);
    _scroll.addListener(_scrolled);
    _input.addListener(_typed);
    widget.draft?.addListener(_takeDraft);
    _quote.addListener(_quoteChanged);
    _takeDraft();
  }

  void _quoteChanged() {
    if (mounted) setState(() {});
  }

  void _takeDraft() {
    final text = widget.draft?.value;
    if (text == null) return;
    _input.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
    widget.draft!.value = null;
  }

  @override
  void dispose() {
    widget.chat.removeListener(_followAnswer);
    widget.draft?.removeListener(_takeDraft);
    _quote.removeListener(_quoteChanged);
    _ownMade.dispose();
    _ownQuote.dispose();
    _editInput?.dispose();
    _editFocus.dispose();
    _webWords.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Keeps the newest text in view while it is being written, unless the person has scrolled up from it. A new question starts it
  /// again. A question being changed is left when the conversation changes under it.
  void _followAnswer() {
    final chat = widget.chat;
    final count = chat.messages.length;
    final busy = chat.busy;
    if (_editing != null && (busy || count < 2 || !identical(chat.messages[count - 2], _editing))) setState(_dropEdit);
    if ((busy && !_wasBusy) || count > _shown) _following = true;
    // (also when the work has just ended: what comes under the answer is shown too)
    final moved = busy || _wasBusy || count != _shown;
    _wasBusy = busy;
    _shown = count;
    if (!moved) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _toEnd());
  }

  /// To the end of the conversation. The list only guesses how long what is not built yet is, so it is looked at again once it is.
  void _toEnd([int again = 2]) {
    if (!mounted || !_scroll.hasClients || !_following || _dragging) return;
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
    if (again > 0) WidgetsBinding.instance.addPostFrameCallback((_) => _toEnd(again - 1));
  }

  void _scrolled() {
    if (!_scroll.hasClients) return;
    final at = _scroll.position;
    final bottom = at.maxScrollExtent - at.pixels <= _atBottom;
    if (bottom != _following) setState(() => _following = bottom);
  }

  void _toLatest() {
    setState(() => _following = true);
    _toEnd();
  }

  /// Whether the last question and its answer may be taken away, to ask it again or ask another in its place: not while busy, not
  /// after something was changed for it, not when one of them stands for a locked note.
  bool _replaceable(AssistantChat chat) => chat.canReplace;

  void _edit(ChatMessage question) {
    // (a question that had Web on does not get it again by itself: the button is shown on, to see and to switch off)
    final web = question.askedWeb && widget.chat.canUseWeb && !widget.chat.webOnce;
    if (web) widget.chat.webOnce = true;
    _webForEdit = _webForEdit || web;
    setState(() {
      _dropEdit();
      _editing = question;
      _editInput = TextEditingController.fromValue(TextEditingValue(text: question.text, selection: TextSelection.collapsed(offset: question.text.length)));
    });
    // (asked for, not autofocus: the field of the panel may have the focus)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editing != null) _editFocus.requestFocus();
    });
  }

  void _cancelEdit() {
    if (_webForEdit) widget.chat.webOnce = false;
    _webForEdit = false;
    setState(_dropEdit);
  }

  void _dropEdit() {
    final field = _editInput;
    _editing = null;
    _editInput = null;
    // (once the field that uses it is gone)
    if (field != null) WidgetsBinding.instance.addPostFrameCallback((_) => field.dispose());
  }

  void _sendEdit() {
    final question = _editing, text = _editInput?.text;
    if (question == null || text == null || (text.trim().isEmpty && question.images.isEmpty)) return;
    _webForEdit = false;
    setState(_dropEdit);
    unawaited(widget.chat.editLast(text));
  }

  /// The notes the person picked after an `@` in what they are writing, and the ones offered now for the word they are typing.
  final List<NoteRef> _refs = [];
  List<NoteRef> _offered = const [];
  int _mentionFrom = -1;
  int _lookups = 0;

  /// Pictures attached by the user to send with the next question (up to 4).
  final List<AiImage> _attached = [];
  static const _maxAttachedImages = 4;

  Future<void> _pickImages() async {
    if (widget.chat.busy) return;
    final picked = await (widget.onPickImages?.call() ?? _defaultPickImages());
    if (!mounted || picked.isEmpty) return;
    setState(() {
      for (final img in picked) {
        if (_attached.length >= _maxAttachedImages) break;
        _attached.add(img);
      }
    });
  }

  static Future<List<AiImage>> _defaultPickImages() async {
    final files = await FilePicker.pickFiles(type: FileType.image);
    if (files.isEmpty) return const [];
    final out = <AiImage>[];
    for (final file in files.take(_maxAttachedImages)) {
      final bytes = await file.readAsBytes();
      out.add(prepareAiImage(bytes, label: file.name));
    }
    return out;
  }

  /// The `@word` the cursor is at the end of, if any: offers the notes that fit it.
  void _typed() async {
    final lookup = widget.chat.lookup;
    final at = _input.selection.baseOffset;
    final before = at < 0 ? _input.text : _input.text.substring(0, at.clamp(0, _input.text.length));
    final m = lookup == null ? null : RegExp(r'(?:^|\s)@([^\s@]*)$').firstMatch(before);
    if (m == null) {
      if (_offered.isNotEmpty) setState(() => _offered = const []);
      return;
    }
    final mine = ++_lookups;
    final found = await lookup!.find(m[1]!);
    if (!mounted || mine != _lookups) return;
    setState(() {
      _mentionFrom = before.length - m[1]!.length - 1;
      _offered = found;
    });
  }

  /// Puts `@Title` where the `@word` was, and remembers the note.
  void _pick(NoteRef ref) {
    final at = _input.selection.baseOffset.clamp(0, _input.text.length);
    final text = _input.text;
    final insert = '@${ref.title} ';
    _input.value = TextEditingValue(
      text: text.replaceRange(_mentionFrom.clamp(0, at), at, insert),
      selection: TextSelection.collapsed(offset: _mentionFrom.clamp(0, at) + insert.length),
    );
    if (!_refs.any((r) => r.id == ref.id)) _refs.add(ref);
    setState(() => _offered = const []);
  }

  void _send([String? text]) {
    final q = text ?? _input.text;
    final images = text == null ? List.of(_attached) : const <AiImage>[];
    if ((q.trim().isEmpty && images.isEmpty) || widget.chat.busy) return;
    // (a note whose @Title was taken out of the text again is not meant any more)
    final refs = [for (final r in _refs) if (q.contains('@${r.title}')) r];
    // (a suggestion leaves what is being written in the field)
    if (text == null) {
      _input.clear();
      _refs.clear();
      _attached.clear();
    }
    setState(() => _offered = const []);
    final quoted = _quote.value;
    _quote.value = null;
    widget.chat.ask(q, refs: refs, images: images, quote: quoted);
  }

  /// The selection the next question is about: a line of its words with a button that takes it off.
  Widget _quoteChip(BuildContext context, SelectionReading q) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('assistant-quote'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsetsDirectional.only(start: 10, top: 2, bottom: 2),
      decoration: BoxDecoration(border: Border(left: BorderSide(color: scheme.outline, width: 2))),
      child: Row(children: [
        Expanded(child: Text.verbatim(q.quote, maxLines: 3, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant))),
        IconButton(
          key: const ValueKey('assistant-quote-remove'),
          tooltip: tr('Remove'),
          visualDensity: VisualDensity.compact,
          icon: const Icon(Symbols.close, size: 16),
          onPressed: () => _quote.value = null,
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      child: ListenableBuilder(
        listenable: Listenable.merge([widget.ai, widget.chat, _made, _webSettings]),
        builder: (context, _) {
          final provider = widget.ai.provider;
          final chat = widget.chat;
          final made = widget.made != null && _made.value && !chat.cardMode;
          if (_knows && widget.tutorKnows != null && !chat.cardMode) return widget.tutorKnows!(context, () => setState(() => _knows = false));
          return Column(children: [
            _header(context, provider),
            if (widget.made != null && !chat.cardMode) _tabs(context, made),
            if (chat.scoping != null && !chat.cardMode) ScopeRow(chat: chat),
            const Divider(height: 1),
            if (widget.unread != null) UnreadInkLine(source: widget.unread!),
            if (made)
              Expanded(child: KeyedSubtree(key: const ValueKey('assistant-made'), child: widget.made!(context)))
            else ...[
              Expanded(child: _body(context, provider, chat)),
              const Divider(height: 1),
              _footer(context, provider, chat),
            ],
          ]);
        },
      ),
    );
  }

  /// Starts a new conversation; the old one comes back with Undo.
  void _newConversation() {
    final before = List.of(widget.chat.messages);
    widget.chat.clear();
    deleteWithUndo(context, message: tr('Conversation cleared'), remove: () async {}, restore: () async => widget.chat.restoreMessages(before));
  }

  Widget _header(BuildContext context, TextModelProvider? provider) {
    String name = provider?.label ?? 'No provider';
    if (provider is SelectableModels) {
      final models = provider as SelectableModels;
      final chosen = models.modelOptions.where((o) => o.id == models.selectedModelId).firstOrNull;
      if (chosen != null) name = '${tr(name)} - ${tr(chosen.label)}';
    }
    if (provider is OpenAiProvider && provider.config.model.isNotEmpty) name = '${tr(name)} - ${provider.config.model}';
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 4, 6),
      child: Row(children: [
        const Icon(Symbols.auto_awesome, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.verbatim(widget.title ?? tr('Ask about this document'), maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleSmall),
            Text(name, key: const ValueKey('assistant-model'), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ]),
        ),
        OpenAiModelSwitcher(ai: widget.ai, compact: true),
        if (widget.ai.providers.length > 1)
          PopupMenuButton<String>(
            key: const ValueKey('assistant-provider'),
            tooltip: tr('Who answers (the model is chosen in the Settings)'),
            icon: const Icon(Symbols.swap_horiz, size: 20),
            onSelected: widget.ai.chooseProvider,
            itemBuilder: (context) => [
              for (final p in widget.ai.providers)
                CheckedPopupMenuItem(
                  value: p.id,
                  checked: p.id == provider?.id,
                  enabled: p.state != ProviderState.unavailable,
                  child: Text(p.label),
                ),
            ],
          ),
        // (flashcards are opened from the "Made" tab when there is one; this button then only leads back)
        if (widget.flashcards && (widget.made == null || widget.chat.cardMode))
        IconButton(
          key: const ValueKey('assistant-flashcards'),
          tooltip: tr(widget.chat.cardMode ? 'Back to the conversation' : 'Flashcards'),
          icon: Icon(Symbols.style, size: 20, color: widget.chat.cardMode ? Theme.of(context).colorScheme.primary : null),
          onPressed: () => widget.chat.openFlashcards(!widget.chat.cardMode),
        ),
        IconButton(
          key: const ValueKey('assistant-clear'),
          tooltip: tr('Start a new conversation'),
          icon: const Icon(Symbols.delete_sweep, size: 20),
          onPressed: widget.chat.messages.isEmpty ? null : _newConversation,
        ),
        if (widget.onCoach != null) IconButton(key: const ValueKey('assistant-coach'), tooltip: tr('Coach me through it'), icon: const Icon(Symbols.co_present, size: 20), onPressed: widget.onCoach),
        if (widget.onClose != null) IconButton(key: const ValueKey('assistant-close'), tooltip: tr('Close'), icon: const Icon(Symbols.close, size: 20), onPressed: widget.onClose),
      ]),
    );
  }

  /// The two tabs: the conversation, and what the AI made of the note.
  Widget _tabs(BuildContext context, bool made) {
    final scheme = Theme.of(context).colorScheme;
    Widget tab(String key, String label, bool on, VoidCallback pick) => Expanded(
          child: InkWell(
            key: ValueKey(key),
            onTap: on ? null : pick,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: on ? scheme.onSurface : Colors.transparent, width: 2))),
              alignment: Alignment.center,
              child: Semantics(
                selected: on,
                button: true,
                child: Text(label, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: on ? scheme.onSurface : scheme.onSurfaceVariant)),
              ),
            ),
          ),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Row(children: [
        tab('assistant-tab-chat', 'Chat', !made, () => _made.value = false),
        tab('assistant-tab-made', 'Made', made, () => _made.value = true),
      ]),
    );
  }

  /// Under the field: whether the assistant may change things when asked, or only answers.
  Widget _lock(BuildContext context, AssistantChat chat, {bool short = false}) {
    final scheme = Theme.of(context).colorScheme;
    final may = chat.mayEdit;
    final label = may ? (_allNotes ? tr('May edit your notes') : tr('May edit this note')) : tr('Only answers');
    if (short) {
      return IconButton(
        key: const ValueKey('assistant-may-edit'),
        tooltip: label,
        isSelected: may,
        icon: Icon(may ? Symbols.lock_open : Symbols.lock, size: 20, color: scheme.onSurfaceVariant),
        onPressed: chat.busy ? null : () => chat.mayEdit = !may,
      );
    }
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Tooltip(
        message: may ? tr('It changes things when you ask it to. Tap so that it only answers.') : tr('Nothing is changed. Tap so that it may edit when you ask.'),
        child: Semantics(
          button: true,
          toggled: may,
          child: InkWell(
            key: const ValueKey('assistant-may-edit'),
            borderRadius: BorderRadius.circular(6),
            onTap: chat.busy ? null : () => chat.mayEdit = !may,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 40),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(may ? Symbols.lock_open : Symbols.lock, size: 18, color: scheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Flexible(child: Text.verbatim(label, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant))),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, TextModelProvider? provider, AssistantChat chat) {
    final scheme = Theme.of(context).colorScheme;
    if (chat.cardMode) {
      return FlashcardView(
        chat: chat,
        ready: provider?.state == ProviderState.ready,
        onJumpToPage: widget.onJumpToPage,
        onAddToNote: widget.onAddToNote == null ? null : (text) => widget.onAddToNote!(text, AddTarget.textBox),
        onKeep: widget.onKeepCards,
      );
    }
    if (chat.messages.isEmpty && chat.tutor) return _tutorStart(context, provider, chat);
    if (chat.messages.isEmpty) {
      final desk = widget.desk;
      // (jobs make study material and keep it: not while the chat only answers)
      final jobs = desk != null && chat.mayEdit;
      final asked = provider?.state == ProviderState.ready;
      final chips = Wrap(spacing: 8, runSpacing: 8, children: [
        for (final s in _starters(chat))
          ActionChip(
            key: ValueKey('assistant-suggestion-$s'),
            label: Text(s),
            onPressed: asked ? () => _send(tr(s)) : null,
          ),
      ]);
      // (what the "Made" tab, or without one the flashcards, offer under the starters)
      final more = <Widget>[
        if (widget.made != null) ...[
          const SizedBox(height: 20),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('assistant-to-made'),
              icon: const Icon(Symbols.auto_fix_high, size: 16),
              label: const Text('A summary, slides, a study guide, a quiz or flashcards: see Made'),
              onPressed: () => _made.value = true,
            ),
          ),
        ] else if (widget.flashcards)
          Padding(
            padding: const EdgeInsets.only(top: 20),
            child: Wrap(children: [
              ActionChip(
                key: const ValueKey('assistant-suggestion-flashcards'),
                avatar: const Icon(Symbols.style, size: 16),
                label: const Text('Flashcards'),
                tooltip: tr('Cards to learn the note by, one question each.'),
                onPressed: asked ? () => widget.chat.openFlashcards() : null,
              ),
            ]),
          ),
      ];
      if (jobs && chat.canRunJobs) {
        return JobStart(
          key: ObjectKey(chat),
          desk: desk,
          chat: chat,
          ready: asked,
          sends: chat.cloud != null,
          intro: _allNotes ? tr('Ask about your notes, or let me make something from them.') : tr('Ask about this note, or let me make something from it.'),
          after: more,
          otherwise: chips,
        );
      }
      return ListView(padding: const EdgeInsets.all(16), children: [
        Text.verbatim(
          widget.invitation ?? tr('Ask anything about this document: its pages, your notes and text boxes are read for every question.'),
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
        if (chat.agent != null && chat.mayEdit)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text.verbatim(
              _allNotes ? tr('It asks before it changes a note you have. A new note it makes can be undone.') : tr('Changes it makes are marked and can be undone.'),
              key: const ValueKey('assistant-may-edit-line'),
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ),
        const SizedBox(height: 12),
        chips,
        if (jobs)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text('Whole jobs need an AI service that can use tools and takes a lot of text.', key: const ValueKey('assistant-no-jobs'), style: TextStyle(color: scheme.onSurfaceVariant)),
          ),
        ...more,
      ]);
    }
    // (the steps say what is being done while one of them runs or asks; the status line says it otherwise)
    final status = chat.busy &&
        !(chat.messages.lastOrNull?.steps.any((s) => s.state == AgentStepState.running || s.state == AgentStepState.asking) ?? false);
    final ask = chat.webAsk;
    if (!identical(ask, _webFor)) {
      _webFor = ask;
      if (ask != null) _webWords.text = visibleWords(ask.words);
    }
    final progress = chat.busy ? chat.webProgress : null;
    final under = <Widget>[
      if (progress != null) WebProgressView(progress: progress, name: chat.messages.lastOrNull?.webBy ?? tr('the web')),
      if (ask != null)
        WebWordsCard(key: ObjectKey(ask), ask: ask, field: _webWords)
      else if (status)
        Padding(
          padding: const EdgeInsetsDirectional.only(top: 4, start: 4),
          child: Row(children: [
            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
            const SizedBox(width: 8),
            Expanded(child: Text(chat.status, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant))),
          ]),
        ),
    ];
    final list = ListView.builder(
      key: const ValueKey('assistant-messages'),
      controller: _scroll,
      padding: const EdgeInsets.all(12),
      itemCount: chat.messages.length + under.length,
      itemBuilder: (context, i) {
        if (i >= chat.messages.length) return under[i - chat.messages.length];
        final bubble = _bubble(context, chat.messages[i], i);
        // the newest message comes in with a fade and a small rise (older ones are only built again when scrolled to)
        return i == chat.messages.length - 1 ? Appear(key: ValueKey('appear-$i'), child: bubble) : bubble;
      },
    );
    return Stack(fit: StackFit.expand, children: [
      NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.depth == 0) {
            if (n is ScrollStartNotification) _dragging = n.dragDetails != null;
            if (n is ScrollEndNotification) _dragging = false;
          }
          return false;
        },
        child: list,
      ),
      if (chat.busy && !_following) PositionedDirectional(bottom: 4, end: 8, child: ToLatestButton(onPressed: _toLatest)),
    ]);
  }

  /// The empty conversation while the tutor is on: how it works, and the ways to start.
  Widget _tutorStart(BuildContext context, TextModelProvider? provider, AssistantChat chat) {
    final theme = Theme.of(context);
    final quiet = TextStyle(color: theme.colorScheme.onSurfaceVariant);
    final ask = _allNotes ? 'Ask me about my notes' : 'Ask me about this page';
    return ListView(key: const ValueKey('assistant-tutor-start'), padding: const EdgeInsets.all(16), children: [
      Text('The tutor asks, you answer. It starts with a hint, then shows a step, then the answer. Say “just tell me” to get the answer at once.', style: quiet),
      const SizedBox(height: 12),
      if (widget.tutorEmpty != null)
        widget.tutorEmpty!(context)
      else
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: ActionChip(key: const ValueKey('assistant-tutor-ask'), label: Text(ask), onPressed: provider?.state == ProviderState.ready ? () => _send(tr(ask)) : null),
        ),
      if (widget.tutorKnows != null)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: const ValueKey('assistant-tutor-knows'),
            style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
            icon: const Icon(Symbols.person_search, size: 18),
            label: const Text('What the tutor knows about you'),
            onPressed: () => setState(() => _knows = true),
          ),
        ),
    ]);
  }

  /// The switch of the tutor, beside the lock.
  Widget _tutorSwitch(BuildContext context, AssistantChat chat) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: chat.tutor ? tr('It asks you questions instead of just answering. Tap to switch the tutor off.') : tr('Let it ask you questions and help you to the answer.'),
      child: MergeSemantics(
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: chat.busy ? null : () => chat.tutor = !chat.tutor,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Symbols.school, size: 18, color: chat.tutor ? scheme.primary : scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Flexible(child: Text('Tutor', style: Theme.of(context).textTheme.labelLarge)),
              const SizedBox(width: 4),
              Switch.adaptive(key: const ValueKey('assistant-tutor'), value: chat.tutor, onChanged: chat.busy ? null : (on) => chat.tutor = on),
            ]),
          ),
        ),
      ),
    );
  }

  /// The checklist of the job an answer started, and the rows of what it made one at a time.
  List<Widget> _results(BuildContext context, ChatMessage m) {
    final desk = widget.desk;
    if (desk == null) return const [];
    return [
      if (m.job case final id?)
        JobCard(
          key: ValueKey('job-$id'),
          runner: desk.runner,
          jobId: id,
          sends: widget.chat.cloud != null,
          names: (ids) async => (await desk.titles(ids)).values.toList(),
          locks: desk.lockChanges,
          onOpen: (made, step) => unawaited(openMade(this.context, desk, made, jobId: id, step: step)),
        ),
      // (what a job made is in its checklist)
      if (m.made.isNotEmpty && m.job == null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: MadeRows(
              made: m.made,
              onOpen: (made) => unawaited(() async {
                    final chat = widget.chat;
                    if (await openMade(this.context, desk, made.made)) chat.resultApproved(made);
                  }()),
              onUndo: (made) => unawaited(widget.chat.undoResult(made))),
        ),
    ];
  }

  Widget _bubble(BuildContext context, ChatMessage m, int i) {
    // (in place of a question and its answer that drew on a locked note; the note is not named)
    if (m.hidden != null) {
      return m.fromUser
          ? const SizedBox.shrink()
          : Padding(
              key: ValueKey('assistant-hidden-$i'),
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(m.gone ? tr('Hidden: this drew on a locked note that has been deleted. It cannot be shown.') : tr('Hidden: this draws on a locked note. It comes back when that note is open.'), style: TextStyle(fontStyle: FontStyle.italic, color: Theme.of(context).colorScheme.onSurfaceVariant)),
            );
    }
    final scheme = Theme.of(context).colorScheme;
    if (m.fromUser) {
      if (identical(m, _editing)) {
        return QuestionEditor(key: ValueKey('assistant-editing-$i'), question: m, controller: _editInput!, focusNode: _editFocus, onCancel: _cancelEdit, onSend: _sendEdit);
      }
      final editable = i == widget.chat.messages.length - 2 && _replaceable(widget.chat);
      final question = Container(
          key: ValueKey('assistant-question-$i'),
          margin: EdgeInsetsDirectional.only(bottom: 8, start: editable ? 0 : 40),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(8)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (m.images.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final img in m.images)
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: Image.memory(img.bytes, height: 72, fit: BoxFit.cover),
                        ),
                    ],
                  ),
                ),
              if (m.quote case final q? when !q.isEmpty)
                Container(
                  key: ValueKey('assistant-question-quote-$i'),
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsetsDirectional.only(start: 8),
                  decoration: BoxDecoration(border: Border(left: BorderSide(color: scheme.onPrimaryContainer.withValues(alpha: 0.5), width: 2))),
                  child: Text.verbatim(q.quote, maxLines: 4, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onPrimaryContainer.withValues(alpha: 0.75))),
                ),
              SelectableText(m.text, style: TextStyle(color: scheme.onPrimaryContainer)),
            ],
          ),
      );
      if (!editable) return Align(alignment: AlignmentDirectional.centerEnd, child: question);
      return Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        IconButton(
          key: const ValueKey('assistant-edit'),
          tooltip: tr('Edit question'),
          visualDensity: VisualDensity.compact,
          icon: const Icon(Symbols.edit, size: 16),
          onPressed: () => _edit(m),
        ),
        Flexible(child: question),
      ]);
    }
    final last = i == widget.chat.messages.length - 1;
    final done = !(widget.chat.busy && last);
    final said = m.text.trim().isNotEmpty && m.text != '(stopped)';
    final retry = last && _replaceable(widget.chat);
    // (a work that did not come to an end is gone on with; else an answer cut off is written on)
    final goOn = last && !widget.chat.busy && m.unfinished && i > 0 && widget.chat.messages[i - 1].hidden == null;
    final answer = Align(
      alignment: AlignmentDirectional.centerStart,
      child: Container(
        key: ValueKey('assistant-answer-$i'),
        margin: const EdgeInsetsDirectional.only(bottom: 8, end: 24),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        decoration: BoxDecoration(
          color: m.failed ? scheme.errorContainer : null,
          border: m.failed ? null : Border.all(color: scheme.outlineVariant),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (m.steps.isNotEmpty || (done && m.webSearches.isNotEmpty))
            AssistantSteps(
              chat: widget.chat,
              message: m,
              index: i,
              done: done,
              open: _openSteps.contains(m),
              onToggle: () => setState(() => _openSteps.contains(m) ? _openSteps.remove(m) : _openSteps.add(m)),
              onOpenNote: widget.onOpenSource == null ? null : (id) => widget.onOpenSource!(id, null),
            ),
          if (m.text.isNotEmpty)
            m.failed
                ? SelectableText(m.text, style: TextStyle(color: scheme.onErrorContainer))
                : ChatText(
                    m.web.isEmpty
                        ? (done && (m.check?.cited ?? false) ? m.check!.linked : m.text)
                        : webLinked(done && (m.check?.cited ?? false) ? m.check!.linked : m.text, m.web),
                    key: ValueKey('assistant-text-$i'),
                    menu: m.web.isEmpty ? _answerMenu : (selected, hide) => _answerMenu(selected, hide, m.web),
                    color: scheme.onSurface,
                    onLink: (link) {
                      if (link.startsWith('web:')) {
                        final source = m.web.where((s) => 'web:${s.number}' == link).firstOrNull;
                        if (source != null) unawaited(confirmOpenLink(context, source.url));
                        return;
                      }
                      final n = link.startsWith('cite:') ? int.tryParse(link.substring(5)) : null;
                      final sources = m.check?.sources;
                      if (n != null && sources != null && n >= 1 && n <= sources.length) _openSource(sources[n - 1].mark, sources[n - 1].quote);
                    },
                  ),
          if (m.work case final checked?) WorkResultList(checked, onTapLine: widget.onShowWork),
          // (what was changed in the open note, under what the assistant says about it)
          if (m.steps.any(AssistantSteps.changedNote)) ChangeRows(message: m, index: i, onShow: widget.onShowChange),
          if (done && !m.failed && m.notesLooked != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                (m.fit == NotesFit.weak && !(m.check?.cited ?? false) ? '${tr('Nothing in your notes clearly fits this')}. ' : '') + (m.notesLooked == 0 ? (m.fit == NotesFit.nothing ? tr('Nothing in your notes fits this') : tr("Didn't need your notes")) : (m.notesOf > m.notesLooked! ? tr('Looked at {n} of {all} notes', {'n': '${m.notesLooked}', 'all': '${m.notesOf}'}) : m.notesLooked == 1 ? tr('Looked at 1 note') : tr('Looked at {n} notes', {'n': '${m.notesLooked}'})) + (m.byWords > 0 && m.notesLooked != 0 ? '. ${tr('Still being read, so found by their words only: {n}', {'n': '${m.byWords}'})}' : '')),
                key: ValueKey('assistant-looked-$i'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          if (done && m.check != null) ..._sourcesOf(context, m, i, scheme),
          if (done && m.web.isNotEmpty) WebSourceList(sources: m.web, index: i),
          if (done && !m.failed && !(m.check?.cited ?? false) && m.pages.isNotEmpty && widget.onJumpToPage != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(spacing: 6, runSpacing: 0, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text('Pages:', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                for (final p in m.pages)
                  ActionChip(
                    key: ValueKey('assistant-page-${p + 1}'),
                    label: Text('${p + 1}'),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    onPressed: () => widget.onJumpToPage!(p),
                  ),
              ]),
            ),
          if (done && !m.failed && !(m.check?.cited ?? false) && m.fit != NotesFit.weak && m.sources.isNotEmpty && widget.onOpenSource != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(spacing: 6, runSpacing: 0, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text.verbatim('${tr('From')}:', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                for (final s in m.sources)
                  ActionChip(
                    key: ValueKey('assistant-source-${s.noteId}-${s.page ?? ''}'),
                    label: Text.verbatim(s.page == null ? s.title : '${s.title}, ${tr('p.')} ${s.page! + 1}'),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    onPressed: () => widget.onOpenSource!(s.noteId, s.page),
                  ),
              ]),
            ),
          if (goOn)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: TextButton.icon(
                key: const ValueKey('assistant-go-on'),
                icon: const Icon(Symbols.keyboard_double_arrow_down, size: 16),
                label: Text(tr('Continue')),
                onPressed: widget.chat.goOn,
              ),
            ),
          if (done && m.cutOff && !goOn && last)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: TextButton.icon(
                key: const ValueKey('assistant-continue'),
                icon: const Icon(Symbols.keyboard_double_arrow_down, size: 16),
                label: Text(tr('The answer was cut off: continue')),
                onPressed: widget.chat.continueAnswer,
              ),
            ),
          if (done && (m.failed || said || retry))
            Row(mainAxisSize: MainAxisSize.min, children: [
              if (!m.failed && said) ...[
                IconButton(
                  tooltip: tr('Copy'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Symbols.content_copy, size: 16),
                  onPressed: () => Clipboard.setData(ClipboardData(text: webWritten(m.text, m.web, links: false))),
                ),
                if (widget.onAddToNote != null)
                  AddToNoteMenu(
                    buttonKey: ValueKey('assistant-add-$i'),
                    onSelected: (target) => widget.onAddToNote!(webWritten(m.text, m.web), target),
                  ),
              ],
              // (asked again, an answer that acted on the note would act again: only answers that changed nothing)
              if (retry)
                IconButton(
                  key: const ValueKey('assistant-retry'),
                  tooltip: tr('Ask again'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Symbols.refresh, size: 16),
                  onPressed: widget.chat.retry,
                ),
              if (m.given.isNotEmpty)
                IconButton(
                  key: ValueKey('assistant-given-$i'),
                  tooltip: tr('What the assistant read'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Symbols.article, size: 16),
                  onPressed: () => _showGiven(context, m.given),
                ),
            ])
          else
            const SizedBox(height: 4),
        ]),
      ),
    );
    final results = _results(context, m);
    // (a job started from the app has no words of its own: the checklist is the answer)
    if (m.job != null && m.text.isEmpty && m.steps.isEmpty && results.isNotEmpty) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: results);
    if (results.isNotEmpty && m.tutor == null) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [answer, ...results]);
    if (m.tutor case final asked?) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // (a question with nothing said before it has no bubble of its own)
        if (m.text.isNotEmpty || m.steps.isNotEmpty || m.work != null) answer,
        TutorQuestionCard(key: ObjectKey(asked), chat: widget.chat, message: m, index: i),
      ]);
    }
    if (!last || widget.chat.busy || m.failed || m.next.isEmpty) return answer;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      answer,
      NextQuestions(questions: m.next, onAsk: widget.ai.provider?.state == ProviderState.ready ? _send : null),
    ]);
  }

  /// One source of an answer: its number (as in the text), where it is (opens the place with the words lit up), what it says there
  /// as the note has it, and a warning, with why, when it does not seem to say what the answer says.
  Widget _sourceRow(CitedSource src, int i, int n, ColorScheme scheme, TextStyle small, String Function(KnownMark) label, void Function(KnownMark, String) open) {
    final reason = src.reason;
    // (long-press on a citation of handwriting, or the button beside it: what was read there)
    final read = !src.handwriting || src.quote.isEmpty || widget.onShowReading == null ? null : () => widget.onShowReading!(src.mark.noteId.isEmpty ? null : src.mark.noteId, src.mark.page, src.quote);
    final why = reason == null
        ? null
        : reason.startsWith('numbers:')
            ? '${tr('The passage does not have this number:')} ${reason.substring(8)}'
            : tr('The passage has few of the words of the statement: it may say it differently, or not at all.');
    return Padding(
      key: ValueKey('assistant-source-row-$i-$n'),
      padding: const EdgeInsets.only(top: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 22, child: Text.verbatim('${n + 1}', style: small.copyWith(fontWeight: FontWeight.w500))),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              GestureDetector(
                onLongPress: read,
                child: ActionChip(
                key: ValueKey('assistant-cite-$i-$n'),
                avatar: why != null
                    ? Icon(Symbols.warning_amber_rounded, size: 16, color: scheme.error, key: ValueKey('assistant-cite-doubt-$i-$n'))
                    : src.handwriting
                        ? Icon(Symbols.draw, size: 16, key: ValueKey('assistant-cite-ink-$i-$n'))
                        : null,
                // (a screen reader is told what the sign of a moment means, not its shape)
                label: src.mark.at == null ? Text.verbatim(label(src.mark)) : Text.verbatim(label(src.mark), semanticsLabel: '${tr('Play from here')}, ${label(src.mark).replaceAll(spokenMark, '')}'),
                // (a tooltip would take the long press)
                tooltip: src.handwriting && read == null ? tr('Read from handwriting by the app: it can be misread.') : null,
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                onPressed: () => open(src.mark, src.quote),
              )),
              if (read != null) IconButton(key: ValueKey('assistant-read-$i-$n'), icon: const Icon(Symbols.text_snippet, size: 16), tooltip: tr('What the AI read'), onPressed: read),
            ]),
            for (final e in src.evidence)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: ChatText(e, color: scheme.onSurfaceVariant, fontSize: 12),
              ),
            if (why != null)
              Text(
                '$why${src.better == null ? '' : ' ${tr('Perhaps')}: ${label(src.better!)}'}',
                key: ValueKey('assistant-source-why-$i-$n'),
                style: TextStyle(fontSize: 12, color: scheme.error),
              ),
          ]),
        ),
      ]),
    );
  }

  /// Goes to a source an answer names: the note and page, with [quote] (a few words of it) lit up.
  void _openSource(KnownMark k, String quote) {
    final at = k.at;
    if (at != null && widget.onPlayMoment != null) {
      widget.onPlayMoment!(k.noteId.isEmpty ? null : k.noteId, k.audioId, at);
    } else if (k.noteId.isNotEmpty && widget.onOpenSource != null) {
      widget.onOpenSource!(k.noteId, k.page, quote: quote.isEmpty ? null : quote);
    } else if (k.page != null && quote.isNotEmpty && widget.onShowPassage != null) {
      widget.onShowPassage!(k.page!, quote);
    } else if (k.page != null && widget.onJumpToPage != null) {
      widget.onJumpToPage!(k.page!);
    }
  }

  /// The answers whose list of sources is shown whole (the first few are shown otherwise).
  final _allSources = <int>{};

  /// Where the answer says it comes from: the passages it names, each opening its place, marked when the passage does not seem to
  /// say what the answer says there; and a word when it names nothing, or something it was not given.
  List<Widget> _sourcesOf(BuildContext context, ChatMessage m, int i, ColorScheme scheme) {
    final check = m.check!;
    final small = TextStyle(fontSize: 12, color: scheme.onSurfaceVariant);
    final open = _openSource;

    String label(KnownMark k) => k.at != null && k.title.isNotEmpty
        ? '${k.title}, $spokenMark${clockText(k.at! / 1000)}'
        : k.title.isEmpty
        ? (k.page == null ? k.mark : '${tr('p.')} ${k.page! + 1}')
        : (k.page == null ? k.title : '${k.title}, ${tr('p.')} ${k.page! + 1}');

    return [
      if (check.cited)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.verbatim(m.web.isEmpty ? '${tr('Sources')}:' : tr('From your notes'), style: small.copyWith(fontWeight: FontWeight.w500)),
            for (var n = 0; n < (_allSources.contains(i) ? check.sources.length : math.min(check.sources.length, 4)); n++)
              _sourceRow(check.sources[n], i, n, scheme, small, label, open),
            if (check.sources.length > 4 && !_allSources.contains(i))
              TextButton(
                key: ValueKey('assistant-all-sources-$i'),
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: EdgeInsets.zero),
                onPressed: () => setState(() => _allSources.add(i)),
                child: Text(tr('Show all {n} sources', {'n': '${check.sources.length}'})),
              ),
            if (check.unsourced > 0)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  tr('Statements with no source named: {n}', {'n': '${check.unsourced}'}),
                  key: ValueKey('assistant-nosource-$i'),
                  style: small,
                ),
              ),
          ]),
        )
      else if (m.known.isNotEmpty && m.web.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(tr('This answer names no passage of your notes: it may come from the model, not from them.'), key: ValueKey('assistant-uncited-$i'), style: small),
        ),
      if (check.usesHandwriting)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(tr('Part of this was read from handwriting by the app: it can contain a misread word or digit.'), key: ValueKey('assistant-handwriting-$i'), style: small),
        ),
      if (check.unknown.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('${tr('Named, but not among what was read')}: ${check.unknown.join(', ')}', key: ValueKey('assistant-unknown-cite-$i'), style: TextStyle(fontSize: 12, color: scheme.error)),
        ),
    ];
  }

  /// What the model was given for an answer: the person can see why it said what it said (or why it missed something).
  void _showGiven(BuildContext context, String given) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('What the assistant read')),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(child: SelectableText(given, key: const ValueKey('assistant-given-text'), style: const TextStyle(fontSize: 13))),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Close')))],
      ),
    );
  }

  Widget _footer(BuildContext context, TextModelProvider? provider, AssistantChat chat) => AvailabilityBuilder(
        part: AppScope.maybeOf(context)?.loadingOf(provider),
        ready: () => provider?.state == ProviderState.ready || provider?.state == ProviderState.downloading,
        because: () => provider?.reason ?? '',
        // (a model that is only not read yet is not offered for download, and a key not yet read is not missing)
        builder: (context, a) => a is Loading ? const Padding(padding: EdgeInsets.all(12), child: LoadingLine()) : _footerNow(context, provider, chat),
      );

  Widget _footerNow(BuildContext context, TextModelProvider? provider, AssistantChat chat) {
    final scheme = Theme.of(context).colorScheme;
    final state = provider?.state;
    if (provider == null || state == ProviderState.unavailable) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text(provider?.reason ?? 'No AI provider is set up. Choose one in the Settings.',
            key: const ValueKey('assistant-unavailable'), style: TextStyle(color: scheme.error)),
      );
    }
    if (state == ProviderState.needsDownload || state == ProviderState.downloading) {
      final download = provider is DownloadableModel ? provider as DownloadableModel : null;
      return Padding(
        padding: const EdgeInsets.all(12),
        child: state == ProviderState.downloading
            ? Row(children: [
                Expanded(child: LinearProgressIndicator(value: (download?.progress ?? 0) > 0 ? download!.progress : null)),
                const SizedBox(width: 12),
                Text('${((download?.progress ?? 0) * 100).round()}%'),
              ])
            : Row(children: [
                Expanded(
                  child: Text.verbatim(tr('The model has to be downloaded first (about {size} GB).', {'size': ((download?.sizeMb ?? 0) / 1000).toStringAsFixed(1)}),
                      style: TextStyle(color: scheme.onSurfaceVariant)),
                ),
                FilledButton(key: const ValueKey('assistant-download'), onPressed: provider.prepare, child: const Text('Download')),
              ]),
      );
    }
    if (chat.cardMode) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(12, 8, 8, chat.agent == null ? 8 : 0),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (_offered.isNotEmpty)
          Padding(
            key: const ValueKey('assistant-mentions'),
            padding: const EdgeInsetsDirectional.only(bottom: 6, end: 4),
            child: Material(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: Column(children: [
              for (final n in _offered)
                ListTile(
                  key: ValueKey('assistant-mention-${n.id}'),
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  leading: const Icon(Symbols.description, size: 18),
                  title: Text.verbatim(n.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => _pick(n),
                ),
            ]),
            ),
          ),
        if (_attached.isNotEmpty)
          Padding(
            key: const ValueKey('assistant-attached-images'),
            padding: const EdgeInsets.only(bottom: 6),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < _attached.length; i++)
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: scheme.outlineVariant),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Image.memory(_attached[i].bytes, fit: BoxFit.cover),
                        ),
                        PositionedDirectional(
                          top: -4,
                          end: -4,
                          child: Material(
                            color: scheme.surface,
                            shape: CircleBorder(side: BorderSide(color: scheme.outlineVariant)),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              key: ValueKey('assistant-attached-remove-$i'),
                              onTap: chat.busy ? null : () => setState(() => _attached.removeAt(i)),
                              child: Tooltip(
                                message: tr('Remove'),
                                child: Padding(
                                  padding: const EdgeInsets.all(2),
                                  child: Icon(Symbols.close, size: 12, color: scheme.onSurface),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        if (_quote.value case final q? when !q.isEmpty) _quoteChip(context, q),
        Row(children: [
        Expanded(
          child: TextField(
            key: const ValueKey('assistant-input'),
            controller: _input,
            minLines: 1,
            maxLines: 4,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => _send(),
            decoration: InputDecoration(hintText: chat.tutor ? tr('Answer, or ask something') : chat.messages.isEmpty && widget.desk != null && chat.mayEdit && chat.canRunJobs ? tr('Ask, or say what to make') : chat.agent != null && chat.mayEdit ? tr('Ask, or say what to change') : tr('Ask a question...'), border: OutlineInputBorder(), isDense: true),
          ),
        ),
        if (widget.ai.canSeeImages)
          IconButton(
            key: const ValueKey('assistant-attach-image'),
            tooltip: tr('Attach a picture'),
            icon: const Icon(Symbols.add_photo_alternate, size: 20),
            onPressed: chat.busy ? null : _pickImages,
          ),
        if (chat.lookup != null)
          IconButton(
            key: const ValueKey('assistant-mention'),
            tooltip: tr('Refer to a note (@)'),
            icon: const Icon(Symbols.alternate_email, size: 20),
            onPressed: () {
              final t = _input.text;
              _input.value = TextEditingValue(text: t.isEmpty || t.endsWith(' ') ? '$t@' : '$t @', selection: TextSelection.collapsed(offset: t.isEmpty || t.endsWith(' ') ? t.length + 1 : t.length + 2));
            },
          ),
        const SizedBox(width: 4),
        if (chat.busy)
          IconButton.filledTonal(key: const ValueKey('assistant-stop'), tooltip: tr('Stop'), icon: const Icon(Symbols.stop), onPressed: chat.stop)
        else
          IconButton.filled(key: const ValueKey('assistant-send'), tooltip: tr('Ask'), icon: const Icon(Symbols.arrow_upward), onPressed: _send),
        ]),
        // (not while an answer runs: the words are on the card then, and on a small phone with large text there is no room to spare)
        if (chat.webOnce && !chat.busy)
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 4),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text('For this question only. You see the search words before they are sent.', key: const ValueKey('assistant-web-note'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ),
          ),
        if (chat.canTutor || chat.canUseWeb)
          // (the two go under each other where there is no room beside one another)
          SizedBox(
            width: double.infinity,
            child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: Paper.gapM, children: [
              Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: Paper.gapM, children: [
                if (chat.canTutor)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(child: _tutorSwitch(context, chat)),
                    // (also while a conversation goes on)
                    if (chat.tutor && widget.tutorKnows != null)
                      IconButton(
                        key: const ValueKey('assistant-tutor-knows-button'),
                        tooltip: tr('What the tutor knows about you'),
                        icon: const Icon(Symbols.person_search, size: 20),
                        onPressed: () => setState(() => _knows = true),
                      ),
                  ]),
                if (chat.canUseWeb) WebButton(on: chat.webOnce, onTap: chat.busy ? null : () => chat.webOnce = !chat.webOnce),
              ]),
              // (on a phone with Web beside it there is room for the lock's sign only)
              if (chat.agent != null) _lock(context, chat, short: chat.canUseWeb && MediaQuery.sizeOf(context).width < 600),
            ]),
          )
        else if (chat.agent != null)
          _lock(context, chat),
      ]),
    );
  }
}
