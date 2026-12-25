import 'ai_texts.dart';
import '../util/user_message.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'ai_prompt.dart';
import 'ai_service.dart';
import 'chat_scope.dart';
import 'document_index.dart';
import 'note_agent.dart';
import 'note_knowledge.dart';
import 'note_lookup.dart';
import 'scoped_api.dart';
import 'retrieval_gate.dart';
import 'search_passages.dart';
import 'selection_reading.dart';
import 'flashcards.dart';
import '../transcript/spoken.dart' show spokenMark;
import 'text_provider.dart';
import '../extensions/extension_host.dart';
import 'citations.dart';
import '../extensions/extension_manifest.dart';
import '../extensions/notes_read_api.dart';
import '../l10n/language.dart';
import '../data/hidden_text.dart';

/// How well what was found in the notes fits a question: something does, only something close was found, or nothing.
enum NotesFit { good, weak, nothing }

/// One message of the conversation with the assistant.
class ChatMessage {
  final bool fromUser;
  String text;

  /// Pages (zero-based) the answer drew on, most relevant first.
  List<int> pages;

  /// For a conversation about all notes: the notes (and pages) the answer drew on.
  List<ChatSource> sources;

  /// What the assistant did, or wants to do, on the way to this answer.
  List<AgentStep> steps = const [];
  bool failed;

  /// For a question: the notes it refers to with `@Title`.
  List<NoteRef> refs = const [];

  /// For a question about a selection: what was selected and where (kept in memory for this session).
  SelectionReading? quote;

  /// Pictures attached to this user message (kept in memory for this session).
  List<AiImage> images = const [];

  /// The answer stopped at the most it could write: the rest can be asked for ([AssistantChat.continueAnswer]).
  bool cutOff = false;

  /// For a conversation about all notes: how many notes the answer looked at (0: it needed none); null when not known or not about notes.
  int? notesLooked;

  /// How many notes were matched by their words alone, as the sentence model has not read them yet.
  int byWords = 0;

  /// For an overview: how many notes it is about ([notesLooked] of them were given); 0 for any other answer.
  int notesOf = 0;

  /// Whether the notes had something that fits the question.
  NotesFit fit = NotesFit.good;

  /// What the model was given to answer from (the note, the passages), for the person to look at.
  String given = '';

  /// The prompt this answer was written to (to ask for the rest of it).
  AiPrompt? prompt;

  /// The passages the model was given, as they were marked: what its citations can name.
  List<KnownMark> known = const [];

  AnswerCheck? _check;

  /// Statements whose passage was found to say the same by meaning (see [meaningAgrees]); their words are not held against them.
  final Set<String> agreed = {};

  /// The check of an answer that was kept from before.
  AnswerCheck? restoredCheck;
  String? _checked;

  /// Which of those the answer names, and whether they say what it says (see [checkAnswer]); null until the answer is there.
  AnswerCheck? get check {
    if (fromUser || failed || text.isEmpty) return null;
    // (a conversation that was kept has the check it had, not the passages to make it again)
    if (known.isEmpty) return restoredCheck;
    final key = '${text.length}:${given.length}:${known.length}:${text.hashCode}:${agreed.length}';
    if (_checked != key) {
      _checked = key;
      _check = checkAnswer(text, given, known, agreed: agreed);
    }
    return _check;
  }

  /// For an answer: the notes it drew on. It is not given along again when the sources no longer have one of them.
  Set<String>? drew;

  /// Set on an empty message that stands for one that draws on a locked note (see [HiddenText]).
  String? hidden;

  /// With [hidden]: the locked note was deleted for good, so what it stands for cannot come back.
  bool gone = false;

  ChatMessage(this.fromUser, this.text, {this.pages = const [], this.sources = const [], this.failed = false});

  /// What of it is kept with the conversation.
  Map<String, Object?> toJson() => {
        'u': fromUser,
        't': text,
        if (pages.isNotEmpty) 'p': pages,
        if (failed) 'f': true,
        if (notesLooked != null) 'n': notesLooked,
        if (byWords > 0) 'w': byWords,
        if (notesOf > 0) 'o': notesOf,
        if (fit != NotesFit.good) 'f': fit.name,
        if (check != null && check!.cited) 'c': check!.toJson(),
        if (drew != null) 'r': drew!.toList(),
        'h': ?hidden,
        if (gone) 'g': true,
      };

  static ChatMessage fromJson(Map<Object?, Object?> m) => ChatMessage(m['u'] == true, '${m['t'] ?? ''}', pages: [for (final p in (m['p'] as List? ?? const [])) if (p is num) p.toInt()], failed: m['f'] == true)
    ..notesLooked = m['n'] is num ? (m['n'] as num).toInt() : null
    ..byWords = m['w'] is num ? (m['w'] as num).toInt() : 0
    ..notesOf = m['o'] is num ? (m['o'] as num).toInt() : 0
    ..fit = NotesFit.values.where((v) => v.name == m['f']).firstOrNull ?? NotesFit.good
    ..restoredCheck = m['c'] is Map ? AnswerCheck.fromJson(m['c'] as Map) : null
    ..drew = m['r'] is List ? {for (final r in m['r'] as List) '$r'} : null
    ..hidden = m['h'] is String ? m['h'] as String : null
    ..gone = m['g'] == true;
}

/// Where the person is in the note when they ask (the page they look at, what they selected): told to the model with the passages, so
/// that "this page" and "explain this" mean something.
class NoteContext {
  final String title;

  /// Zero-based, null when not known.
  final int? page;
  final int pageCount;
  final String? selected;
  const NoteContext({this.title = '', this.page, this.pageCount = 0, this.selected});
}

/// What was read for a question: the passages and what is said about them.
class _Read {
  final Excerpts excerpts;

  /// The places the passages are marked with.
  final List<KnownMark> marks;

  /// What the model is given: a few lines about the note and what of it this is, then the passages.
  final String text;

  /// Pictures of visual pages attached automatically for vision-capable providers.
  final List<AiImage> images;

  /// Zero-based page numbers whose images were attached.
  final List<int> visualPages;

  const _Read(this.excerpts, this.text, this.marks, {this.images = const [], this.visualPages = const []});
}

/// A note (and the page in it, zero-based) that an answer drew on.
class ChatSource {
  final String noteId;
  final String title;
  final int? page;
  const ChatSource(this.noteId, this.title, this.page);
}

/// A conversation with the assistant about one document. Each question is
/// answered from the passages of the document that matter for it (see
/// [DocumentIndex.select]), with what was said before as the history.
class AssistantChat extends ChangeNotifier {
  final AiService ai;

  /// The text of the document as it is now (read again for every question: the
  /// note may have changed).
  final Future<DocumentIndex> Function()? index;

  /// Set for a conversation about all notes: the passages come from here (the notes closest to the question), not from [index].
  final NoteKnowledge? knowledge;

  /// Where the flashcards are kept (with the note), so that they are made once: the cards as JSON, read, written and dropped.
  final Future<String?> Function()? loadCards;
  final Future<void> Function(String json)? saveCards;
  final Future<void> Function()? dropCards;

  /// What the assistant can act on; null: it can only answer.
  final NoteAgent? agent;

  /// Where the person is in the note when they ask; null: nothing is told about that.
  final NoteContext Function()? whereAmI;

  /// Reads a text with the sentence model (null when there is none), and the vectors kept for the passages of the note from before.
  final Future<Float32List?> Function(String text)? embed;
  final Future<Map<String, Float32List>> Function()? keptVectors;

  /// What [embed] made of the passages of the note, by their text: read once for the conversation.
  final Map<String, Float32List> _vectors = {};
  bool _keptLoaded = false;

  /// How many passages are read with the sentence model at most for one question (the rest, by their words, until a later question).
  static const _embedPerQuestion = 32;

  /// Where the conversation is kept between openings of the note (on this device only: it is not part of the note, which may be
  /// shared); null: it is not kept. [saveChat] with null forgets it.
  final Future<String?> Function()? loadChat;
  final Future<void> Function(String? json)? saveChat;

  /// How many messages are kept.
  static const _keptMessages = 30;

  /// What the assistant may do without asking, in every conversation: the assistant of all notes reads all notes for every question
  /// anyway, so reading one more by its id is not asked about.
  final Set<ExtensionPermission> granted;

  /// Finds and reads the notes a question may refer to with `@`; null: no mentions.
  final NoteLookup? lookup;

  /// What the notes of the question being answered say (see [ask]); read for that question only.
  String _mention = '';

  /// Their titles.
  List<String> _mentioned = const [];

  /// Renders pictures of page [page] (zero-based) for a vision-capable model; null when the note has no pages or no renderer.
  final Future<List<AiImage>> Function(int page)? pageImages;

  /// Loads a single placed image by its id (as returned by `images.list`); null when unavailable.
  final Future<AiImage?> Function(String id)? imageById;

  /// Zero-based pages that contain visual content (diagrams, images, strokes, or PDF pages).
  final Set<int> Function()? visualPages;

  /// Told after a tool changed something (a note was made or filed, a task added), so that what is on screen shows it.
  final void Function()? onChanged;

