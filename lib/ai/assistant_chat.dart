import 'ai_texts.dart';
import '../util/user_message.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'ai_prompt.dart';
import '../editor/rich_text_controller.dart';
import 'ai_service.dart';
import 'app_request.dart';
import 'change_request.dart';
import 'chat_scope.dart';
import 'foreign_text.dart';
import '../data/text_sources.dart';
import 'document_index.dart';
import 'note_agent.dart';
import 'make_tools.dart';
import 'note_knowledge.dart';
import 'short_ids.dart';
import 'student_context.dart';
import 'study_makers.dart';
import 'note_lookup.dart';
import 'scoped_api.dart';
import 'search_subject.dart';
import 'retrieval_gate.dart';
import 'search_passages.dart';
import 'request_language.dart';
import 'selection_reading.dart';
import 'flashcards.dart';
import '../models/spoken.dart' show spokenMark;
import 'text_provider.dart';
import 'tutor.dart';
import 'work_check.dart';
import '../review/quiz.dart' show normalizeAnswer;
import '../extensions/extension_host.dart';
import 'citations.dart';
import '../extensions/extension_manifest.dart';
import '../jobs/job.dart';
import '../jobs/job_runner.dart';
import '../extensions/notes_read_api.dart';
import '../graph/concept_answer.dart' show ConceptApi;
import '../l10n/language.dart';
import '../data/hidden_text.dart';
import '../data/settings_repository.dart';
import '../web_search/page_text.dart' show maxPageText;
import '../web_search/web_search.dart';

part 'assistant_adopt.dart';
part 'assistant_foreign.dart';
part 'job_tool.dart';
part 'assistant_next.dart';
part 'assistant_reading.dart';
part 'assistant_rounds.dart';
part 'assistant_tutor.dart';
part 'assistant_web.dart';
part 'assistant_work.dart';

/// How well what was found in the notes fits a question: something does, only something close was found, or nothing.
enum NotesFit { good, weak, nothing }

