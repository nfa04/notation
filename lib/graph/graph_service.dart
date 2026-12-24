import '../util/user_message.dart';
import 'dart:async';

import '../util/apart.dart';

import 'package:flutter/foundation.dart';

import '../ai/ai_prompt.dart';
import '../ai/ai_service.dart';
import '../ai/text_provider.dart';
import '../automations/note_sorter.dart';
import '../data/note_data.dart';
import '../data/knowledge_repository.dart' show GraphVersion, SavedGraph;
import '../data/learning_repository.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../llm/embedding_service.dart';
import '../search/pdf_indexer.dart';
import 'contradictions.dart';
import 'fact_extractor.dart';
import 'graph_builder.dart';
import 'graph_edit_store.dart';
import 'graph_edits.dart';
import 'graph_layout.dart';
import 'graph_model.dart';
import 'topic_namer.dart';
import '../ai/citations.dart' show inkSaying;
import '../search/search_query.dart' show InkText;

/// Makes the graphs (see docs/graph-architecture.md) and keeps them. Nothing here runs on its own: [generate] is called by the
/// person.
class GraphService extends ChangeNotifier {
  final NoteRepository _notes;
  final AiService? ai;

  /// Whether the AI is switched on (the switch of the settings); off, nothing here runs and nothing is offered.
  final bool Function() enabled;

  /// The sentence model, and whether it is there to read with; without it a lexical stand-in reads.
  final TextEmbedder? embedder;
  final bool Function() embedderReady;

  /// Whether notes that cite the same source are joined (when citations are on).
  final bool Function() joinByCitations;

  /// Whether a key is a source of the library (for the `@key` of a sentence).
  final bool Function(String key)? isSource;

  GraphService(this._notes, {this.ai, bool Function()? enabled, this.embedder, bool Function()? embedderReady, bool Function()? joinByCitations, this.isSource, LearningRepository? learning})
      : enabled = enabled ?? (() => true),
        embedderReady = embedderReady ?? (() => false),
        joinByCitations = joinByCitations ?? (() => false),
        edits = GraphEditStore(learning ?? LearningRepository(_notes.database)) {
    _editChanges = edits.learning.changes.listen(_edited);
  }

  /// The notes the graphs are made of.
  NoteRepository get notes => _notes;

  /// What the person changed in the graphs (see graph_edits.dart). Its calls take the [doc] of a graph.
  final GraphEditStore edits;
  late final StreamSubscription<Set<String>> _editChanges;
  final _revisions = <String, int>{};

  /// Counts the changes of the edits of the graph [uid] (made here, synced or restored), for who keeps a picture of it.
  int editRevision(String uid) => _revisions[uid] ?? 0;

  void _edited(Set<String> groups) {
    var any = false;
    for (final g in groups) {
      if (!g.startsWith('g:')) continue;
      final uid = g.substring(2);
      _revisions[uid] = editRevision(uid) + 1;
      any = true;
      if (_lastMadeId != null && _saved.any((s) => s.id == _lastMadeId && s.uid == uid)) _lastMade = null;
    }
    if (any) notifyListeners();
  }

  @override
  void dispose() {
    _editChanges.cancel();
    super.dispose();
  }

  /// Sources cited by more notes than this say little about any two of them (a textbook everybody cites), so they join nobody.
  static const commonSource = 12;

  /// The pairs of [notes] that cite a source in common, with how many.
  static List<(String, String, int)> sharedSources(Map<String, Set<String>> cited, Set<String> notes) {
    final citedBy = <String, List<String>>{};
    for (final e in cited.entries) {
      if (!notes.contains(e.key)) continue;
      for (final key in e.value) {
        (citedBy[key] ??= []).add(e.key);
      }
    }
    final pairs = <(String, String), int>{};
    for (final group in citedBy.values) {
      if (group.length < 2 || group.length > commonSource) continue;
      group.sort();
      for (var i = 0; i < group.length; i++) {
        for (var j = i + 1; j < group.length; j++) {
          pairs.update((group[i], group[j]), (n) => n + 1, ifAbsent: () => 1);
        }
      }
    }
    return [for (final e in pairs.entries) (e.key.$1, e.key.$2, e.value)];
  }