  AssistantChat({required this.ai, this.index, this.knowledge, this.loadCards, this.saveCards, this.dropCards, this.agent, bool acting = false, this.onActingChanged, this.whereAmI, this.embed, this.keptVectors, this.loadChat, this.saveChat, this.granted = const {}, this.onChanged, this.lookup, this.pageImages, this.imageById, this.visualPages, this.scoping, this.seal})
      : _acting = acting,
        _scope = scoping?.initial,
        assert(index != null || knowledge != null) {
    _locks = seal?.changes.listen((_) {
      _lockEvents++;
      _sifting = _locksChanged();
    });
  }

  /// What keeps the text of locked notes out of the conversation; null: nothing does.
  final ChatSeal? seal;
  StreamSubscription<void>? _locks;
  int _lockEvents = 0;

  /// The last look at the messages for locked notes, waited for before the history of a question is taken.
  Future<void>? _sifting;

  /// A note was put away or opened: the messages that draw on it leave the conversation, or come back.
  Future<void> _locksChanged() async {
    try {
      // (while an answer is being written, only what it was given as history is looked at; it stops if some of that is to go. The answer
      // itself is looked at when it is kept)
      final hid = await _sift(_busy ? messages.length - 2 : messages.length);
      if (_busy && hid) stop();
      final chosen = _scope;
      if (scoping != null && chosen != null) {
        final next = ChatScope.fromJson(await seal!.scope(chosen.toJson()));
        if (identical(_scope, chosen)) _scope = next;
      }
      notifyListeners();
    } catch (e) {
      debugPrint('the conversation could not be checked for locked notes: $e');
    }
  }

  /// Puts placeholders for the messages among the first [upTo] that draw on a locked note, and back what may be read again. True when
  /// some went.
  Future<bool> _sift(int upTo) async {
    final seal = this.seal;
    if (seal == null || _disposed || upTo <= 0) return false;
    final before = messages.take(upTo).toList();
    final was = [for (final m in before) m.toJson()];
    final now = await seal.messages(was);
    var changed = false, hid = false;
    for (var i = 0; i < before.length && i < now.length; i++) {
      if (now[i]['h'] == was[i]['h'] && now[i]['g'] == was[i]['g']) continue;
      final at = messages.indexOf(before[i]);
      if (at < 0) continue;
      messages[at] = ChatMessage.fromJson(now[i]);
      changed = true;
      hid = hid || (now[i]['h'] != null && was[i]['h'] == null);
    }
    if (changed) {
      // (a prompt kept to ask for the rest of an answer has the history it was written after)
      for (final m in messages) {
        m
          ..prompt = null
          ..cutOff = false;
      }
      if (!_busy) _keepChat();
      notifyListeners();
    }
    return hid;
  }

  /// What makes the sources of the conversation the person's choice; null: they are not.
  final ScopeSource? scoping;

  /// The sources chosen; null without [scoping].
  ChatScope? get scope => _scope;
  ChatScope? _scope;

  set scope(ChatScope? chosen) {
    if (scoping == null || chosen == null) return;
    _scope = chosen;
    _keepChat();
    notifyListeners();
  }

  /// Where the passages come from when they are not those of the open note alone: [knowledge], or with other sources chosen than the open
  /// note, what [scoping] reads with.
  NoteKnowledge? get _reading => knowledge ?? (scoping != null && !_scope!.onlyHere ? scoping!.knowledge : null);

  /// The notes the question being answered may draw on; null: the sources are not limited.
  Set<String>? _within;

  /// What the notes are called in the marks of this conversation, by their ids: the title, and for a second note of the same title (as a
  /// citation reads it) its folder or a letter with it, so that a mark names one note.
  final _names = <String, String>{};

  String _nameOf(String id, String title, String folder) {
    if (title.trim().isEmpty) title = tr('Untitled');
    final had = _names[id];
    if (had != null && had.startsWith(title)) return had;
    final taken = {for (final e in _names.entries) if (e.key != id) normalMark(e.value)};
    var name = title;
    if (taken.contains(normalMark(name)) && folder.trim().isNotEmpty) name = '$title (${folder.trim()})';
    for (var c = 0; taken.contains(normalMark(name)); c++) {
      name = '$title (${c < 25 ? String.fromCharCode(66 + c) : 'N$c'})';
    }
    return _names[id] = name;
  }

  /// The notes the tools gave the text of in the question being answered.
  final _gave = <String>{};

  /// Whether the assistant acts on the note ([agent]) instead of only answering. Nothing is done without asking.
  bool get acting => _acting && agent != null;
  bool _acting;
  set acting(bool on) {
    if (on == _acting) return;
    _acting = on;
    onActingChanged?.call(on);
    notifyListeners();
  }

  /// Told when the person switches between answering and acting, to keep the choice for the next note.
  final void Function(bool acting)? onActingChanged;