/// Why a turn could change things: the person's own message asked for it, or the model asked to edit of its own accord (then every
/// change is asked about).
enum TurnEdit { asked, started }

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

  /// The work did not come to an end in the rounds there are: the rest can be asked for ([AssistantChat.goOn]).
  bool unfinished = false;

  /// For an answer that could change things: why. "Yes" or "go on" after it go on the same way.
  TurnEdit? edit;

  /// Questions the person could ask next, as the model proposed them (at most three).
  List<String> next = const [];

  /// The question the tutor asked with this answer, and what became of it.
  TutorQuestion? tutor;

  /// The job this answer started (see JobRunner); its steps are shown with it.
  String? job;

  /// What "Check my work" found, shown as a list with the answer.
  WorkResult? work;

  /// The study material made for this answer.
  List<ChatMade> made = const [];

  /// For a question that holds words of a note (a tutor's starter, "Ask the tutor" about a line): it never changes anything, however
  /// it reads, also when it is asked again.
  bool answerOnly = false;

  bool _acted = false;

  /// Whether something was changed for this answer (or was allowed and tried): it is not asked again then ([AssistantChat.retry]).
  bool get acted => _acted || job != null || steps.any((s) => s.tried && !s.reads);

  /// For a conversation about all notes: how many notes the answer looked at (0: it needed none); null when not known or not about notes.
  int? notesLooked;

  /// How many notes were matched by their words alone, as the sentence model has not read them yet.
  int byWords = 0;

  /// For an overview: how many notes it is about ([notesLooked] of them were given); 0 for any other answer.
  int notesOf = 0;

  /// Whether the notes had something that fits the question.
  NotesFit fit = NotesFit.good;

  /// The web pages the answer was written from: those it read or cites.
  List<WebSource> web = const [];

  /// Where the words of its search went, when it searched.
  String? webBy;

  /// The words of each search made for it, as they were sent, in order.
  List<String> webSearches = const [];

  /// For a question: Web was on when it was sent.
  bool askedWeb = false;

  /// What the numbers the model cited by became (see `_webSources`), for the rest of an answer that was cut off.
  Map<int, int> webNumbers = const {};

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
        if (fit != NotesFit.good) 'fit': fit.name,
        if (check != null && check!.cited) 'c': check!.toJson(),
        if (drew != null) 'r': drew!.toList(),
        'h': ?hidden,
        if (gone) 'g': true,
        if (unfinished) 'unfinished': true,
        if (acted) 'acted': true,
        if (edit != null) 'e': edit!.name,
        if (next.isNotEmpty) 'next': next,
        if (tutor != null) 'tq': tutor!.toJson(),
        if (work != null) 'wk': work!.toJson(),
        if (made.isNotEmpty) 'mk': [for (final m in made) m.toJson()],
        'job': ?job,
        if (answerOnly) 'ao': true,
        if (web.isNotEmpty) 'web': [for (final s in web) s.toJson()],
        'wb': ?webBy,
        if (webSearches.isNotEmpty) 'ws': webSearches,
        if (askedWeb) 'won': true,
      };

  static ChatMessage fromJson(Map<Object?, Object?> m) => ChatMessage(m['u'] == true, '${m['t'] ?? ''}', pages: [for (final p in (m['p'] as List? ?? const [])) if (p is num) p.toInt()], failed: m['f'] == true)
    ..notesLooked = m['n'] is num ? (m['n'] as num).toInt() : null
    ..byWords = m['w'] is num ? (m['w'] as num).toInt() : 0
    ..notesOf = m['o'] is num ? (m['o'] as num).toInt() : 0
    // (conversations kept before had the name under 'f', which is also that of [failed])
    ..fit = NotesFit.values.where((v) => v.name == (m['fit'] ?? m['f'])).firstOrNull ?? NotesFit.good
    ..restoredCheck = m['c'] is Map ? AnswerCheck.fromJson(m['c'] as Map) : null
    ..drew = m['r'] is List ? {for (final r in m['r'] as List) '$r'} : null
    ..hidden = m['h'] is String ? m['h'] as String : null
    ..gone = m['g'] == true
    ..unfinished = m['unfinished'] == true
    .._acted = m['acted'] == true
    ..edit = TurnEdit.values.where((v) => v.name == m['e']).firstOrNull
    ..next = m['next'] is List ? [for (final n in m['next'] as List) '$n'] : const []
    ..tutor = TutorQuestion.fromJson(m['tq'])
    ..work = WorkResult.fromJson(m['wk'])
    ..made = [if (m['mk'] is List) for (final j in m['mk'] as List) ?ChatMade.fromJson(j)]
    ..job = m['job'] is String ? m['job'] as String : null
    ..answerOnly = m['ao'] == true
    ..web = [if (m['web'] is List) for (final j in m['web'] as List) ?WebSource.fromJson(j)]
    ..webBy = m['wb'] is String ? m['wb'] as String : null
    ..webSearches = m['ws'] is List ? [for (final w in m['ws'] as List) '$w'] : const []
    ..askedWeb = m['won'] == true;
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

  /// The part of [text] that changes from question to question: those lines and what is selected.
  final String about;

  /// Pictures of visual pages attached automatically for vision-capable providers.
  final List<AiImage> images;

  /// Zero-based page numbers whose images were attached.
  final List<int> visualPages;

  const _Read(this.excerpts, this.text, this.marks, {this.about = '', this.images = const [], this.visualPages = const []});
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
  Future<void>? _keptLoading;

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

  AssistantChat({required this.ai, this.index, this.knowledge, this.loadCards, this.saveCards, this.dropCards, this.agent, bool mayEdit = true, this.settings, this.whereAmI, this.embed, this.keptVectors, this.loadChat, this.saveChat, this.granted = const {}, this.onChanged, this.lookup, this.pageImages, this.imageById, this.visualPages, this.scoping, this.seal, this.tutorDesk, this.studentContext, this.makers, this.openNote, this.saveOpenNote})
      : _mayEdit = mayEdit,
        _scope = scoping?.initial,
        assert(index != null || knowledge != null) {
    _locks = seal?.changes.listen((_) {
      _lockEvents++;
      // (the words on an open card, or those searched freely, may come from a note that is being locked: the turn goes)
      if (_webAsk != null || (_webTurn?.freeLeft ?? 0) > 0) stop();
      _sifting = _locksChanged();
    });
    if (settings != null) _readMayEdit();
    _readTutor();
  }

  /// What makes quizzes, exams, cards and the rest for the assistant's tools; null: it has no such tools.
  final StudyMakers? makers;

  /// The note that is open beside the conversation; null: none. [saveOpenNote] keeps what is written in it before it is read from the
  /// database.
  final String? openNote;
  final Future<void> Function()? saveOpenNote;

  /// The notes the question being answered names with `@`.
  Set<String> _mentionedIds = const {};

  /// Whether the model can do a job of several steps: it takes tools and has room for what they give back.
  bool get canRunJobs => ai.canCallTools && ai.contextChars >= _roomyChars;

  /// What a question is looked up with (see [WebSearchSettings.current]); null: there is no Web here.
  WebSearch? Function()? web;

  /// Whether Web can be switched on for a question.
  bool get canUseWeb => agent != null && canRunJobs && web?.call() != null;

  bool _webOnce = false;

  /// Web is on for the next question; it is off again once that is sent.
  bool get webOnce => _webOnce && canUseWeb;
  set webOnce(bool on) {
    if (on == _webOnce) return;
    _webOnce = on;
    notifyListeners();
  }

  bool _webRead = false, _clearedWeb = false;

  /// Web text was in this conversation: every change is asked about until [clear].
  bool get webRead => _webRead;

  /// Where the foreign text is from that was in this conversation (see `foreign_text.dart`): kept until [clear], as [webRead] is.
  final _foreign = <TextSource>{};
  Set<TextSource> _clearedForeign = const {};
  Set<TextSource> get foreignRead => Set.unmodifiable(_foreign);

  /// Says where the text of a note is from; null: of the notes of [scoping], if there is one.
  TextSources? textSources;

  /// The search of the question being answered; null: Web is not on for it.
  _WebTurn? _webTurn;
  WebAsk? _webAsk;
  WebProgress? _webProgress;

  /// How long one search or one page is waited for.
  @visibleForTesting
  Duration webWait = const Duration(seconds: 60);

  /// The card with the search words, while it waits for the person.
  WebAsk? get webAsk => _webAsk;

  /// The search that was approved and the pages it reads, while the answer is written.
  WebProgress? get webProgress => _webProgress;

  /// Approves the card: [words] are sent, as they are. [freely]: "Search freely for this question".
  void searchWeb(String words, {bool freely = false}) => _webAsk?.searchWeb(words, freely: freely);

  /// The card's "no".
  void skipWeb() => _webAsk?.skipWeb();

  /// The notes a ready-made job may be about, by the sources of the conversation; null: not held to any (beside a note that is only about
  /// that note, or where there are no sources).
  Future<Set<String>?> jobSources() async => scoping == null || _scope!.onlyHere ? null : _scope!.notes(scoping!.notes);

  /// The notes a tool that makes something may name: the sources as they are now.
  Future<Set<String> Function()> _makerSources() async {
    final scoping = this.scoping;
    if (scoping == null) return () => {?(openNote ?? tutorDesk?.noteId), ..._mentionedIds};
    if (_scope!.onlyHere) return () => {?scoping.here, ..._mentionedIds};
    final within = _within ?? {...await _scope!.notes(scoping.notes), ..._mentionedIds};
    // (the same set, so that a note the assistant makes on the way is in it)
    return () => within;
  }

  /// What the tutor needs from the app; null: there is no tutor here.
  final TutorDesk? tutorDesk;

  /// What is known of the student (the weak places, the exam), given with a tutor turn, and the notes it names; null: nothing.
  Future<({String text, Set<String> noteIds})?> Function()? studentContext;

  /// Runs the jobs `job.plan` makes; null: the assistant has no such tool.
  JobRunner? jobs;

  /// What checks the writing of a page of the open note (see [AssistantWork.checkWork]); null: not here.
  WorkChecker? checker;

  /// How long a service that says it is overloaded is given before it is asked again. Tests make it short.
  static List<Duration> busyPauses = const [Duration(seconds: 2), Duration(seconds: 8)];

  bool _tutor = false, _tutorChosen = false;

  /// For the question being answered: whether the tutor is on, and what it is told of the student.
  bool _tutoring = false;
  String _studentText = '';

  /// The message whose answer is being judged.
  ChatMessage? _marking;
  AiCancel? _markCancel;

  /// The places the model was given in this conversation.
  final Set<TutorPlace> _places = {};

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

  /// The notes the question being answered refers to, and those of the work it goes on with.
  Set<String> _askedOf = const {};

  /// Set while a job is being started: a second call in the same round starts none.
  bool _planning = false;

  /// Whether the assistant may change things when the person asks it to (the lock under the question field); locked, it only answers.
  bool get mayEdit => _mayEdit;
  bool _mayEdit;
  set mayEdit(bool on) {
    if (on == _mayEdit) return;
    _mayEdit = on;
    settings?.set(mayEditSetting, on ? '1' : '0');
    notifyListeners();
  }

  /// Where the lock is kept, for every conversation alike; null: it is not.
  final SettingsRepository? settings;
  static const mayEditSetting = 'assistant_may_edit';

  /// The lock as it is kept (another conversation may have changed it). When it cannot be read, nothing is changed.
  Future<void> _readMayEdit() async {
    bool may;
    try {
      may = await settings!.get(mayEditSetting) != '0';
    } catch (e) {
      debugPrint('reading whether the assistant may edit failed: $e');
      may = false;
    }
    if (may != _mayEdit) {
      _mayEdit = may;
      notifyListeners();
    }
  }

  /// Takes back study material an answer made (see [ChatMade]): what was used since stays.
  Future<void> undoResult(ChatMade result) async {
    final makers = this.makers;
    if (makers == null || result.undone || result.approved) return;
    result.undoRefused = '';
    try {
      if (await makers.undo(result.made)) {
        result.undone = true;
      } else {
        result.undoRefused = tr('It was used since, so it stays.');
      }
      onChanged?.call();
    } catch (e) {
      result.undoRefused = userMessage(e);
    }
    if (!_busy) _keepChat();
    notifyListeners();
  }

  /// The person approved the sessions of [result] on the approval screen.
  void resultApproved(ChatMade result) {
    result.approved = true;
    if (!_busy) _keepChat();
    notifyListeners();
  }

  /// Takes a note the assistant made (see [AgentStep.madeNote]) to the trash again, unless it was changed since; or what a step made
  /// (see [undoResult]).
  Future<void> undoMade(AgentStep step) async {
    if (step.made case final made?) {
      await undoResult(made);
      return;
    }
    final api = agent?.api, id = step.madeNote;
    if (api == null || id == null || step.undone) return;
    step.undoRefused = '';
    try {
      final now = await api.noteStamp(id);
      if (now == null || now != step.madeStamp) {
        step.undoRefused = tr('It was changed since, so it stays.');
      } else {
        await api.trashNote(id);
        step.undone = true;
        onChanged?.call();
      }
    } catch (e) {
      step.undoRefused = userMessage(e);
    }
    notifyListeners();
  }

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
        if (scoping != null && kept['s'] != null) _scope = ChatScope.fromJson(kept['s']);
        if (kept['web'] == true) _webRead = true;
        if (kept['from'] case final List from) _foreign.addAll([for (final name in from) TextSource.values.asNameMap()[name] ?? TextSource.unknown]);
        kept = kept['m'];
      }
      messages.addAll((kept as List).whereType<Map>().map(ChatMessage.fromJson));
      if (messages.any((m) => m.web.isNotEmpty)) _webRead = true;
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
    ], web: _webRead, from: [for (final s in _foreign) s.name]));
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

  /// With a roomy model, how much the answers before the last two may take in all: they are given whole as far as that goes
  /// (an eighth of what the model is given, when that is less: the note needs the room).
  static const _olderRoom = 12000;

  /// Something was said before the question being answered: the model is told that the question goes on from it.
  bool _followsChat = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  /// [notifyListeners] for the parts of this class (an extension may not call it itself).
  void _notify() => notifyListeners();

  void stop() {
    _cancel?.cancel();
    _deny();
    stopMarking();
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

  void _deny() {
    decide(AgentChoice.deny);
    skipWeb();
  }

  /// The person's answer to the question that is open.
  void decide(AgentChoice choice) {
    final open = _choice;
    if (open == null || open.isCompleted) return;
    open.complete(choice);
  }

  void clear() {
    stop();
    // (a new conversation has read no web page; one that is put back has)
    _clearedWeb = _webRead;
    _webRead = false;
    _clearedForeign = {..._foreign};
    _foreign.clear();
    _webOnce = false;
    _webProgress = null;
    _thisTurn.clear();
    _allowed
      ..clear()
      ..addAll(granted);
    messages.clear();
    _names.clear();
    _places.clear();
    saveChat?.call(ScopeSource.encode(_scope, scoping?.initial, const []));
    notifyListeners();
  }

  /// Puts back the messages that [clear] took away.
  void restoreMessages(List<ChatMessage> before) {
    if (messages.isNotEmpty) return;
    messages.addAll(before);
    if (_clearedWeb || before.any((m) => m.web.isNotEmpty)) _webRead = true;
    _foreign.addAll(_clearedForeign);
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
  Future<void> ask(String question, {List<NoteRef> refs = const [], List<AiImage> images = const [], SelectionReading? quote, bool plain = false, bool answerOnly = false, Set<String>? about}) async {
    // (a typed answer to the open question, or asking for it, is taken by the card and not sent)
    if (!plain && !answerOnly && refs.isEmpty && images.isEmpty && quote == null) {
      if (_takenAsAnswer(question.trim()) case final taken?) return taken;
    }
    // (nothing is waited for before [_busy] is set: a second tap must not get in)
    await _ask1(question, refs: refs, images: images, quote: quote, plain: plain, answerOnly: answerOnly, about: about);
  }

  Future<void> _ask1(String question, {List<NoteRef> refs = const [], List<AiImage> images = const [], SelectionReading? quote, bool plain = false, bool answerOnly = false, Set<String>? about, bool webAgain = false}) async {
    final before = messages.length;
    await _askOnce(question, refs: refs, images: images, quote: quote, plain: plain, answerOnly: answerOnly, carried: about, webAgain: webAgain);
    if (messages.length == before + 2) await _verifyMeaning(messages.last);
  }

  /// [goingOn]: it asks for the rest of an earlier answer; [carried]: the notes that one drew on, which this one draws on too.
  /// [webAgain]: a question that had Web is asked again, and has it again.
  Future<void> _askOnce(String question, {List<NoteRef> refs = const [], List<AiImage> images = const [], SelectionReading? quote, bool plain = false, bool answerOnly = false, bool goingOn = false, Set<String>? carried, bool webAgain = false}) async {
    final raw = question.trim();
    if ((raw.isEmpty && images.isEmpty) || _busy) return;
    stopMarking();
    final shown = raw.isEmpty ? tr('Explain this image.') : raw;
    // (the passage the question is about goes to the model with it; the conversation shows the question and the quote beside it)
    final q = quote == null || quote.isEmpty ? shown : '${quote.asContext}\n\n$shown';
    final earlier = messages.length;
    // (Web is for one question: it is off again as soon as this one is sent. A [plain] one has none and leaves it)
    final search = !plain && (_webOnce || webAgain) && canUseWeb ? web!() : null;
    if (!plain) _webOnce = false;
    messages.add(ChatMessage(true, shown)
      ..askedWeb = search != null
      ..refs = refs
      ..quote = quote
      ..images = images
      ..answerOnly = answerOnly);
    final answer = ChatMessage(false, '');
    messages.add(answer);
    _busy = true;
    _thisTurn.clear();
    status = tr('Reading the document...');
    final cancel = _cancel = AiCancel();
    notifyListeners();
    var previous = '';
    final locksBefore = _lockEvents;
    _webProgress = null;
    final webTurn = _webTurn = search == null ? null : _WebTurn(search, answer, locksBefore, shown);
    try {
      // (before the history is taken: an earlier answer from a source that is switched off now is not given along. After [_busy] is set: a
      // second question must not get in while this waits.)
      _within = null;
      _gave.clear();
      _askedOf = {for (final r in refs) r.id, ...?carried};
      // (a note locked since the last question)
      await _sifting;
      if (settings != null && !plain) await _readMayEdit();
      if (!plain) await _readTutor();
      _tutoring = !plain && tutor;
      _studentText = _tutoring ? await _studentNote() : '';
      previous = messages.take(earlier).where((m) => m.fromUser && m.hidden == null).lastOrNull?.text ?? '';
      webTurn?.about = rewriteQuery(shown, previous);
      final scoping = plain ? null : this.scoping;
      if (scoping != null && (!_scope!.onlyHere || messages.any((m) => m.drew != null))) {
        if (!_scope!.onlyHere) await scoping.save?.call();
        _within = {...await _scope!.notes(scoping.notes), for (final r in refs) r.id};
      }
      final history = plain ? <AiTurn>[] : _history(upTo: earlier, includeLastUserImages: images.isEmpty);
      _followsChat = history.isNotEmpty;
      _mention = await _mentions(refs, q);
      _mentioned = [for (final r in refs) if (r.title.isNotEmpty) r.title];
      _mentionedIds = {for (final r in refs) r.id};
      final knowledge = plain ? null : _reading;
      final agent = plain ? null : this.agent;
      // whether this turn may change things: only the person's own message says so (never what is quoted with it), or an answer
      // that goes on with a turn that could
      final mayChange = agent != null && mayEdit && !answerOnly;
      TurnEdit? edit;
      if (mayChange) {
        final last = earlier > 0 ? messages[earlier - 1] : null;
        if (goingOn) {
          edit = last?.edit;
        } else if (!_ofChatOnly && asksForChange(raw) || (_lastQuestion != null && acceptsChange(raw, _lastQuestion!))) {
          edit = TurnEdit.asked;
        } else if (last != null && !last.fromUser && last.hidden == null && (last.unfinished || last.acted) && (goesOn(raw) || last.acted && correctsChange(raw))) {
          edit = last.edit;
        } else if (!plain && !_tutoring && webTurn == null && !_ofChatOnly && (asksOwnPlans(raw) || knowledge == null && asksOtherNotes(raw))) {
          // ("What is in my calendar tomorrow?", "What does my note about Kant say?": the tools that read it are not among those of a question about the note. What changes something is asked about)
          edit = TurnEdit.started;
        } else if (!plain && !_tutoring && knowledge == null && (mayReportTask(raw) || mayFillResult(raw)) && await _hasTask(agent, raw)) {
          // ("Kim called the landlord", which the note has as an open task: ticking it off is offered)
          edit = TurnEdit.started;
        }
      }
      Future<void> change(NoteAgent agent, TurnEdit edit) async {
        answer.edit = edit;
        await _act(agent, q, previous, history, answer, cancel, directly: edit == TurnEdit.asked, attachedImages: images);
      }

      if (edit != null) {
        await change(agent!, edit);
        return;
      }
      // (a tutor asks its own questions: none are proposed under its answers)
      final follow = !plain && !_tutoring && ai.contextChars >= _roomyChars;
      // a model that takes tools and has room for what they give back may read more of the note than the passages it is given
      // (a greeting, or work on the answer just given, needs neither the notes nor tools: one plain answer)
      final needs = retrievalNeed(q, hasAnswer: previous.isNotEmpty && messages.length > 2, hasMentions: _mention.isNotEmpty);
      // (going on with unfinished work needs the tools it was done with, whatever its few words say)
      if (knowledge != null && needs == RetrievalNeed.none && !goingOn && !_tutoring && webTurn == null) {
        await _askNotes(knowledge, q, previous, history, answer, cancel, follow: follow, attachedImages: images);
        return;
      }
      if (agent != null && (webTurn != null || (ai.canCallTools && !_textCalls && (ai.contextChars >= 20000 || _tutoring)))) {
        // (the model may say that the person asked for a change after all: the turn starts again, and every change is asked about)
        if (await _act(agent, q, previous, history, answer, cancel, readOnly: true, mayStart: mayChange && !_ofChatOnly, attachedImages: images)) {
          answer.text = '';
          await change(agent, TurnEdit.started);
        }
        return;
      }
      if (knowledge != null) {
        await _askNotes(knowledge, q, previous, history, answer, cancel, follow: follow, attachedImages: images);
        return;
      }
      final used = history.fold<int>(0, (sum, t) => sum + t.text.length);
      var budget = (ai.contextChars - used).clamp(1500, 1 << 30);
      for (var again = false;; again = true) {
        final read = await _read(q, previous, budget);
        final allImages = [...images, ...read.images];
        answer.pages = read.excerpts.pages.isNotEmpty ? read.excerpts.pages : read.visualPages;
        answer.given = read.text;
        answer.known = read.marks;
        status = tr('Writing...');
        notifyListeners();
        final whole = _noteFirst(read);
        final body = whole?.text ?? (read.excerpts.text.isEmpty && allImages.isEmpty ? '${read.text}\n(The document has no text.)' : read.text);
        var prompt = _tutorPrompt(_named(ai.conversePrompt(_withStudent(body), q, history: [...?whole?.lead, ...history], images: allImages), q));
        if (follow) prompt = _askingNext(prompt);
        answer.prompt = prompt;
        try {
          await _write(prompt, answer, cancel, follow: follow);
          _takeWrittenQuestion(answer);
          break;
        } catch (e) {
          if (again || !_wasTooLarge(e, cancel)) rethrow;
          budget = math.min(budget, answer.given.length) ~/ 2;
          answer.text = '';
        }
      }
    } catch (e) {
      // (the work was done, and only what came after it was not: the person is told so, and can go on from there)
      final worked = answer.steps.any((s) => s.state == AgentStepState.done && s.tool != null && (!s.tool!.onlyReads || s.made != null));
      if (worked) {
        answer.text = tr('What is listed above was done. Then the AI service stopped: {problem}', {'problem': userMessage(e)});
        answer.unfinished = true;
      } else {
        answer.text = userMessage(e);
        answer.failed = true;
      }
      answer.pages = const [];
    } finally {
      // (also a number the model took from an earlier answer, in a conversation that once read the web)
      if ((webTurn != null || _webRead) && !answer.failed) _webSources(answer, webTurn);
      _webTurn = null;
      _webProgress = null;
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
      if (carried != null && carried.isNotEmpty) answer.drew = {...?answer.drew, ...carried};
      // (the question says what its note says: it is put away with it)
      final from = answer.tutor?.noteId ?? '';
      if (from.isNotEmpty && (scoping != null || answer.drew != null)) answer.drew = {...?answer.drew, from};
      _notePlaces(answer);
      await _lookForeign(answer);
      _tutoring = false;
      _studentText = '';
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

  /// What is left of what the tools may give back in this turn (see [_call]).
  int _toolLeft = 0;

  /// Set once the service has refused tools: the rest of the conversation writes its calls as text.
  bool _textCalls = false;

  /// What reminders.list gave last: a reminder that is moved keeps the day it has there.
  String _reminders = '';

  /// What calendar.events gave last: an event that is added may be one of them, moved.
  String _events = '';

  /// The titles of the notes by their ids, as they were before the calls of a round that changes one of them.
  Map<String, String> _noteTitles = const {};

  /// The names the ids have for the model in this conversation.
  final _ids = ShortIds();

  Future<void> _askNotes(NoteKnowledge knowledge, String q, String previous, List<AiTurn> history, ChatMessage answer, AiCancel cancel, {bool follow = false, List<AiImage> attachedImages = const []}) async {
    final used = history.fold<int>(0, (sum, t) => sum + t.text.length);
    var budget = (ai.contextChars - used).clamp(1500, 1 << 30);
    for (var again = false;; again = true) {
      final given = await _readNotes(knowledge, q, previous, budget, answer);
      status = tr('Writing...');
      notifyListeners();
      var prompt = _tutorPrompt(_named(ai.converseNotesPrompt(_withStudent(given), q, history: history, images: attachedImages), q));
      if (follow) prompt = _askingNext(prompt);
      answer.prompt = prompt;
      try {
        await _write(prompt, answer, cancel, follow: follow);
        _takeWrittenQuestion(answer);
        return;
      } catch (e) {
        if (again || !_wasTooLarge(e, cancel)) rethrow;
        budget = math.min(budget, given.length) ~/ 2;
        answer.text = '';
      }
    }
  }

  /// Writes the answer to [prompt] into [answer]; a model that takes no pictures gets it without them.
  Future<void> _write(AiPrompt prompt, ChatMessage answer, AiCancel cancel, {required bool follow}) async {
    void partial(String said) {
      if (_tutoring) said = visibleAnswer(said);
      answer.text = follow ? _splitNext(said).text : said;
      notifyListeners();
    }

    String text;
    try {
      text = await ai.generate(prompt, maxTokens: ai.answerTokens, cancel: cancel, whole: false, onPartial: partial);
      // (nothing at all came back, which happens now and then: asked once more)
      if (text.trim().isEmpty && !cancel.cancelled) {
        cancel.cutOff = false;
        text = await ai.generate(prompt, maxTokens: ai.answerTokens, cancel: cancel, whole: false, onPartial: partial);
      }
    } on ImagesNotSupported {
      final fallback = answer.prompt = _stripImages(prompt);
      text = await ai.generate(fallback, maxTokens: ai.answerTokens, cancel: cancel, whole: false, onPartial: partial);
    }
    var tagged = false;
    if (follow) {
      final split = _splitNext(text);
      text = split.text;
      answer.next = split.next;
      tagged = split.cut;
    }
    answer.text = text.isEmpty && cancel.cancelled ? answer.text : text;
    // (cut off in the line of questions: the answer itself is whole)
    answer.cutOff = cancel.cutOff && !cancel.cancelled && !tagged;
    if (answer.text.trim().isEmpty) {
      answer.text = cancel.cancelled ? tr('(stopped)') : tr('The model gave no answer.');
      answer.failed = !cancel.cancelled;
      answer.next = const [];
    }
  }

  /// Whether a request failed only because there was too much in it, so that it is worth asking once more with less.
  static bool _wasTooLarge(Object e, AiCancel cancel) => !cancel.cancelled && AiService.tooLarge(e);

  static AiPrompt _stripImages(AiPrompt prompt) => AiPrompt(
        system: prompt.system,
        user: prompt.user,
        exact: prompt.exact,
        noThinking: prompt.noThinking,
        history: [
          for (final t in prompt.history)
            t.images.isEmpty ? t : AiTurn(t.fromUser, t.text, calls: t.calls, resultOf: t.resultOf),
        ],
      );

  /// The earlier questions with their answers (of the first [upTo] messages), newest last; a question whose answer failed or was
  /// stopped is left out. The newest answers are given whole as far as a quarter of the room of the model allows ("the second point
  /// of your list" must find it), older ones as far as [_olderRoom] goes with a roomy model, else shortened; at most [_historyMessages] turns.
  /// What [step] did to the note, with all of its words (as far as they are not very long).
  static String _didExactly(AgentStep step) {
    final said = jsonEncode({for (final e in step.args.entries) e.key: e.value is String && (e.value as String).length > 2000 ? '${(e.value as String).substring(0, 2000)}...' : e.value});
    return step.args.isEmpty ? step.action.summary : '${step.tool!.name} $said';
  }

  List<AiTurn> _history({int? upTo, bool includeLastUserImages = false}) {
    final end = upTo ?? messages.length;
    final pairs = <(String, String, List<AiImage>)>[];
    for (var i = 0; i + 1 < end; i += 2) {
      final q = messages[i], a = messages[i + 1];
      if (a.hidden != null || a.failed || (a.text.trim().isEmpty && a.tutor == null && a.work == null && a.job == null) || a.text == '(stopped)') continue;
      // (from a source that is switched off now, or a note locked since. An answer kept from before the sources were kept drew on the
      // open note, or on any note in the conversation about all of them.)
      final within = _within;
      if (within != null && !(a.drew ?? {scoping?.here ?? ''}).every(within.contains)) continue;
      // (for what follows, the assistant has to know what it changed)
      // (of the last answer also the words that went and came: "undo that" and "shorter" are about them)
      final latest = i + 3 >= end;
      final did = a.steps.where((s) => s.state == AgentStepState.done && !s.isNote).map((s) => latest && (s.tool?.changesNote ?? false) ? _didExactly(s) : latest && s.args['id'] is String && !s.action.summary.contains('${s.args['id']}') ? '${s.action.summary} (id ${s.args['id']})' : s.action.summary).join('; ');
      // (a job started from the app has no words of a model: a turn is never empty, some services refuse that)
      final said = [?a.work?.asText(), ?a.tutor?.forHistory(), if (a.text.isNotEmpty) a.text else if (a.job != null) AiTexts.jobStarted.fill()].join('\n');
      final told = _webRead ? _webUnmarked(said) : said;
      pairs.add((q.text, did.isEmpty ? told : '$told\n(Actions taken: $did)', q.images));
    }
    var room = ai.contextChars ~/ 4;
    final roomy = ai.contextChars >= _roomyChars && ai.inputSize != AiInputSize.compact;
    final turns = <AiTurn>[];
    // (the share of the history that is kept follows the setting for how much text is sent; the last exchange stays whole, the ones
    // before it shrink to their first lines: a follow-up refers to what was just said, not to what was said ten turns ago)
    final recent = pairs.reversed.take(roomy ? _historyMessages : (_historyMessages * ai.inputSize.share).round().clamp(2, _historyMessages ~/ 2)).toList();
    var older = math.min(_olderRoom, ai.contextChars ~/ 8);
    for (var i = 0; i < recent.length; i++) {
      final (q0, a, imgs) = recent[i];
      final old = i >= 2;
      final q = old && q0.length > 300 ? '${q0.substring(0, 300)}...' : q0;
      final least = (_historyLength * ai.inputSize.share).round().clamp(250, 700);
      final long = old ? math.min(a.length, roomy ? math.max(least, older) : least) : math.max(_historyLength, math.min(a.length, room - q.length));
      final said = a.length > long ? '${a.substring(0, long)}... ${AiTexts.answerCut.fill()}' : a;
      if (old) older -= said.length;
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
    final follow = sent.system.contains(AiTexts.nextQuestions.fill());
    void partial(String more) {
      answer.text = _joined(before, follow ? _splitNext(more).text : more);
      notifyListeners();
    }

    try {
      final prompt = AiPrompt(
        system: sent.system,
        history: [...sent.history, AiTurn(true, sent.user, images: sent.images), AiTurn(false, _webRead ? _webUnmarked(before) : before)],
        user: AiTexts.continueAnswer.fill(),
        noThinking: sent.noThinking,
      );
      String more;
      try {
        more = await ai.generate(prompt, maxTokens: ai.answerTokens, cancel: cancel, whole: false, onPartial: partial);
      } on ImagesNotSupported {
        more = await ai.generate(_stripImages(prompt), maxTokens: ai.answerTokens, cancel: cancel, whole: false, onPartial: partial);
      }
      var tagged = false;
      if (follow) {
        final split = _splitNext(more);
        more = split.text;
        if (split.next.isNotEmpty) answer.next = split.next;
        tagged = split.cut;
      }
      answer.text = _joined(before, _webRead ? _webRenumbered(more, answer.webNumbers) : more);
      answer.cutOff = cancel.cutOff && !cancel.cancelled && !tagged;
      // (asked again from here, the whole of it is the answer)
      answer.prompt = AiPrompt(system: sent.system, history: sent.history, user: sent.user, noThinking: sent.noThinking, images: sent.images);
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

  /// The last question, when it and its answer may be taken away to ask anew: not while busy, not one that changed something (that
  /// would be done twice), not one that stands for a locked note.
  ChatMessage? get _replaceable {
    if (_busy || messages.length < 2) return null;
    final answer = messages.last, question = messages[messages.length - 2];
    // (nor one whose question was worked on: asked again, it would count twice)
    if (answer.tutor?.touched ?? false) return null;
    // (nor a check the person started: asked again, it would be put to the model as a question)
    if (answer.work != null && answer.steps.isEmpty) return null;
    return answer.fromUser || !question.fromUser || question.hidden != null || answer.hidden != null || answer.acted || identical(answer, _marking) ? null : question;
  }

  /// Whether the last question and its answer may be taken away, to ask it again or ask another in its place.
  bool get canReplace => _replaceable != null;

  /// Asks the last question again (the answer to it is dropped). One that had Web has it again, when there is Web still; its search
  /// gets its card like any other.
  Future<void> retry() async {
    final question = _replaceable;
    if (question == null) return;
    messages.removeRange(messages.length - 2, messages.length);
    await _ask1(question.text, refs: question.refs, images: question.images, quote: question.quote, answerOnly: question.answerOnly, webAgain: question.askedWeb);
  }

  /// Asks [text] instead of the last question, with its pictures, its quote and those of its notes that [text] still names.
  Future<void> editLast(String text) async {
    final question = _replaceable;
    if (question == null || (text.trim().isEmpty && question.images.isEmpty)) return;
    messages.removeRange(messages.length - 2, messages.length);
    await _ask1(text, refs: [for (final r in question.refs) if (text.contains('@${r.title}')) r], images: question.images, quote: question.quote);
  }

  /// Asks to go on with what the last answer did not finish (see [ChatMessage.unfinished]).
  Future<void> goOn() async {
    if (_busy || messages.length < 2) return;
    final answer = messages.last, question = messages[messages.length - 2];
    if (answer.fromUser || !answer.unfinished || answer.hidden != null || question.hidden != null) return;
    final before = messages.length;
    // (the same work: the notes it was asked about and those the answer drew on stay with it)
    await _askOnce(tr('Go on with the rest'), refs: question.refs, quote: question.quote, goingOn: true, carried: answer.drew);
    if (messages.length == before + 2) await _verifyMeaning(messages.last);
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