  /// Whether the study tools (flashcards, quiz, questions) can be used: they need a model that is ready.
  bool get canStudy => enabled() && ai?.provider?.state == ProviderState.ready;

  /// How many requests of the study tools may go out at once (what the person allowed for the service).
  int get studyParallel => parallelOf(ai?.provider);

  /// What the model answers to a request of the study tools. Throws when there is no model.
  Future<String> studyComplete(AiPrompt prompt, {int maxTokens = 900, AiCancel? cancel}) {
    final provider = ai?.provider;
    if (!enabled() || provider == null || provider.state != ProviderState.ready) throw StateError(noFactWriterMessage);
    return AiService.completeWhole(provider, prompt, maxTokens: maxTokens, cancel: cancel);
  }

  /// How strictly things are joined (set in the graph's settings); null keeps what suits the mode and the reader.
  /// The folder (with its subfolders) whose notes the graph is made of; null: all notes.
  String? folderId;

  Future<List<FolderEntry>> folders() => _notes.listFolders();

  /// The titles of the notes by id (for the filter by note).
  Future<Map<String, String>> noteTitles() async => {for (final n in await _notes.listNotes()) n.id: n.title.isEmpty ? tr('Untitled') : n.title};

  /// The handwriting of note [noteId] that says one of [statements] (see [inkSaying]), or null.
  Future<InkText?> inkFor(String noteId, int? page, Iterable<String> statements, {int? through}) async => inkSaying(await _notes.text.inkTexts(noteId), page, statements, through: through);

  /// Whether a model writes the names of the topics (else a topic is named by its most telling words). Only when one is ready.
  bool nameTopics = false;

  /// Whether the sentence model is installed and ready: without it the graph follows shared words, not meaning.
  bool get hasSentenceModel => embedder != null && embedderReady();

  double? similarity;
  int neighbours = 4;
  int minTopicSize = 2;

  /// The least cosine used when [similarity] is not set.
  double defaultSimilarity(String mode) {
    final real = embedder != null && embedderReady();
    return real ? (mode == 'notes' ? 0.5 : 0.55) : (mode == 'notes' ? 0.3 : 0.35);
  }

  void resetTuning() {
    similarity = null;
    neighbours = 4;
    minTopicSize = 2;
    notifyListeners();
  }

  // The graphs that were kept (see [generate]); the view shows them as tabs.
  List<SavedGraph> _saved = const [];
  bool _listed = false;

  /// Whether the list of kept graphs was read (before that [graphs] is empty because nothing was asked yet).
  bool get listed => _listed;

  /// The kept graphs, oldest first (after [refresh]).
  List<SavedGraph> get graphs => _saved;

  /// The tab that was looked at last, so that it is the one shown when the view is opened again.
  int? selectedId;

  /// Reads the list of kept graphs (once; a graph made, renamed or removed here keeps it up to date).
  Future<void> refresh({bool force = false}) async {
    if (_listed && !force) return;
    _saved = await _notes.knowledge.listGraphs();
    _listed = true;
    if (selectedId != null && !_saved.any((g) => g.id == selectedId)) selectedId = null;
    selectedId ??= _saved.isEmpty ? null : _saved.last.id;
  }

  // ---- earlier pictures (see [KnowledgeRepository.keptVersions])

  /// The earlier pictures of the graph [uid], newest first.
  Future<List<GraphVersion>> versionsOf(String uid) => _notes.knowledge.listGraphVersions(uid: uid);

  /// The earlier pictures of every graph, newest first.
  Future<List<GraphVersion>> allVersions() => _notes.knowledge.listGraphVersions();