  /// Takes the flashcards that were kept from before, if there are any.
  Future<void> restoreCards() async {
    try {
      final json = await loadCards?.call();
      if (json == null || deck != null || _disposed) return;
      final cards = [
        for (final m in (jsonDecode(json) as List).whereType<Map>())
          Flashcard(m['q'] as String, m['a'] as String, page: (m['p'] as num?)?.toInt()),
      ];
      if (cards.isNotEmpty) {
        deck = FlashcardDeck(cards);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('reading the kept flashcards failed: $e');
    }
  }

  /// Takes the conversation that was kept from before, if there is one and nothing was asked yet.
  Future<void> restoreChat() async {
    try {
      final json = await loadChat?.call();
      if (json == null || messages.isNotEmpty || _disposed) return;
      // (a list of messages, or with the sources that were chosen: {s: sources, m: messages})
      var kept = jsonDecode(json);
      if (kept is Map) {
        if (scoping != null) _scope = ChatScope.fromJson(kept['s']);
        kept = kept['m'];
      }
      messages.addAll((kept as List).whereType<Map>().map(ChatMessage.fromJson));
      // (a question without its answer cannot be gone on from)
      if (messages.isNotEmpty && messages.last.fromUser) messages.removeLast();
      notifyListeners();
    } catch (e) {
      debugPrint('reading the kept conversation failed: $e');
    }
  }

  void _keepChat() {
    final save = saveChat;
    if (save == null) return;
    final kept = messages.length > _keptMessages ? messages.sublist(messages.length - _keptMessages) : messages;
    // (from a question on, so that questions and answers stay in pairs)
    final from = kept.isNotEmpty && !kept.first.fromUser ? 1 : 0;
    save(ScopeSource.encode(_scope, scoping?.initial, [
      if (kept.length > from)
        for (final m in kept.skip(from)) m.toJson(),
    ]));
  }

  static String encodeFlashcards(List<Flashcard> cards) =>
      jsonEncode([for (final c in cards) {'q': c.front, 'a': c.back, if (c.page != null) 'p': c.page}]);

  final List<ChatMessage> messages = [];
  bool _busy = false;
  bool get busy => _busy;

  /// What the assistant is doing, for the person: reading the document, writing.
  String status = '';
  AiCancel? _cancel;
  bool _disposed = false;

  /// How many earlier messages are given along, and how long each may be.
  static const _historyMessages = 10;
  static const _historyLength = 700;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  void stop() {
    _cancel?.cancel();
    _deny();
  }

  /// What was allowed for the whole conversation (and [granted]).
  late final Set<ExtensionPermission> _allowed = {...granted};

  /// What was allowed for this one question only (a permission that reaches the notes other than this one is not kept for the chat
  /// when the AI is in the cloud).
  final Set<ExtensionPermission> _thisTurn = {};

  /// The provider that answers, when it may send what it is given off this device; null for one on the device.
  OffDevice? get cloud {
    final p = ai.provider;
    return p is OffDevice && (p as OffDevice).sendsOffDevice ? p as OffDevice : null;
  }

  /// Whether [permission] must be asked again for each question: it lets the assistant read other notes, and the AI is in the cloud.
  bool asksEachTurn(ExtensionPermission permission) => permission == ExtensionPermission.notesReadAll && cloud != null;

  bool _covered(ExtensionPermission permission) => granted.contains(permission) || (_allowed.contains(permission) && !asksEachTurn(permission)) || _thisTurn.contains(permission);

  /// Where the answer of the person to the question that is open goes.
  Completer<AgentChoice>? _choice;

  void _deny() => decide(AgentChoice.deny);

  /// The person's answer to the question that is open.
  void decide(AgentChoice choice) {
    final open = _choice;
    if (open == null || open.isCompleted) return;
    open.complete(choice);
  }

  void clear() {
    stop();
    _thisTurn.clear();
    _allowed
      ..clear()
      ..addAll(granted);
    messages.clear();
    _names.clear();
    saveChat?.call(ScopeSource.encode(_scope, scoping?.initial, const []));
    notifyListeners();
  }

  /// Puts back the messages that [clear] took away.
  void restoreMessages(List<ChatMessage> before) {
    if (messages.isNotEmpty) return;
    messages.addAll(before);
    _keepChat();
    notifyListeners();
    if (seal != null) _sifting = _locksChanged();
  }

  /// Whether the flashcards show instead of the conversation.
  bool cardMode = false;

  /// The cards made from the document, being studied; null before any were made.
  FlashcardDeck? deck;

  /// Why the last try at making cards failed.
  String? cardError;

  void openFlashcards([bool open = true]) {
    cardMode = open;
    notifyListeners();
  }

  /// Drops the cards, back to the start of the flashcards.
  void discardCards() {
    deck?.dispose();
    deck = null;
    cardError = null;
    dropCards?.call();
    notifyListeners();
  }

  /// Makes about [count] flashcards from the whole document (an even spread of it when it is long).
  Future<void> makeFlashcards(int count) async {
    if (_busy) return;
    _busy = true;
    cardError = null;
    status = tr('Reading the document...');
    final cancel = _cancel = AiCancel();
    notifyListeners();
    try {
      // (cards of what was said are asked for where the recording is, so that each has its moment)
      final doc = (await index!()).written;
      if (doc.isEmpty) throw StateError(tr('The document has no text to make flashcards from.'));
      // (a long document is read whole, part by part, by the flashcard request)
      final excerpts = doc.select('', ai.readLimit);
      status = tr('Writing flashcards...');
      notifyListeners();
      var written = '';
      final answer = await ai.flashcards(excerpts.text, count, cancel: cancel, onProgress: (line) {
        status = line;
        notifyListeners();
      }, onPartial: (partial) {
        written = partial;
        final n = parseFlashcards(partial).length;
        status = n == 0 ? tr('Writing flashcards...') : tr('Writing flashcards... ({n} so far)', {'n': n});
        notifyListeners();
      });
      final cards = parseFlashcards(answer.isEmpty ? written : answer);
      if (cards.isEmpty) {
        throw StateError(cancel.cancelled ? tr('(stopped)') : tr('The model did not make any flashcards. Try again.'));
      }
      deck?.dispose();
      final kept = cards.length > count ? cards.sublist(0, count) : cards;
      deck = FlashcardDeck(kept);
      saveCards?.call(encodeFlashcards(kept));
    } catch (e) {
      cardError = userMessage(e);
    } finally {
      _busy = false;
      status = '';
      notifyListeners();
    }
  }

  /// [plain]: an answer from this note alone, whatever the chat is set to: nothing is changed or asked for, no other notes are read and
  /// what was said before is not given along (the coach asks so).
  Future<void> ask(String question, {List<NoteRef> refs = const [], List<AiImage> images = const [], SelectionReading? quote, bool plain = false}) async {
    final before = messages.length;
    await _askOnce(question, refs: refs, images: images, quote: quote, plain: plain);
    if (messages.length == before + 2) await _verifyMeaning(messages.last);
  }

  Future<void> _askOnce(String question, {List<NoteRef> refs = const [], List<AiImage> images = const [], SelectionReading? quote, bool plain = false}) async {
    final raw = question.trim();
    if ((raw.isEmpty && images.isEmpty) || _busy) return;
    final shown = raw.isEmpty ? tr('Explain this image.') : raw;
    // (the passage the question is about goes to the model with it; the conversation shows the question and the quote beside it)
    final q = quote == null || quote.isEmpty ? shown : '${quote.asContext}\n\n$shown';
    final earlier = messages.length;
    messages.add(ChatMessage(true, shown)
      ..refs = refs
      ..quote = quote
      ..images = images);
    final answer = ChatMessage(false, '');
    messages.add(answer);
    _busy = true;
    _thisTurn.clear();
    status = tr('Reading the document...');
    final cancel = _cancel = AiCancel();
    notifyListeners();
    var previous = '';
    final locksBefore = _lockEvents;
    try {
      // (before the history is taken: an earlier answer from a source that is switched off now is not given along. After [_busy] is set: a
      // second question must not get in while this waits.)
      _within = null;
      _gave.clear();
      // (a note locked since the last question)
      await _sifting;
      previous = messages.take(earlier).where((m) => m.fromUser && m.hidden == null).lastOrNull?.text ?? '';
      final scoping = plain ? null : this.scoping;
      if (scoping != null && (!_scope!.onlyHere || messages.any((m) => m.drew != null))) {
        if (!_scope!.onlyHere) await scoping.save?.call();
        _within = {...await _scope!.notes(scoping.notes), for (final r in refs) r.id};
      }
      final history = plain ? <AiTurn>[] : _history(upTo: earlier, includeLastUserImages: images.isEmpty);
      _mention = await _mentions(refs, q);
      _mentioned = [for (final r in refs) if (r.title.isNotEmpty) r.title];
      final knowledge = plain ? null : _reading;
      final agent = plain ? null : this.agent;
      if (acting && agent != null) {
        await _act(agent, q, previous, history, answer, cancel, attachedImages: images);
        return;
      }
      // a model that takes tools and has room for what they give back may read more of the note than the passages it is given
      // (a greeting, or work on the answer just given, needs neither the notes nor tools: one plain answer)
      final needs = retrievalNeed(q, hasAnswer: previous.isNotEmpty && messages.length > 2, hasMentions: _mention.isNotEmpty);
      if (knowledge != null && needs == RetrievalNeed.none && !acting) {
        await _askNotes(knowledge, q, previous, history, answer, cancel, attachedImages: images);
        return;
      }
      if (agent != null && ai.canCallTools && !_textCalls && ai.contextChars >= 20000) {
        await _act(agent, q, previous, history, answer, cancel, readOnly: true, attachedImages: images);
        return;
      }
      if (knowledge != null) {
        await _askNotes(knowledge, q, previous, history, answer, cancel, attachedImages: images);
        return;
      }
      final used = history.fold<int>(0, (sum, t) => sum + t.text.length);
      final budget = (ai.contextChars - used).clamp(1500, 1 << 30);
      final read = await _read(q, previous, budget);
      final allImages = [...images, ...read.images];
      answer.pages = read.excerpts.pages.isNotEmpty ? read.excerpts.pages : read.visualPages;
      answer.given = read.text;
      answer.known = read.marks;
      status = tr('Writing...');
      notifyListeners();
      final body = read.excerpts.text.isEmpty && allImages.isEmpty ? '${read.text}\n(The document has no text.)' : read.text;
      final prompt = answer.prompt = ai.conversePrompt(body, q, history: history, images: allImages);
      String text;
      try {
        text = await ai.generate(prompt, maxTokens: ai.answerTokens, cancel: cancel, whole: false, onPartial: (partial) {
          answer.text = partial;
          notifyListeners();
        });
      } on ImagesNotSupported {
        final fallback = answer.prompt = _stripImages(prompt);
        text = await ai.generate(fallback, maxTokens: ai.answerTokens, cancel: cancel, whole: false, onPartial: (partial) {
          answer.text = partial;
          notifyListeners();
        });
      }
      answer.text = text.isEmpty && cancel.cancelled ? answer.text : text;
      answer.cutOff = cancel.cutOff && !cancel.cancelled;
      if (answer.text.trim().isEmpty) {
        answer.text = cancel.cancelled ? tr('(stopped)') : tr('The model gave no answer.');
        answer.failed = !cancel.cancelled;
      }
    } catch (e) {
      answer.text = userMessage(e);
      answer.failed = true;
      answer.pages = const [];
    } finally {
      // (what it drew on, to leave it out of the history once one of those is no source any more)
      if (scoping != null) {
        answer.drew = {
          if (_reading == null || plain) ?scoping?.here else ...[for (final s in answer.sources) s.noteId, for (final k in answer.known) if (k.noteId.isNotEmpty) k.noteId],
          for (final r in refs) r.id,
          ..._gave,
        };
      } else if (refs.isNotEmpty || _gave.isNotEmpty) {
        answer.drew = {for (final r in refs) r.id, ..._gave};
      }
      if (_reading != null && !answer.failed) {
        answer.notesLooked = {for (final s in answer.sources) s.noteId, for (final r in refs) r.id}.length;
      }
      _busy = false;
      status = '';
      if (!_disposed) {
        _keepChat();
        // (a note it drew on may have been locked while it was written)
        if (_lockEvents != locksBefore) _sifting = _locksChanged();
      }
      notifyListeners();
    }
  }

  /// The statements of [answer] that few of the words of their passage fit are compared with it by meaning, with the sentence model:
  /// one put in other words, or in another language than the notes, is not doubted for that. A hint that was wrong is taken back
  /// once the answer is there; nothing is added.
  Future<void> _verifyMeaning(ChatMessage answer) async {
    final read = embed ?? knowledge?.embed ?? scoping?.knowledge.embed;
    final check = answer.check;
    if (read == null || check == null || answer.failed || _disposed) return;
    final weak = [for (final c in check.claims) if (c.doubt == 'words') c].take(8).toList();
    if (weak.isEmpty) return;
    final passages = passagesOf(answer.given, answer.known);
    var changed = false;
    for (final c in weak) {
      var agrees = false;
      for (final s in c.sources) {
        final passage = passageFor(passages, s.mark) ?? '';
        if (passage.isEmpty) continue;
        final r = await meaningAgrees(c.text, passage, read);
        if (r == null) return;
        agrees = agrees || r;
      }
      if (agrees && answer.agreed.add(c.text)) changed = true;
    }
    if (changed && !_disposed) notifyListeners();
  }

  /// How many times the model is asked for one request, and how many calls of one answer are looked at. (A model that goes round in
  /// circles must come to an end, and each call of a good one takes a moment of the person's attention.)
  static const _agentRounds = 8;
  static const _agentCalls = 5;

  /// The tools that read the open note itself, from what the assistant reads anyway ([index]): whole pages, and a search in it (with the
  /// sentence model when there is one), plus visual inspection of pages or pictures when the model supports images. They need no asking.
  List<AgentTool> _noteTools(List<AiImage> roundImages, ChatMessage answer) => [
        AgentTool(
          name: 'note.pages',
          usage: 'note.pages {"from", "to"?} : $notePagesDoes',
          parameters: notePagesArguments,
          describe: (args) => AgentAction(tr('Read pages of the note')),
          run: (api, args) async {
            int? number(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}'.trim());
            final from = number(args['from'] ?? args['page']);
            if (from == null || from < 1) throw ExtensionError('"from" has to be a page number from 1.');
            final to = number(args['to']) ?? from;
            final doc = (await index!()).written;
            final pages = [for (var p = from - 1; p < math.min(to, from + 19); p++) p];
            final e = doc.select('', math.max(2000, ai.contextChars ~/ 2), focus: QuestionFocus(QuestionScope.pages, pages));
            final there = doc.pageCount;
            if (from > there) return 'The note has only $there pages.';
            return e.text.isEmpty ? 'Nothing is written on page${pages.length > 1 ? 's $from to $to' : ' $from'}.' : e.text;
          },
        ),
        AgentTool(
          name: 'note.find',
          usage: 'note.find {"query"} : $noteFindDoes',
          parameters: noteFindArguments,
          describe: (args) => AgentAction(tr('Look for "{text}" in the note', {'text': '${args['query'] ?? ''}'})),
          run: (api, args) async {
            final query = '${args['query'] ?? args.values.firstOrNull ?? ''}'.trim();
            if (query.isEmpty) throw ExtensionError('"query" has to be text.');
            var doc = await index!();
            final embed = this.embed;
            final asked = embed == null ? null : await embed(query);
            if (asked != null) doc = doc.withVectors(await _vectorsOf(doc, query, embed!));
            final e = doc.select(query, math.max(1500, ai.contextChars ~/ 4), queryVector: asked);
            return e.pages.isEmpty && asked == null ? 'Nothing in the note has these words.' : e.text;
          },
        ),
        if (ai.canSeeImages && (pageImages != null || imageById != null))
          AgentTool(
            name: 'note.view',
            usage: 'note.view {"page"?, "imageId"?} : $noteViewDoes',
            parameters: noteViewArguments,
            describe: (args) {
              final p = args['page'];
              return AgentAction(p != null ? tr('Look at page {n}', {'n': '$p'}) : tr('Look at picture'));
            },
            run: (api, args) async {
              final rawId = args['imageId']?.toString().trim();
              if (rawId != null && rawId.isNotEmpty && imageById != null) {
                final img = await imageById!(rawId);
                if (img == null) throw ExtensionError('There is no picture with the id "$rawId".');
                roundImages.add(img);
                return 'Attached picture "$rawId" below.';
              }
              final rawPage = args['page'];
              final pageNum = rawPage is num ? rawPage.toInt() : int.tryParse('${rawPage ?? ''}'.trim());
              if (pageNum == null || pageNum < 1) throw ExtensionError('"page" must be a 1-based page number, or give "imageId".');
              if (pageImages == null) throw ExtensionError('Page rendering is not available here.');
              final loaded = await pageImages!(pageNum - 1);
              if (loaded.isEmpty) return 'Page $pageNum has no visual image available.';
              roundImages.addAll(loaded);
              final label = tr('Page {n}', {'n': pageNum});
              if (!answer.known.any((k) => k.mark == label)) {
                answer.known = [...answer.known, KnownMark(label, page: pageNum - 1)];
                answer.given = '${answer.given}\n\n[$label image]';
              }
              return 'Attached image of $label below.';
            },
          ),
      ];

  /// The tool that opens a group of [agentToolGroups]: what it answers is how to use the tools in it.
  AgentTool _moreTool(List<AgentTool> all, Set<String> open) => AgentTool(
        name: 'tools.more',
        usage: 'tools.more {"group"} : ${AiTexts.moreToolsDoes.fill()} Groups: ${agentToolGroups.keys.join(', ')}.',
        parameters: {
          'type': 'object',
          'properties': {'group': {'type': 'string', 'enum': agentToolGroups.keys.toList()}},
          'required': ['group'],
        },
        describe: (args) => AgentAction(tr('Look at more tools')),
        run: (api, args) async {
          final group = '${args['group'] ?? args.values.firstOrNull ?? ''}'.trim();
          final tools = agentToolGroups[group];
          if (tools == null) throw ExtensionError('There is no group "$group". There are: ${agentToolGroups.keys.join(', ')}.');
          open.add(group);
          return 'These tools can be used now:\n${[for (final t in all) if (tools.$2.contains(t.name)) '- ${t.usage}'].join('\n')}';
        },
      );

  /// Works on [request]: the model answers, and as long as that answer has calls in it, they are done (with leave) and it is told what
  /// came of them. The answer that has no calls is what the person reads. With [readOnly] (the Ask mode) it only answers, and may
  /// read more of the note on the way; nothing is asked of the person and nothing is changed.
  Future<void> _act(NoteAgent agent, String request, String previous, List<AiTurn> history, ChatMessage answer, AiCancel cancel, {bool readOnly = false, List<AiImage> attachedImages = const []}) async {
    // (what the tools may give back in all of this turn, and what the searches and reads of the notes give: the passages to cite)
    _toolLeft = math.max(3000, ai.contextChars ~/ 2);
    final api = agent.api;
    final reading = _reading;
    final reader = reading != null && api is NotesReadApi ? api : null;
    reader?.notesKnowledge = reading;
    reader?.notesScope = scoping == null || _scope!.onlyHere ? null : _within;
    reader?.onNotesSeen = (hits) => _seen(answer, hits);
    reader?.nameOfNote = _nameOf;
    // (also with the open note as the only source, when the tools reach other notes)
    final asked = api is NotesReadApi ? api : null;
    asked?.onNoteGiven = _gave.add;
    final within = _within, scope = _scope;
    final limited = scoping != null && within != null && scope != null && !scope.onlyHere && !scope.on.any((i) => i.kind == ScopeKind.all);
    final here = scoping?.here;
    try {
      await _actRounds(limited ? ScopedNotesApi.agentFor(agent, within, openNote: here) : agent, request, previous, history, answer, cancel, readOnly: readOnly, attachedImages: attachedImages);
    } finally {
      asked?.onNoteGiven = null;
      reader?.notesKnowledge = null;
      reader?.onNotesSeen = null;
      reader?.nameOfNote = null;
      reader?.notesScope = null;
    }
  }

  /// What is left of what the tools may give back in this turn (see [_call]).
  int _toolLeft = 0;

  /// The passages a search or a read of the notes gave to the model, kept as the ones it was given: they may be cited (the marks), they
  /// are the sources of the answer, and the check of the citations reads them.
  void _seen(ChatMessage answer, List<NoteHit> hits) {
    final given = StringBuffer(answer.given);
    for (final h in hits) {
      final title = _names[h.noteId] ?? h.title;
      final mark = '$title - ${h.label}';
      if (!answer.known.any((k) => k.mark == mark)) {
        final said = h.label.startsWith(spokenMark) ? _reading?.momentOf(h.noteId, h.label) : null;
        answer.known = [...answer.known, KnownMark(mark, title: title, page: h.page, noteId: h.noteId, audioId: said?.audioId ?? '', at: said?.at)];
        given.write('\n\n[$mark]\n${h.text}');
      }
      if (!answer.sources.any((o) => o.noteId == h.noteId && o.page == h.page)) answer.sources = [...answer.sources, ChatSource(h.noteId, title, h.page)];
    }
    answer.given = given.toString();
  }

  Future<void> _actRounds(NoteAgent agent, String request, String previous, List<AiTurn> history, ChatMessage answer, AiCancel cancel, {bool readOnly = false, List<AiImage> attachedImages = const []}) async {
    // (the assistant of all notes has no open note: none of the tools that work inside one)
    final knowledge = _reading;
    final allNotes = knowledge != null;
    // (the passages that fit are given with the question whatever the model: they are found on the device in a moment, so the usual
    // question is answered in one round; a model with tools searches again with its own words only when they do not answer it)
    const prefill = true;
    final roundImages = <AiImage>[];
    final all = allNotes ? [for (final t in agent.allTools) if (notesAgentTools.contains(t.name) || t.name.startsWith('ext_')) t] : [...agent.allTools, if (index != null) ..._noteTools(roundImages, answer)];
    final names = {for (final t in all) t.name};
    String? groupOf(String name) => allNotes && notesAgentCore.contains(name) ? null : agentGroupOf(name);
    final open = <String>{};
    bool closed(String group) => !open.contains(group) && agentToolGroups[group]!.$2.any(names.contains);
    final more = _moreTool(all, open);
    // (only reading: the tools that need no more than what the assistant reads anyway)
    bool reads(AgentTool t) => !t.changesNote && t.permission != ExtensionPermission.assistantTool && (t.permission == null || t.permission == ExtensionPermission.noteRead || granted.contains(t.permission));
    List<AgentTool> usable() => readOnly
        ? [for (final t in all) if (reads(t) && groupOf(t.name) == null) t]
        : [for (final t in all) if (groupOf(t.name) == null || open.contains(groupOf(t.name))) t, if (agentToolGroups.keys.any(closed)) more];
    String moreText() => readOnly ? '' : agentMoreTools(open, only: names);
    final userSystem = ai.template(AiTask.assistant).system;
    final canView = ai.canSeeImages && !allNotes && (pageImages != null || imageById != null);
    String systemFor(bool native) => readOnly
        ? askSystem(allNotes ? ai.template(AiTask.notesAssistant).system : userSystem, textTools: native ? null : usable(), allNotes: allNotes, prefilled: prefill, canViewImages: canView)
        : allNotes
            ? notesAgentSystem(tools: native ? null : usable(), more: moreText(), prefilled: prefill)
            : (native ? agentSystemNative(more: moreText(), canViewImages: canView) : agentSystem(usable(), more: moreText(), canViewImages: canView));

    final used = history.fold<int>(0, (sum, t) => sum + t.text.length) + systemFor(_textCalls || !ai.canCallTools).length;
    final budget = (ai.contextChars - used).clamp(1000, 1 << 30);
    final String user0;
    var userImages = <AiImage>[...attachedImages];
    if (allNotes) {
      final given = await _readNotes(knowledge, request, previous, budget, answer);
      user0 = readOnly ? ai.converseNotesPrompt(given, request).user : notesAgentRequest(given, request);
      if (readOnly) answer.prompt = ai.converseNotesPrompt(given, request, history: history, images: userImages);
    } else {
      final read = await _read(request, previous, budget);
      userImages = [...attachedImages, ...read.images];
      answer.pages = read.excerpts.pages.isNotEmpty ? read.excerpts.pages : read.visualPages;
      answer.given = read.text;
      answer.known = read.marks;
      // (what is selected is in what was read, when there is a [whereAmI] to say it)
      user0 = readOnly ? ai.conversePrompt(read.text, request).user : agentRequest(read.text, request, whereAmI == null ? agent.selected?.call()?.trim() : null);
      if (readOnly) answer.prompt = ai.conversePrompt(read.text, request, history: history, images: userImages);
    }
    var user = user0;
    final turns = [...history];
    final done = <String>{};
    var visionStripped = false;
    for (var round = 0; round < _agentRounds; round++) {
      cancel.cutOff = false;
      roundImages.clear();
      status = tr('Thinking...');
      notifyListeners();
      final native = !_textCalls && ai.canCallTools;
      // (a call of a tool that is not at hand is still known by its name: one of a group opens the group, one that would change the note
      // while answering is told why it cannot)
      final tools = [...usable(), for (final t in all) if (!usable().contains(t)) t];
      final String reply;
      final List<AiToolCall> sent;
      final List<AgentCall> calls;
      try {
        if (native) {
          // the service takes the tools with the request and answers with calls: nothing for the model to write as text
          final r = await ai.generateWithTools(
            AiPrompt(system: systemFor(true), user: user, history: turns, exact: true, images: userImages),
            [for (final t in usable()) t.spec],
            maxTokens: math.max(1200, ai.answerTokens),
            cancel: cancel,
            onPartial: (partial) {
              answer.text = partial;
              notifyListeners();
            },
          );
          reply = r.text;
          sent = r.calls;
          calls = [
            for (final c in r.calls) AgentCall(tools.where((t) => t.wire == c.name).firstOrNull?.name ?? c.name, c.args, id: c.id, error: c.error),
          ];
        } else {
          reply = await ai.generate(
            AiPrompt(system: systemFor(false), user: user, history: turns, exact: true, images: userImages),
            maxTokens: math.max(1200, ai.answerTokens),
            cancel: cancel,
            whole: false,
            onPartial: (partial) {
              answer.text = visibleAnswer(partial);
              notifyListeners();
            },
          );
          sent = const [];
          calls = parseToolCalls(reply);
        }
      } on ToolsNotSupported catch (e) {
        // this model or server takes no tools: from now on the calls are written as text (only at the start, before any call was made)
        if (!native || round > 0) rethrow;
        debugPrint('no tools with the request, calls as text instead: $e');
        _textCalls = true;
        round--;
        continue;
      } on ImagesNotSupported {
        if (visionStripped) rethrow;
        visionStripped = true;
        userImages = const [];
        for (var i = 0; i < turns.length; i++) {
          if (turns[i].images.isNotEmpty) {
            turns[i] = AiTurn(turns[i].fromUser, turns[i].text, calls: turns[i].calls, resultOf: turns[i].resultOf);
          }
        }
        if (user == 'Here are the requested image(s):') {
          user = AiTexts.noPictures.fill();
        }
        round--;
        continue;
      }
      if (cancel.cancelled) {
        answer.text = tr('(stopped)');
        return;
      }
      if (calls.isEmpty) {
        answer.text = reply.trim();
        answer.cutOff = cancel.cutOff && !cancel.cancelled;
        if (answer.cutOff) {
          answer.prompt = _continuePrompt(systemFor(false), user, turns, userImages);
        }
        if (answer.text.isEmpty) {
          answer.text = answer.steps.isEmpty ? tr('The model gave no answer.') : tr('Done.');
          answer.failed = answer.steps.isEmpty;
        }
        return;
      }
      answer.text = '';
      final results = <String>[];
      for (final (i, call) in calls.indexed) {
        results.add(i < _agentCalls ? await _call(agent, tools, call, answer, done, readOnly: readOnly, open: open, groupOf: groupOf) : '${call.name}: not done, there were too many calls at once.');
        if (cancel.cancelled) {
          answer.text = tr('(stopped)');
          return;
        }
      }
      if (native) {
        // every call is answered, each under its own id
        if (user.isNotEmpty || userImages.isNotEmpty) turns.add(AiTurn(true, user, images: userImages));
        turns.add(AiTurn(false, reply, calls: sent));
        for (final (i, c) in sent.indexed) {
          turns.add(AiTurn(false, results[i], resultOf: c.id));
        }
        user = roundImages.isEmpty ? '' : 'Here are the requested image(s):';
        userImages = List.of(roundImages);
      } else {
        turns
          ..add(AiTurn(true, user, images: userImages))
          ..add(AiTurn(false, reply));
        user = readOnly ? 'Results:\n${results.join('\n')}\n\nRead more if you need to, otherwise answer the question.' : agentResults(results);
        userImages = List.of(roundImages);
      }
    }
    answer.text = tr('The assistant stopped after {n} rounds without finishing.', {'n': _agentRounds});
  }

  static AiPrompt _continuePrompt(String system, String user, List<AiTurn> turns, List<AiImage> images) {
    if (turns.every((t) => t.calls.isEmpty && t.resultOf == null)) {
      return AiPrompt(system: system, user: user, history: List.of(turns), images: images);
    }
    final plain = <AiTurn>[];
    final results = <String>[];
    void flushResults() {
      if (results.isEmpty) return;
      plain.add(AiTurn(true, 'Tool results:\n${results.join('\n')}'));
      results.clear();
    }

    for (final t in turns) {
      if (t.resultOf != null) {
        results.add(t.text);
        continue;
      }
      flushResults();
      if (t.calls.isNotEmpty) {
        if (t.text.trim().isNotEmpty) plain.add(AiTurn(false, t.text));
      } else {
        plain.add(t);
      }
    }
    flushResults();
    var nextUser = user;
    if (nextUser.isEmpty) {
      if (plain.isNotEmpty && plain.last.fromUser) {
        nextUser = plain.removeLast().text;
      } else {
        nextUser = AiTexts.answerFromTools.fill();
      }
    }
    return AiPrompt(system: system, user: nextUser, history: plain, images: images);
  }

  /// Set once the service has refused tools: the rest of the conversation writes its calls as text.
  bool _textCalls = false;

  /// Does [call], if the person lets it happen. What comes back is for the model.
  Future<String> _call(NoteAgent agent, List<AgentTool> tools, AgentCall call, ChatMessage answer, Set<String> done, {bool readOnly = false, Set<String>? open, String? Function(String name)? groupOf}) async {
    // (a call that cannot be done is shown too, with why: the person should not have to guess what went wrong)
    String failed(String summary, String why) {
      answer.steps = [...answer.steps, AgentStep(null, AgentAction(summary), AgentStepState.failed)..result = why];
      notifyListeners();
      return 'Error: $why';
    }

    if (call.error != null) return failed(tr('A call that could not be read'), call.error!);
    final tool = tools.where((t) => t.name == call.name).firstOrNull;
    if (tool == null) return failed(call.name, 'there is no tool "${call.name}". There are: ${tools.map((t) => t.name).join(', ')}.');
    // (a tool of a group that was not opened, called by its name: it is meant, and the group is open from now on)
    final group = (groupOf ?? agentGroupOf)(tool.name);
    if (group != null) open?.add(group);
    // (asking the person the same thing twice is no use: the model is going round in circles)
    final key = jsonEncode([call.name, call.args]);
    if (done.contains(key)) return '${call.name}: ${AiTexts.repeatedTool.fill()}';
    final AgentAction action;
    try {
      action = tool.describe(call.args);
    } on ExtensionError catch (e) {
      return failed(call.name, '${call.name}: ${e.message}');
    }
    final permission = tool.permissionFor(call.args);
    if (readOnly && (tool.changesNote || (permission != null && permission != ExtensionPermission.noteRead && !granted.contains(permission)))) {
      return failed(action.summary, '${call.name}: ${AiTexts.readOnlyTool.fill()}');
    }
    final ask = permission != null && !_covered(permission) && !(readOnly && permission == ExtensionPermission.noteRead);
    // what it would change is tried on copies first: the person looks at that when asked, and a change that cannot be done is not asked about
    AgentPreview? preview;
    final previewer = tool.preview, copies = agent.copies;
    if (ask && previewer != null && copies != null) {
      final scratch = copies();
      try {
        preview = previewer(scratch, call.args);
      } on ExtensionError catch (e) {
        return failed(action.summary, '${call.name}: ${e.message}');
      } finally {
        for (final c in scratch) {
          c.dispose();
        }
      }
    }
    final step = AgentStep(tool, action, ask ? AgentStepState.asking : AgentStepState.running, permission)..preview = preview;
    answer.steps = [...answer.steps, step];
    if (ask) {
      final choice = await _ask(step);
      if (choice == AgentChoice.deny) {
        step.state = AgentStepState.refused;
        notifyListeners();
        return '${call.name}: the user did not allow this.';
      }
      if (choice == AgentChoice.always || choice == AgentChoice.once && asksEachTurn(permission)) (asksEachTurn(permission) ? _thisTurn : _allowed).add(permission);
      step.state = AgentStepState.running;
    }
    status = action.summary;
    notifyListeners();
    try {
      // (the note as it is, kept first: whatever the assistant does can be gone back from)
      if (tool.changesNote) await agent.beforeChange?.call(action.summary);
      final result = await tool.run(agent.api, call.args);
      if (tool.changesNote) await agent.afterChange?.call(action.summary);
      // (something that needed leave changed something: the lists on screen are to show it)
      if (permission != null && !(readOnly || permission == ExtensionPermission.noteRead || permission == ExtensionPermission.notesReadAll)) onChanged?.call();
      step.state = AgentStepState.done;
      done.add(key);
      // (what is read may be longer than the model can take in: a share of its room for one result, and a budget for the turn)
      if (_toolLeft <= 0) return '${call.name}: ${AiTexts.turnFull.fill()}';
      final cap = math.min(math.max(1500, ai.contextChars ~/ 4), _toolLeft);
      final shown = result.length > cap
          ? '${result.substring(0, cap)}\n[Truncated: $cap of ${result.length} characters shown. ${AiTexts.readInParts.fill()}]'
          : result;
      _toolLeft -= shown.length;
      return '${call.name}: $shown';
    } catch (e) {
      step
        ..state = AgentStepState.failed
        ..result = userMessage(e);
      return 'Error in ${call.name}: ${step.result}';
    } finally {
      notifyListeners();
    }
  }

  /// Waits for what the person says about [step].
  Future<AgentChoice> _ask(AgentStep step) async {
    final choice = _choice = Completer<AgentChoice>();
    status = tr('Waiting for your answer...');
    notifyListeners();
    final said = await choice.future;
    _choice = null;
    return said;
  }

  /// Finds what the notes say about [q] (with the [previous] question, for a follow-up that says little) in [budget] characters: the
  /// passages, marked with their notes, after the date of today. [answer] gets the notes they come from.
  Future<String> _readNotes(NoteKnowledge knowledge, String q, String previous, int budget, ChatMessage answer) async {
    var need = retrievalNeed(q, hasAnswer: previous.isNotEmpty && messages.length > 2, hasMentions: _mention.isNotEmpty);
    // ("summarise @Lecture" is about that note, which is given, and not about all of them)
    if (need == RetrievalNeed.broad && _mention.isNotEmpty) {
      final rest = _mentioned.fold(q, (t, title) => t.replaceAll('@$title', ' ').replaceAll(title, ' '));
      if (overviewSubject(rest).isEmpty) need = RetrievalNeed.none;
    }
    var found = const Retrieval([], []);
    // (the notes together with the open one: where the person is in it counts as in a question about it alone)
    final here = await _here(q);
    final room = math.max(800, budget - _mention.length - here.about.length);
    if (need == RetrievalNeed.none) {
      // (a greeting, or work on the answer just given: the notes are not read, and the answer is not offered as coming from them)
    } else {
      final broad = need == RetrievalNeed.broad && here.page.isEmpty;
      final query = broad ? broadQuery(q, previous) : rewriteQuery(q, previous);
      final lastAnswer = messages.length >= 3 ? messages[messages.length - 3] : null;
      final prefer = {if (lastAnswer != null && !lastAnswer.fromUser) for (final s in lastAnswer.sources) s.noteId};
      // (what the notes need to give follows the question: a few passages for a narrow one, many for a broad one, and only as many
      // as the model has room for; what does not fit the question is left out, not used to fill the room)
      final many = (room ~/ 800).clamp(8, 40);
      final roomy = ai.contextChars >= 20000;
      void tell(String s) {
        status = s;
        notifyListeners();
      }

      final only = scoping == null ? null : _within;
      final sides = broad ? comparedSides(query) : null;
      if (sides != null) {
        // (each side has half of the room, whatever the notes say more about)
        final one = await knowledge.retrieve(sides.$1, notes: 4, passages: many ~/ 2, relevant: true, only: only, status: tell);
        final other = await knowledge.retrieve(sides.$2, notes: 4, passages: many ~/ 2, relevant: true, only: only, status: tell);
        final had = {for (final p in one.passages) (p.noteId, p.label, p.text)};
        found = Retrieval(
          [...one.notes, for (final n in other.notes) if (!one.notes.any((o) => o.id == n.id)) n],
          [...one.fitting(room ~/ 2).passages, for (final p in other.fitting(room ~/ 2).passages) if (!had.contains((p.noteId, p.label, p.text))) p],
          byWords: math.max(one.byWords, other.byWords),
          weak: one.weak && other.weak,
        );
      } else if (broad && !asksAboutRecent(query)) {
        found = await knowledge.overview(overviewSubject(query), budget: room - math.min(600, room ~/ 6), only: only, status: tell);
      } else {
        found = await knowledge.retrieve(query,
          notes: broad ? (many ~/ 3).clamp(4, 12) : (roomy ? 6 : 4), passages: broad ? many : (roomy ? 12 : 8), relevant: true, prefer: {...prefer, ?scoping?.here}, only: only, status: tell);
      }
    }
    if (here.page.isNotEmpty) {
      bool given(Passage p) => p.at == null && here.page.any((h) => h.noteId == p.noteId && h.page == p.page);
      found = found.withPassages([...here.page, for (final p in found.passages) if (!given(p)) p]);
    }
    // (only what there is room for, and from here on nothing else: what is not given is no source)
    found = found.withPassages([for (final p in found.passages) p.named(_nameOf(p.noteId, p.title, p.folder))]).fitting(room);
    answer.notesOf = found.total;
    // (where the person is was asked about: that fits)
    answer.fit = need == RetrievalNeed.none || here.page.isNotEmpty ? NotesFit.good : found.passages.isEmpty ? NotesFit.nothing : found.weak ? NotesFit.weak : NotesFit.good;
    answer.byWords = found.byWords;
    answer.sources = [
      for (final p in found.passages) ChatSource(p.noteId, p.title, p.page),
    ].fold<List<ChatSource>>([], (list, s) => list.any((o) => o.noteId == s.noteId && o.page == s.page) ? list : (list..add(s)));
    // (each note with its id, so that the model can read the rest of one, or file it)
    final seenMarks = <String>{};
    answer.known = [
      for (final p in found.passages)
        if (seenMarks.add('${p.noteId}|${p.label}')) KnownMark('${p.title} - ${p.label}', title: p.title, page: p.page, noteId: p.noteId, audioId: p.audioId, at: p.at),
    ];
    final ids = {for (final p in found.passages) p.title: p.noteId}; // (the names are one note's each)
    final notes = ids.isEmpty ? '' : '\n\nThe notes, with their ids: ${ids.entries.map((e) => '"${e.key}" (id ${e.value})').join('; ')}.';
    final covered = {for (final p in found.passages) p.noteId}.length;
    final overview = found.total == 0 ? '' : '\n\n${AiTexts.aboutOverview.fill({'given': '$covered', 'all': '${found.total}'})}${found.left.isEmpty ? '' : ' Not given: ${_titles(found.left, room ~/ 10)}.'}';
    final mention = _mention.isEmpty ? '' : '\n\n$_mention';
    final heard = found.passages.any((p) => p.at != null) ? '\n\nPassages marked with $spokenMark and a time are what was said in a recording of the note, at that time of it (a model heard it: it can be misheard). Cite one with its whole mark.' : '';
    final doubt = answer.fit == NotesFit.weak ? '\n\n${AiTexts.aboutWeak.fill()}' : '';
    return answer.given = '${_today()}$notes$overview$mention$heard${here.about}$doubt\n\n${need == RetrievalNeed.none && found.passages.isEmpty ? '(The notes were not looked at for this message.)' : found.passages.isEmpty ? '(No note has anything about this.)' : found.render(room)}';
  }

  /// [titles] in quotes, as many as fit [budget] characters.
  static String _titles(List<String> titles, int budget) {
    final out = StringBuffer();
    for (final t in titles) {
      if (out.isNotEmpty && out.length + t.length > budget) return '$out, ...';
      out.write('${out.isEmpty ? '' : ', '}"$t"');
    }
    return '$out';
  }

  /// Where the person is in the open note, when that note is one of the sources next to others: what is told of it, and for a question
  /// about "this page" the text of that page.
  Future<({String about, List<Passage> page})> _here(String question) async {
    final where = whereAmI?.call(), id = scoping?.here;
    if (where == null || id == null || !(_within?.contains(id) ?? false)) return (about: '', page: const <Passage>[]);
    final name = _nameOf(id, where.title.trim(), '');
    final selected = where.selected?.trim() ?? '';
    final at = where.page;
    final about = [
      'The user has the note "$name" open${at == null ? '' : ' and is looking at page ${at + 1}'}.',
      if (selected.isNotEmpty) 'Selected by the user:\n${selected.length > 3000 ? '${selected.substring(0, 3000)}...' : selected}',
    ].join('\n\n');
    final doc = at != null && asksAboutThisPage(question) ? await index?.call() : null;
    return (
      about: '\n\n$about',
      page: [
        for (final (i, c) in (doc?.chunks ?? const <DocChunk>[]).indexed)
          if (c.page == at && c.at == null && c.page != null) Passage(id, where.title.trim(), c.where, c.page, c.text, 1, rank: 1000.0 - i),
      ],
    );
  }

  Future<void> _askNotes(NoteKnowledge knowledge, String q, String previous, List<AiTurn> history, ChatMessage answer, AiCancel cancel, {List<AiImage> attachedImages = const []}) async {
    final used = history.fold<int>(0, (sum, t) => sum + t.text.length);
    final budget = (ai.contextChars - used).clamp(1500, 1 << 30);
    final given = await _readNotes(knowledge, q, previous, budget, answer);
    status = tr('Writing...');
    notifyListeners();
    final prompt = answer.prompt = ai.converseNotesPrompt(given, q, history: history, images: attachedImages);
    String text;
    try {
      text = await ai.generate(prompt, maxTokens: ai.answerTokens, cancel: cancel, whole: false, onPartial: (partial) {
        answer.text = partial;
        notifyListeners();
      });
    } on ImagesNotSupported {
      final fallback = answer.prompt = _stripImages(prompt);
      text = await ai.generate(fallback, maxTokens: ai.answerTokens, cancel: cancel, whole: false, onPartial: (partial) {
        answer.text = partial;
        notifyListeners();
      });
    }
    answer.text = text.isEmpty && cancel.cancelled ? answer.text : text;
    answer.cutOff = cancel.cutOff && !cancel.cancelled;
    if (answer.text.trim().isEmpty) {
      answer.text = cancel.cancelled ? tr('(stopped)') : tr('The model gave no answer.');
      answer.failed = !cancel.cancelled;
    }
  }

  static AiPrompt _stripImages(AiPrompt prompt) => AiPrompt(
        system: prompt.system,
        user: prompt.user,
        exact: prompt.exact,
        history: [
          for (final t in prompt.history)
            t.images.isEmpty ? t : AiTurn(t.fromUser, t.text, calls: t.calls, resultOf: t.resultOf),
        ],
      );

  /// The earlier questions with their answers (of the first [upTo] messages), newest last; a question whose answer failed or was
  /// stopped is left out. The newest answers are given whole as far as a quarter of the room of the model allows ("the second point
  /// of your list" must find it), older ones shortened; at most [_historyMessages] turns.
  List<AiTurn> _history({int? upTo, bool includeLastUserImages = false}) {
    final end = upTo ?? messages.length;
    final pairs = <(String, String, List<AiImage>)>[];
    for (var i = 0; i + 1 < end; i += 2) {
      final q = messages[i], a = messages[i + 1];
      if (a.hidden != null || a.failed || a.text.trim().isEmpty || a.text == '(stopped)') continue;
      // (from a source that is switched off now, or a note locked since. An answer kept from before the sources were kept drew on the
      // open note, or on any note in the conversation about all of them.)
      final within = _within;
      if (within != null && !(a.drew ?? {scoping?.here ?? ''}).every(within.contains)) continue;
      // (for what follows, the assistant has to know what it changed)
      final did = a.steps.where((s) => s.state == AgentStepState.done).map((s) => s.action.summary).join('; ');
      pairs.add((q.text, did.isEmpty ? a.text : '${a.text}\n(Actions taken: $did)', q.images));
    }
    var room = ai.contextChars ~/ 4;
    final turns = <AiTurn>[];
    // (the share of the history that is kept follows the setting for how much text is sent; the last exchange stays whole, the ones
    // before it shrink to their first lines: a follow-up refers to what was just said, not to what was said ten turns ago)
    final recent = pairs.reversed.take((_historyMessages * ai.inputSize.share).round().clamp(2, _historyMessages ~/ 2)).toList();
    for (var i = 0; i < recent.length; i++) {
      final (q0, a, imgs) = recent[i];
      final old = i >= 2;
      final q = old && q0.length > 300 ? '${q0.substring(0, 300)}...' : q0;
      final long = old ? math.min(a.length, (_historyLength * ai.inputSize.share).round().clamp(250, 700)) : math.max(_historyLength, math.min(a.length, room - q.length));
      final said = a.length > long ? '${a.substring(0, long)}...' : a;
      room -= q.length + said.length;
      final carried = i == 0 && includeLastUserImages && imgs.isNotEmpty ? imgs.take(2).toList() : const <AiImage>[];
      turns.insertAll(0, [AiTurn(true, q, images: carried), AiTurn(false, said)]);
    }
    return turns;
  }

  /// Asks for the rest of the last answer, which stopped at the most it could write: it is written on, in the same message.
  Future<void> continueAnswer() async {
    if (_busy || messages.length < 2) return;
    final answer = messages.last;
    final sent = answer.prompt;
    if (answer.fromUser || !answer.cutOff || sent == null) return;
    _busy = true;
    status = tr('Writing...');
    final cancel = _cancel = AiCancel();
    final before = answer.text;
    final locksBefore = _lockEvents;
    answer.cutOff = false;
    notifyListeners();
    try {
      final prompt = AiPrompt(
        system: sent.system,
        history: [...sent.history, AiTurn(true, sent.user, images: sent.images), AiTurn(false, before)],
        user: AiTexts.continueAnswer.fill(),
      );
      String more;
      try {
        more = await ai.generate(prompt, maxTokens: ai.answerTokens, cancel: cancel, whole: false, onPartial: (partial) {
          answer.text = _joined(before, partial);
          notifyListeners();
        });
      } on ImagesNotSupported {
        more = await ai.generate(_stripImages(prompt), maxTokens: ai.answerTokens, cancel: cancel, whole: false, onPartial: (partial) {
          answer.text = _joined(before, partial);
          notifyListeners();
        });
      }
      answer.text = _joined(before, more);
      answer.cutOff = cancel.cutOff && !cancel.cancelled;
      // (asked again from here, the whole of it is the answer)
      answer.prompt = AiPrompt(system: sent.system, history: sent.history, user: sent.user, images: sent.images);
    } catch (e) {
      answer.text = before;
      answer.cutOff = true;
      debugPrint('the rest of the answer could not be written: $e');
    } finally {
      _busy = false;
      status = '';
      if (!_disposed) {
        _keepChat();
        if (_lockEvents != locksBefore) _sifting = _locksChanged();
      }
      notifyListeners();
    }
  }

  /// [before] and what came after it: a space between (the providers trim the answer, so the space the model wrote first is gone),
  /// unless one of them has the break already or the rest starts with punctuation.
  static String _joined(String before, String more) {
    final m = more.trimRight();
    if (m.isEmpty) return before;
    if (RegExp(r'\s$').hasMatch(before) || RegExp(r'^\s').hasMatch(m) || RegExp(r'^[.,;:!?)\]}]').hasMatch(m) || before.endsWith('-')) return '$before$m';
    return '$before $m';
  }

  /// Asks the last question again (the answer to it is dropped).
  Future<void> retry() async {
    if (_busy || messages.length < 2 || messages.last.fromUser) return;
    final question = messages[messages.length - 2];
    if (!question.fromUser || question.hidden != null) return;
    messages.removeRange(messages.length - 2, messages.length);
    await ask(question.text, refs: question.refs, images: question.images);
  }

  /// The date of today, for the model: "the latest", "this week" and "the exam next Monday" need it.
  static String _today() {
    final now = DateTime.now();
    const days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    return 'Today is ${days[now.weekday - 1]}, ${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}.';
  }

  /// The text of the notes a question refers to, each whole as far as it fits (together at most a quarter of what the model can take
  /// in); a longer note gives the passages that fit [question] instead of its start. Each comes with its id so that the model can use
  /// the tools on it.
  Future<String> _mentions(List<NoteRef> refs, String question) async {
    final read = lookup?.read;
    if (read == null || refs.isEmpty) return '';
    final each = (ai.contextChars ~/ 4 ~/ refs.length).clamp(500, 1 << 30);
    final parts = <String>[];
    for (final r in refs) {
      try {
        // (more is read than fits, to pick the passages from)
        final text = (await read(r.id, math.max(each * 8, 40000) + 1)).trim();
        String body;
        if (text.isEmpty) {
          body = '(The note has no text.)';
        } else if (text.length <= each) {
          body = text;
        } else {
          final picked = DocumentIndex(chunkText(r.title, null, text)).select(question, each).text.trim();
          body = '${picked.isEmpty ? text.substring(0, each) : picked}\n...\n${AiTexts.aboutGoesOn.fill()}';
        }
        parts.add('[${r.title} (id ${r.id})]\n$body');
      } catch (e) {
        debugPrint('a mentioned note could not be read: $e');
      }
    }
    return parts.isEmpty ? '' : '${AiTexts.aboutMentions.fill()}\n\n${parts.join('\n\n')}';
  }

  static final _visualWord = RegExp(
    r'\b(diagram|diagrams|figure|figures|chart|charts|graph|graphs|plot|plots|image|images|picture|pictures|photo|photos|illustration|sketch|drawing|drawings|handwriting|visual|show|see|look|bild|bilder|diagramm|diagramme|abbildung|abbildungen|grafik|grafiken|zeichnung|zeichnungen|schéma|figure|graphique|image|dessin)\b',
    caseSensitive: false,
    unicode: true,
  );

  /// Reads the note for [question] (with the [previous] question, for a follow-up that says little) in [budget] characters: the whole
  /// of it for a question about all of it, the pages it names, or the passages that fit; with the sentence model when there is one.
  Future<_Read> _read(String question, String previous, int budget) async {
    var doc = await index!();
    final where = whereAmI?.call();
    final pageCount = math.max(doc.pageCount, where?.pageCount ?? 0);
    final query = rewriteQuery(question, previous);
    final short = query != question.trim();
    var focus = focusOf(question, currentPage: where?.page, pageCount: pageCount);
    if (focus.scope == QuestionScope.passages && short && previous.isNotEmpty) focus = focusOf(previous, currentPage: where?.page, pageCount: pageCount);
    Float32List? asked;
    final embed = this.embed;
    if (embed != null && focus.scope != QuestionScope.whole && doc.totalChars > budget) {
      asked = await embed(query);
      if (asked != null) doc = doc.withVectors(await _vectorsOf(doc, query, embed));
    }
    final room = (budget - _mention.length).clamp(800, 1 << 30);
    final said = doc.spoken;
    final Excerpts excerpts;
    if (!said.isEmpty && doc.totalChars > room) {
      // (a long recording is not to crowd out what was written: it has the room the writing leaves, and up to half of it in any case)
      final written = doc.written;
      final heard = said.select(query, math.min(said.totalChars, math.max(room - written.totalChars, room ~/ 2)), focus: focus, queryVector: asked);
      final rest = written.select(query, math.max(800, room - heard.text.length), focus: focus, queryVector: asked);
      excerpts = Excerpts([rest.text, heard.text].where((t) => t.isNotEmpty).join('\n\n'), rest.pages, rest.complete && heard.complete);
    } else {
      excerpts = doc.select(query, room, focus: focus, queryVector: asked);
    }

    final attached = <AiImage>[];
    final attachedPages = <int>[];
    if (ai.canSeeImages && pageImages != null) {
      final visuals = visualPages?.call() ?? const <int>{};
      final wanted = <int>[];
      if (focus.scope == QuestionScope.pages) {
        for (final p in focus.pages) {
          if (visuals.contains(p) && !wanted.contains(p) && wanted.length < 3) wanted.add(p);
        }
      } else {
        final cur = where?.page;
        if (cur != null && visuals.contains(cur)) wanted.add(cur);
        final visualMentioned = _visualWord.hasMatch(question);
        if (visualMentioned || wanted.isEmpty) {
          for (final p in excerpts.pages) {
            if (visuals.contains(p) && !wanted.contains(p) && wanted.length < 2) wanted.add(p);
          }
        }
        if (wanted.isEmpty && visuals.isNotEmpty && (visualMentioned || doc.isEmpty || visuals.length <= 2)) {
          final sorted = visuals.toList()..sort();
          wanted.addAll(sorted.take(2));
        }
      }
      for (final p in wanted) {
        if (attached.length >= 3) break;
        try {
          final imgs = await pageImages!(p);
          if (imgs.isNotEmpty) {
            for (final img in imgs) {
              if (attached.length >= 3) break;
              attached.add(img);
            }
            if (!attachedPages.contains(p)) attachedPages.add(p);
          }
        } catch (e) {
          debugPrint('reading visual page $p failed: $e');
        }
      }
    }

    final attachedLabels = [for (final p in attachedPages) tr('Page {n}', {'n': p + 1})];
    final about = <String>[
      if (where != null && where.title.isNotEmpty) 'The note is called "${where.title}"${pageCount > 1 ? ' and has $pageCount pages' : ''}.'
      else if (pageCount > 1) 'The note has $pageCount pages.',
      if (where?.page != null && pageCount > 1) 'The user is looking at page ${where!.page! + 1}.',
      _today(),
      if (!said.isEmpty)
        '${AiTexts.aboutSpoken.fill({'mark': spokenMark, 'example': said.chunks.first.where})} '
            '${'[$spokenMark'.allMatches(excerpts.text).length} of ${said.chunks.length} stretches of what was said are given.',
      if (excerpts.complete)
        AiTexts.aboutComplete.fill()
      else if (focus.scope == QuestionScope.whole)
        AiTexts.aboutTooLong.fill()
      else if (focus.scope == QuestionScope.pages)
        AiTexts.aboutPages.fill({'pages': focus.pages.length == 1 ? 'page ${focus.pages.first + 1}' : 'pages ${focus.pages.map((p) => p + 1).join(', ')}'})
      else
        AiTexts.aboutPartial.fill(),
      if (attached.isNotEmpty)
        AiTexts.aboutImages.fill({'pages': attachedLabels.join(', ')}),
    ];
    final selected = where?.selected?.trim() ?? '';
    final text = [
      about.join(' '),
      if (_mention.isNotEmpty) _mention,
      if (selected.isNotEmpty) 'Selected by the user:\n${selected.length > 3000 ? '${selected.substring(0, 3000)}...' : selected}',
      if (excerpts.text.isNotEmpty) excerpts.text,
      for (final l in attachedLabels) '[$l image]',
    ].join('\n\n');
    final seen = <String>{};
    final marks = [
      for (final c in doc.chunks)
        if (seen.add(c.where)) KnownMark(c.where, page: c.page, audioId: c.audioId, at: c.at),
      for (final p in attachedPages)
        if (seen.add(tr('Page {n}', {'n': p + 1}))) KnownMark(tr('Page {n}', {'n': p + 1}), page: p),
    ];
    return _Read(excerpts, text, marks, images: attached, visualPages: attachedPages);
  }

  /// The vector of each chunk of [doc] that is known: those kept from before, those read earlier in the conversation, and up to
  /// [_embedPerQuestion] more now (first those that share words with [query]).
  Future<List<Float32List?>> _vectorsOf(DocumentIndex doc, String query, Future<Float32List?> Function(String) embed) async {
    if (!_keptLoaded) {
      _keptLoaded = true;
      try {
        _vectors.addAll({for (final e in (await keptVectors?.call() ?? const <String, Float32List>{}).entries) vectorKey(e.key): e.value});
      } catch (e) {
        debugPrint('the kept vectors could not be read: $e');
      }
    }
    final terms = searchTerms(query).toSet();
    // (what the model reads of a passage has its title and heading with it, as in the vectors that are kept)
    final texts = textsToEmbed([for (final c in doc.chunks) (page: c.page, said: c.at != null, text: c.text)]);
    final missing = <String>{for (final t in texts) if (!_vectors.containsKey(vectorKey(t))) t}.toList()
      ..sort((a, b) => searchTerms(b).where(terms.contains).length.compareTo(searchTerms(a).where(terms.contains).length));
    if (missing.isNotEmpty) {
      status = tr('Reading the note...');
      notifyListeners();
    }
    for (final text in missing.take(_embedPerQuestion)) {
      final v = await embed(text);
      if (v == null) break;
      _vectors[vectorKey(text)] = v;
    }
    return [for (final t in texts) _vectors[vectorKey(t)]];
  }

  @override
  void dispose() {
    _disposed = true;
    _locks?.cancel();
    stop();
    deck?.dispose();
    super.dispose();
  }
}