  Future<KnowledgeGraph?> loadVersion(int id) async {
    final payload = await _notes.knowledge.loadGraphVersion(id);
    return payload == null ? null : KnowledgeGraph.decode(payload);
  }

  Future<void> deleteVersion(int id) => _notes.knowledge.deleteGraphVersion(id);

  /// Brings the earlier picture [id] back as its graph's picture (the current one becomes an earlier picture); the id of the graph.
  Future<int?> restoreVersion(int id) async {
    final graphId = await _notes.knowledge.restoreGraphVersion(id);
    if (graphId != null) {
      await refresh(force: true);
      if (_lastMadeId == graphId) {
        _lastMadeId = null;
        _lastMade = null;
      }
    }
    notifyListeners();
    return graphId;
  }

  /// The picture of the kept graph [id] as it is shown: with the person's edits (null: there is none). Never keep it.
  Future<KnowledgeGraph?> load(int id) async => (await loadEdited(id))?.graph;

  /// The graph with its edits, and what of them no longer fits.
  Future<GraphEditResult?> loadEdited(int id) async {
    final d = await doc(id);
    return d == null ? null : edits.load(d);
  }

  /// The kept graph [id] as the edits are made against it.
  Future<GraphDoc?> doc(int id) async {
    final uid = await _notes.knowledge.graphUid(id);
    final raw = uid == null ? null : await loadRaw(id);
    return raw == null ? null : (uid: uid!, raw: raw);
  }

  /// The graph [id] as it was made, without the edits: for making it again and for comparing it.
  Future<KnowledgeGraph?> loadRaw(int id) async {
    final payload = await _notes.knowledge.loadGraph(id);
    return payload == null ? null : KnowledgeGraph.decode(payload);
  }

  Future<void> rename(int id, String name) async {
    final clean = name.trim();
    if (clean.isEmpty) return;
    await _notes.knowledge.renameGraph(id, clean);
    _saved = [
      for (final g in _saved)
        if (g.id == id) g.named(clean) else g,
    ];
    notifyListeners();
  }

  /// Keeps a new graph with nothing in it, to be filled by hand; its number.
  Future<int> createBlank([String name = '']) async {
    await refresh();
    var clean = name.trim();
    if (clean.isEmpty) {
      final taken = {for (final g in _saved) g.name};
      clean = tr('New graph');
      for (var n = 2; taken.contains(clean); n++) {
        clean = '${tr('New graph')} ($n)';
      }
    }
    final id = await _notes.knowledge.saveGraph(
      name: clean,
      mode: 'facts',
      folderId: null,
      payload: KnowledgeGraph(mode: 'facts', builtAt: DateTime.now(), nodes: [], edges: [], clusters: [], embedder: manualEmbedder).encode(),
    );
    await refresh(force: true);
    selectedId = id;
    notifyListeners();
    return id;
  }

  /// Forgets the kept graph [id] and its edits; the notes and their facts stay.
  Future<void> remove(int id) async {
    final uid = await _notes.knowledge.graphUid(id);
    await _notes.knowledge.deleteGraph(id);
    if (uid != null) await edits.removeAll(uid);
    _saved = [
      for (final g in _saved)
        if (g.id != id) g,
    ];
    if (selectedId == id) selectedId = _saved.isEmpty ? null : _saved.last.id;
    if (_lastMadeId == id) {
      _lastMadeId = null;
      _lastMade = null;
    }
    notifyListeners();
  }

  /// What a new graph is called: its kind and what it is made of, with a number when another has that name.
  Future<String> _nameFor(String mode, String? folder) async {
    final scope = folder == null
        ? tr('All notes')
        : (await folders())
                  .where((f) => f.id == folder)
                  .map((f) => f.name)
                  .firstOrNull ??
              tr('All notes');
    final base = '${mode == 'notes' ? tr('Notes') : tr('Facts')}: $scope';
    final taken = {for (final g in _saved) g.name};
    if (!taken.contains(base)) return base;
    for (var n = 2; ; n++) {
      if (!taken.contains('$base ($n)')) return '$base ($n)';
    }
  }

  // The run in progress lives here, not in the view, so that it goes on when the person looks at another tab.
  String? _runningMode;
  String _what = '';
  double? _done;
  String? _problem;
  AiCancel? _cancel;
  int _finished = 0; KnowledgeGraph? _lastMade;
  int? _lastMadeId;
  int? _replacing;

  /// The mode ('notes' or 'facts') being made, or null.
  String? get runningMode => _runningMode;
  String get what => _what;
  double? get done => _done;

  /// Why the last run made nothing, if it did not.
  String? get problem => _problem;

  /// Counts the runs that ended; a view that sees it change looks at [lastMade].
  int get finished => _finished;

  /// The graph the last run made and the id it was kept under (null: none this session).
 KnowledgeGraph? get lastMade => _lastMade;
  int? get lastMadeId => _lastMadeId;

  /// The kept graph the run in progress makes again (null: it makes a new one).
  int? get replacing => _replacing;

  /// The kept graph the last run that finished made over (null: it made a new one), so that the view can show what changed.
  int? get lastReplaced => _lastReplaced;
  int? _lastReplaced;

  void stop() => _cancel?.cancel();

  /// Starts [generate] in the background and reports through the listeners; one run at a time.
  Future<void> start(String mode, {bool noteHubs = false, int? replace}) async {
    if (_runningMode != null) return;
    if (!enabled()) {
      _problem = tr('The AI features are turned off.');
      notifyListeners();
      return;
    }
    final cancel = _cancel = AiCancel();
    _runningMode = mode;
    _replacing = replace;
    _problem = null;
    _notice = null;
    _unread = 0;
    _what = tr('Starting...');
    _done = null;
    notifyListeners();
    try {
      final graph = await generate(mode, noteHubs: noteHubs,
        replace: replace, cancel: cancel, progress: (what, done) {
        _what = what;
        _done = done;
        notifyListeners();
      });
      _lastReplaced = graph == null ? null : replace;
      if (graph == null &&!cancel.cancelled) {
        _problem = mode == 'facts' && _unread > 0
            ? tr('The AI model did not write any facts that could be used. A bigger model, or another one, may do better.')
            : tr('There is nothing to make a graph of yet: the notes have no text.');
      }
      if (graph != null && _unread > 0) _notice = [?_notice, trCount(_unread, 'One part of the notes gave no usable facts.', '{n} parts of the notes gave no usable facts.')].join(' ');
    } catch (e) {
      _problem = userMessage(e);
    } finally {
      _runningMode = null;
      _replacing = null;
      _finished++;
      notifyListeners();
    }
  }

  int _unread = 0;
  String? _notice;

  /// Something the last run wants to say although it made a graph (parts of the notes the model could not use).
  String? get notice => _notice;

  /// Whether the model that writes facts can be used now.
  bool get canWrite => enabled() && ai?.provider?.state == ProviderState.ready;

  /// Who writes the facts: the provider that is chosen (as everywhere else) and its model, for the screen.
  String get writerName {
    final provider = ai?.provider;
    if (provider == null) return tr('No AI provider');
    var name = tr(provider.label);
    if (provider is SelectableModels) {
      final models = provider as SelectableModels;
      final chosen = models.modelOptions.where((o) => o.id == models.selectedModelId).firstOrNull;
      if (chosen != null) name = '$name - ${tr(chosen.label)}';
    }
    return name;
  }

  Future<bool> _allFactsUpToDate(List<NoteSummary> notes, FactExtractor extractor) async {
    // (a note whose facts are kept needs no model: it is only the first time, or after a change, that one is asked for)
    for (final n in notes) {
      final state = await _notes.knowledge.factState(n.id);
      if (state == null || state.extractor != FactExtractor.version) return false;
    }
    return true;
  }

  /// Topics of at least this many nodes are named by the model; a request holds this many topics at most.
  static const _namesPerRequest = 20;

  /// The names the model gives the topics of [graph], by topic number. A topic that has nearly the same members as one of [before] that a
  /// model named keeps that name (so that a graph made again does not rename everything, and costs no request); the others are asked
  /// for. A request that fails leaves those topics with their words and says so in [notice].
  Future<Map<int, String>> _modelNames(KnowledgeGraph graph, KnowledgeGraph? before, AiCancel? cancel, void Function(String what, double? done)? progress) async {
    final members = <int, Set<String>>{};
    for (final n in graph.nodes) {
      if (n.kind != GraphNodeKind.topic && n.cluster >= 0) (members[n.cluster] ??= {}).add(n.id);
    }
    final result = <int, String>{};
    if (before != null) {
      final old = <int, Set<String>>{};
      for (final n in before.nodes) {
        if (n.kind != GraphNodeKind.topic && n.cluster >= 0) (old[n.cluster] ??= {}).add(n.id);
      }
      for (final c in before.clusters) {
        if (!c.named || old[c.id] == null) continue;
        final was = old[c.id]!;
        int? best;
        var bestScore = 0.6;
        for (final e in members.entries) {
          if (result.containsKey(e.key)) continue;
          final common = e.value.intersection(was).length;
          final score = common / (e.value.length + was.length - common);
          if (score >= bestScore) {
            best = e.key;
            bestScore = score;
          }
        }
        if (best != null) result[best] = c.label;
      }
    }
    final todo = [for (final c in graph.clusters) if (!result.containsKey(c.id) && (members[c.id]?.length ?? 0) >= 2) c];
    final provider = ai?.provider;
    if (todo.isEmpty || provider == null) return result;
    // the middle of a topic tells most: its best joined nodes first
    final byTopic = <int, List<GraphNode>>{};
    for (final n in graph.nodes) {
      if (n.kind != GraphNodeKind.topic && n.cluster >= 0 && n.label.isNotEmpty) (byTopic[n.cluster] ??= []).add(n);
    }
    for (final list in byTopic.values) {
      list.sort((a, b) => b.size.compareTo(a.size));
    }
    final batches = [for (var at = 0; at < todo.length; at += _namesPerRequest) todo.skip(at).take(_namesPerRequest).toList()];
    var named = 0;
    var failed = false;
    // (the requests go out as many at a time as the person allowed for the service; the names of the ones that were answered are kept)
    final replies = await runParallel(batches, parallelOf(provider), (batch, _) async {
      if (failed) return null;
      try {
        final reply = await provider.complete(
          topicNamePrompt([for (final c in batch) TopicSample(c.id + 1, c.label, [for (final n in (byTopic[c.id] ?? const <GraphNode>[]).take(8)) n.label])]),
          maxTokens: 40 * batch.length + 60,
          cancel: cancel,
        );
        progress?.call(tr('Naming the topics...'), ++named / batches.length);
        return reply;
      } catch (e) {
        if (!failed) {
          failed = true;
          final why = userMessage(e);
          _notice = [?_notice, tr('The topics could not be named by the model ({error}); they keep their words.', {'error': why})].join(' ');
        }
        return null;
      }
    }, cancel: cancel);
    for (var b = 0; b < batches.length; b++) {
      final reply = replies[b];
      if (reply == null) continue;
      final got = parseTopicNames(reply, {for (final c in batches[b]) c.id + 1});
      for (final e in got.entries) {
        result[e.key - 1] = e.value;
      }
    }
    return result;
  }

  /// Takes the facts out of [notes], as many notes at a time as the service allows. (A method of its own: a closure made inside [generate]
  /// would share its scope with the ones that go to an isolate, and copy all of it.)
  Future<void> _extractFacts(FactExtractor extractor, List<NoteSummary> notes, Map<String, String> titles, void Function(String what, double? done)? progress, AiCancel? cancel) async {
    final pool = AiPool.of(ai?.provider);
    var finished = 0;
    await runParallel(notes, pool.width, (n, _) async {
      final text = tr('Taking the facts out of "{title}" ({model})...', {'title': titles[n.id], 'model': writerName});
      progress?.call(text, finished / notes.length);
      await extractor.extract(n.id, cancel: cancel, pool: pool);
      finished++;
      progress?.call(text, finished / notes.length);
    }, cancel: cancel);
  }

  /// Makes the graph of [mode] ('notes' or 'facts') now and keeps it as a new one, or in the place of the kept graph [replace]
  /// (which keeps its name). The facts are written by the chosen AI provider (and
  /// there are none without one: [StateError]). [progress] is told what is going on and how far (0..1, null when not known). Cancelling
  /// [cancel] stops at the next step and keeps the old graph.
  Future<KnowledgeGraph?> generate(
    String mode, {
    bool noteHubs = false,
    int? replace,
    void Function(String what, double? done)? progress,
    AiCancel? cancel,
  }) async {
    if (!enabled()) throw StateError(tr('The AI features are turned off.'));
    final real = embedder != null && embedderReady();
    final TextEmbedder emb = real ? embedder! : const LexicalEmbedder();
    final settings = GraphSettings(minSimilarity: similarity ?? defaultSimilarity(mode), neighbours: neighbours, minTopicSize: minTopicSize, noteHubs: noteHubs && mode == 'facts', topicHubs: mode == 'facts');
    Set<String>? inFolder;
    if (folderId != null) {
      final folders = await _notes.listFolders();
      inFolder = {folderId!};
      for (var grew = true; grew;) {
        grew = false;
        for (final f in folders) {
          if (f.parentId != null && inFolder.contains(f.parentId) && inFolder.add(f.id)) grew = true;
        }
      }
    }
    final notes = [for (final n in await _notes.listNotes()) if (!n.locked && (inFolder == null || (n.folderId != null && inFolder.contains(n.folderId)))) n];
    if (notes.isEmpty) return null;
    final titles = {for (final n in notes) n.id: n.title.isEmpty ? tr('Untitled') : n.title};

    progress?.call(tr('Reading the PDFs...'), null);
    await PdfIndexer(_notes).run(stop: () => cancel?.cancelled ?? false); // so that the text of PDFs counts too
    final inputs = <GraphInput>[];
    final inFacts = <StoredFact>[];
    if (mode == 'notes') {
      final sorter = NoteSorter(_notes, emb, ready: () => true);
      for (var i = 0; i < notes.length; i++) {
        if (cancel?.cancelled ?? false) return null;
        progress?.call(tr('Reading the notes...'), i / notes.length);
        final n = notes[i];
        final text = await _notes.text.noteText(n.id, limit: 1500);
        inputs.add(GraphInput(
          id: n.id,
          kind: GraphNodeKind.note,
          label: titles[n.id]!,
          detail: text.length > 220 ? '${text.substring(0, 220)}…' : text,
          noteId: n.id,
          vector: await sorter.vectorOf(n.id),
          keywords: telltaleWords(text).take(40).toList(),
        ));
      }
    } else {
      final extractor = FactExtractor(_notes, emb, ai: ai);
      if (!extractor.canWrite && !await _allFactsUpToDate(notes, extractor)) throw StateError(noFactWriterMessage);
      // the notes are read as many at a time as the person allowed for the service (their windows share the same limit)
      await _extractFacts(extractor, notes, titles, progress, cancel);
      if (cancel?.cancelled ?? false) return null;
      _unread = extractor.unreadWindows;
      progress?.call(tr('Joining the facts...'), null);
      final wanted = {for (final n in notes) n.id};
      for (final f in await _notes.knowledge.allFacts()) {
        if (!wanted.contains(f.noteId)) continue;
        inFacts.add(f);
        inputs.add(GraphInput(
          id: 'f${f.id}',
          kind: GraphNodeKind.fact,
          label: f.title,
          detail: f.sentence,
          noteId: f.noteId,
          page: f.page,
          tag: f.tag,
          vector: f.vector,
          keywords: f.keywords,
        ));
      }
    }
    if (inputs.isEmpty) return null;
    if (cancel?.cancelled ?? false) return null;

    progress?.call(tr('Placing everything...'), null);
    final links = mode == 'notes' ? await _notes.knowledge.noteLinks() : const <(String, String)>[];
    // (two facts of different notes that give different numbers for the same thing)
    final clashes = mode == 'facts'
        ? [
            for (final c in findContradictions([for (final f in inFacts) f])) ('f${c.a.id}', 'f${c.b.id}'),
          ]
        : const <(String, String)>[];
    final shared = mode == 'notes' && joinByCitations() ? sharedSources(await _notes.knowledge.noteCitations(isSource: isSource), {for (final n in notes) n.id}) : const <(String, String, int)>[];
    // (only plain data may go into the closure: the embedder holds a model and cannot be sent to the isolate)
    final modelId = emb.modelId;
    // making a graph again keeps what is there where it was (the picture changes only where the notes did)
    Map<String, (double, double)>? start;
    Map<String, (double, double)>? pins;
    KnowledgeGraph? before;
    if (replace != null) {
      before = await loadRaw(replace);
      // (a graph made by hand is not made again from the notes)
      if (before != null && before.embedder == manualEmbedder) throw StateError(tr('This graph was made by hand: it cannot be generated from notes.'));
      if (before != null && before.mode != mode) before = null;
      if (before != null) start = placesOf(before);
      // (what the person pinned stays where it was put, and the rest is laid out around it)
      final shown = before == null ? null : await loadEdited(replace);
      if (shown != null) pins = {for (final n in shown.graph.nodes) if (n.pinned && n.kind != GraphNodeKind.topic) n.id: (n.x, n.y)};
    }
    final encoded = await runApart(() {
      final g = buildGraph(mode, inputs, links: links, shared: shared, clashes: clashes, settings: settings, embedder: modelId);
      layoutGraph(g, iterations: inputs.length > 2500 ? 70 : 150, start: start, pinned: pins);
      return g.encode();
    });
    final graph = KnowledgeGraph.decode(encoded)!;
    final names = nameTopics && canWrite ? await _modelNames(graph, before, cancel, progress) : const <int, String>{};
    if (cancel?.cancelled ?? false) return null;
    String topicName(GraphNode n) => names[n.cluster] ?? n.label;
    // a note hub carries the title of its note, a topic hub the name of its topic
    final named = KnowledgeGraph(
      mode: graph.mode,
      builtAt: graph.builtAt,
      embedder: graph.embedder,
      clusters: [for (final c in graph.clusters) names.containsKey(c.id) ? GraphCluster(c.id, names[c.id]!, c.size, named: true) : c],
      edges: graph.edges,
      nodes: [
        for (final n in graph.nodes)
          n.kind == GraphNodeKind.note && n.label.isEmpty
              ? (GraphNode(id: n.id, kind: n.kind, label: titles[n.noteId] ?? '', noteId: n.noteId, cluster: n.cluster, x: n.x, y: n.y, size: n.size))
              : n.kind == GraphNodeKind.topic && names.containsKey(n.cluster)
                  ? GraphNode(id: n.id, kind: n.kind, label: topicName(n), cluster: n.cluster, x: n.x, y: n.y, size: n.size)
                  : n,
      ],
    );
    await refresh();
    final id = await _notes.knowledge.saveGraph(
      name: replace != null && _saved.any((g) => g.id == replace)
          ? ''
          : await _nameFor(mode, folderId),
      mode: mode,
      folderId: folderId,
      payload: named.encode(),
      replace: replace,);
    await refresh(force: true);
    _lastMade = await load(id) ?? named;
    _lastMadeId = selectedId = id;
    return named;
  }
}
