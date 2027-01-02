import 'package:material_symbols_icons/symbols.dart';
import 'dart:async';

import '../data/audio_repository.dart';
import '../models/spoken.dart';
import '../widgets/paper.dart';
import 'package:flutter/material.dart' hide Text;

import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../data/tag_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../search/pdf_indexer.dart';
import '../search/search_filter.dart';
import '../search/search_memory.dart';
import '../ai/citations.dart' show quoteQuery;
import '../ai/note_knowledge.dart';
import 'package:notation_content/search/search_query.dart';
import '../style/motion.dart';
import '../style/platform_dialog.dart';
import '../style/touch_size.dart';
import 'note_actions.dart';

/// Search across all notes: plain words or a regular expression, in titles, written documents, text boxes and the text of PDFs.
/// Tapping a result opens the note at that place with the search still on in it.
class SearchView extends StatefulWidget {
  final NoteRepository repository;

  /// Opens a note at [page] (0-based, -1 for no page in particular) with [query] marked in it.
  final void Function(String noteId, SearchQuery query, int page) onOpen;

  /// The search as it was left, and told whenever it changes.
  final SearchQuery? initial;
  final ValueChanged<SearchQuery>? onChanged;

  /// Where to look, as it was left, and told whenever it changes.
  final SearchFilter? initialFilter;
  final ValueChanged<SearchFilter>? onFilterChanged;

  /// The tags of notes, to filter by; null: no tags.
  final TagRepository? tags;

  /// Finds notes by what they say (not by their words); null: that way of searching is not offered.
  final NoteKnowledge? knowledge;

  /// The one menu of a note (see [NoteActions]), made for this list: it is given what to call when something it did changes what the list shows
  /// (the list is searched again). Null: a result has no menu.
  final NoteActions Function(VoidCallback onChanged)? noteActions;

  const SearchView({super.key, required this.repository, required this.onOpen, this.initial, this.onChanged, this.initialFilter, this.onFilterChanged, this.tags, this.knowledge, this.noteActions, this.onOpenMoment});

  /// Opens a note and plays a moment of one of its recordings (what was said was found).
  final void Function(String noteId, String audioId, int ms)? onOpenMoment;

  @override
  State<SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<SearchView> {
  late final NoteActions? _noteActions = widget.noteActions?.call(() {
    if (mounted) unawaited(_search());
  });

  late final _text = TextEditingController(text: widget.initial?.text ?? '');
  late bool _regex = widget.initial?.regex ?? false;
  late bool _case = widget.initial?.caseSensitive ?? false;
  late bool _word = widget.initial?.wholeWord ?? false;
  late SearchFilter _filter = widget.initialFilter ?? SearchFilter();
  late bool _showFilters = !_filter.isDefault;
  SearchOrder _order = SearchOrder.relevance;
  late final SearchMemory _memory = SearchMemory(widget.repository.settings);
  List<SavedSearch> _recent = const [];
  Map<String, Set<String>> _tagsOfNotes = {};
  Map<String, int> _tagCounts = {};

  Timer? _debounce;
  RunningSearch? _running;
  SearchResults? _results;
  int _searchTurn = 0;

  Map<String, List<SearchHit>> _cachedByNote = const {};
  List<String> _cachedOrder = const [];
  SearchResults? _cacheResults;
  SearchOrder? _cacheSearchOrder;
  (String, bool, bool, bool, bool)? _cacheQueryKey;
  Map<String, NoteSummary>? _cacheNotes;

  void _syncGroupedResults() {
    final r = _results;
    final q = _query;
    final qKey = (q.text, q.regex, q.caseSensitive, q.wholeWord, q.fuzzy);
    if (identical(r, _cacheResults) &&
        _order == _cacheSearchOrder &&
        qKey == _cacheQueryKey &&
        identical(_notes, _cacheNotes)) {
      return;
    }
    _cacheResults = r;
    _cacheSearchOrder = _order;
    _cacheQueryKey = qKey;
    _cacheNotes = _notes;
    final byNote = <String, List<SearchHit>>{};
    for (final h in r?.hits ?? const <SearchHit>[]) {
      byNote.putIfAbsent(h.noteId, () => []).add(h);
    }
    final order = [
      for (final n in _notes.values)
        if (byNote.containsKey(n.id)) n.id,
      for (final id in byNote.keys)
        if (!_notes.containsKey(id)) id,
    ];
    switch (_order) {
      case SearchOrder.relevance:
        // (all words before some, a match as typed before a typo, the name before the body, a recent note before an old one)
        final ranked = r == null ? const <String>[] : rankNotes(r, q, changed: {for (final n in _notes.values) n.id: n.updatedAt});
        order
          ..clear()
          ..addAll(ranked);
      case SearchOrder.changed:
        break; // (the notes come most recently changed first)
      case SearchOrder.mostMatches:
        order.sort((a, b) => (r!.countByNote[b] ?? 0).compareTo(r.countByNote[a] ?? 0));
      case SearchOrder.title:
        order.sort((a, b) => (_notes[a]?.title ?? '').toLowerCase().compareTo((_notes[b]?.title ?? '').toLowerCase()));
    }
    _cachedByNote = byNote;
    _cachedOrder = order;
  }

  /// Nothing was found as typed, so these are the matches of similar words (typos allowed).
  bool get _similar => _results?.similar ?? false;

  /// Search by meaning: what the notes say about the words, not the words themselves.
  bool _meaning = false;
  Retrieval? _found;
  int _asked = 0;
  String? _failure;
  bool _busy = false;

  Map<String, NoteSummary> _notes = {};
  Map<String, FolderEntry> _folders = {};
  late final PdfIndexer _indexer = PdfIndexer(widget.repository);
  String? _reading;
  bool _gone = false;

  /// All the text there is to search, kept while this screen is open: it is read from the database once, not at every letter typed.
  /// It is read again when a note changed or text was read from a PDF or handwriting since.
  List<SearchSource>? _sources;
  int _sourcesVersion = -1;
  bool _sourcesStale = true;
  final List<StreamSubscription<String>> _changeSubs = [];
  StreamSubscription<void>? _soundSub;
  StreamSubscription<void>? _indexSub;

  Future<List<SearchSource>> _allSources() async {
    final text = widget.repository.text;
    if (_sources == null || _sourcesStale || _sourcesVersion != text.indexVersion) {
      _sourcesStale = false;
      _sourcesVersion = text.indexVersion;
      _sources = await text.searchSources();
    }
    return [..._sources!, ..._spokenSources()];
  }

  /// What was said in the recordings, read from their transcript files once while this screen is open (and again when a sound or a
  /// note changed). Locked notes give nothing. The passages are only ever added to, so that the hits on the screen keep naming the
  /// moment they were found at.
  final List<SpokenPassage> _moments = [];
  final Map<String, int> _momentIndex = {};

  /// Null: not read yet, or it may have changed since.
  List<SearchSource>? _said;
  bool _saidReading = false;
  int _saidChanges = 0;

  void _dropSaid() {
    _said = null;
    _saidChanges++;
  }

  /// What was said, as far as it has been read. A search never waits for the files: what is written is found at once, and the search is
  /// made again when what was said is there.
  List<SearchSource> _spokenSources() {
    final said = _said;
    if (said != null) return said;
    final audio = AudioRepository.of(widget.repository.database);
    if (audio != null && !_saidReading) unawaited(_readSpoken(audio));
    return const [];
  }

  Future<void> _readSpoken(AudioRepository audio) async {
    _saidReading = true;
    final changes = _saidChanges;
    final out = <SearchSource>[];
    try {
      for (final p in await audio.spokenOfAll()) {
        final i = _momentIndex.putIfAbsent('${p.noteId}|${p.audioId}|${p.startMs}|${p.text}', () {
          _moments.add(p);
          return _moments.length - 1;
        });
        out.add(SearchSource(p.noteId, SearchPlace.spoken, p.text, page: i));
      }
    } catch (e) {
      debugPrint('what was said could not be read: $e');
    }
    _saidReading = false;
    if (_gone) return;
    // (changed while it was read: a note may have been locked meanwhile, so it is read again)
    if (changes != _saidChanges) return _readSpoken(audio);
    _said = out;
    if (!_meaning && (out.isNotEmpty || _busy)) unawaited(_search());
  }

  /// The passage a hit in what was said is in (null for any other hit).
  SpokenPassage? _momentOf(SearchHit h) => h.place == SearchPlace.spoken && h.page >= 0 && h.page < _moments.length ? _moments[h.page] : null;

  /// Opens the note of a hit: at its page, or playing the moment it was said.
  void _openHit(String id, SearchQuery query, SearchHit hit) {
    _remember();
    final said = _momentOf(hit);
    if (said != null && widget.onOpenMoment != null) {
      widget.onOpenMoment!(id, said.audioId, said.startMs);
    } else {
      widget.onOpen(id, query, hit.place == SearchPlace.spoken ? -1 : hit.page);
    }
  }

  SearchQuery get _query => SearchQuery(_text.text, regex: _regex, caseSensitive: _case, wholeWord: _word);

  @override
  void initState() {
    super.initState();
    for (final stream in [widget.repository.changes, widget.repository.saved]) {
      _changeSubs.add(stream.listen((_) {
        _sourcesStale = true;
        _dropSaid();
      }));
    }
    // (the count of notes indexed is shown while the index is filled, and the search is made again when it is whole)
    _indexSub = widget.repository.text.indexingChanges.listen((_) {
      if (_gone) return;
      setState(() {});
      if (widget.repository.text.indexing == null && !_meaning && !_query.isEmpty) _search();
    });
    if (AudioRepository.of(widget.repository.database) case final audio?) _soundSub = audio.changes.listen((_) => _dropSaid());
    _load();
  }

  Future<void> _load() async {
    final notes = await widget.repository.listNotes();
    final folders = await widget.repository.listFolders();
    final tagsOfNotes = await widget.tags?.all() ?? <String, Set<String>>{};
    final tagCounts = await widget.tags?.counts() ?? <String, int>{};
    final recent = await _memory.recent();
    if (_gone) return;
    setState(() {
      _notes = {for (final n in notes) n.id: n};
      _folders = {for (final f in folders) f.id: f};
      _tagsOfNotes = tagsOfNotes;
      _tagCounts = tagCounts;
      _recent = recent;
    });
    if (!_query.isEmpty) _search();
    unawaited(widget.repository.text.ensureFtsPopulated());
    unawaited(_readPdfs());
  }

  Future<void> _readPdfs() async {
    await _indexer.run(
      stop: () => _gone,
      progress: (done, all) {
        if (_gone) return;
        setState(() => _reading = all == 0 || done == all ? null : tr('Reading PDFs: {done} of {all}', {'done': done, 'all': all}));
      },
    );
    if (!_gone && !_query.isEmpty) _search();
  }

  void _changed() {
    widget.onChanged?.call(_query);
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), _search);
    setState(() {});
  }

  /// The notes and passages that fit what was typed, by meaning.
  Future<void> _searchMeaning() async {
    final knowledge = widget.knowledge;
    final text = _text.text.trim();
    _running?.cancel();
    final turn = ++_asked;
    if (knowledge == null || text.isEmpty) {
      setState(() {
        _found = null;
        _failure = null;
        _busy = false;
      });
      return;
    }
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      final allowed = {
        for (final n in _notes.values)
          if (_filter.allowsNote(n, _folders, noteTags: _tagsOfNotes[n.id] ?? const {})) n.id,
      };
      // (with no filter they are no choice of the person: all of them would be read first)
      final r = await knowledge.retrieve(text, notes: 12, passages: 36, connect: false, only: allowed.length == _notes.length ? null : allowed);
      if (_gone || turn != _asked) return;
      // (it always names the closest notes, however far off: only those about as close as the best are shown)
      final best = r.notes.where((n) => allowed.contains(n.id)).toList();
      final top = best.isEmpty ? 0.0 : best.map((n) => n.score).reduce((a, b) => a > b ? a : b);
      final shown = [for (final n in best) if (n.score >= 0.2 && n.score >= top * 0.5) n];
      final ids = {for (final n in shown) n.id};
      setState(() {
        _found = Retrieval(shown, [for (final p in r.passages) if (ids.contains(p.noteId) && p.score >= 0.15) p]);
        _busy = false;
      });
    } catch (e) {
      if (_gone || turn != _asked) return;
      setState(() {
        _found = null;
        _busy = false;
        _failure = tr('The search failed.');
      });
    }
  }

  Set<String> _folderTreeIds(String rootId) {
    final ids = <String>{rootId};
    var grew = true;
    while (grew) {
      grew = false;
      for (final f in _folders.values) {
        if (f.parentId != null && ids.contains(f.parentId) && ids.add(f.id)) grew = true;
      }
    }
    return ids;
  }

  Future<void> _search() async {
    if (_meaning) return _searchMeaning();
    final query = _query;
    _running?.cancel();
    final turn = ++_searchTurn;
    if (query.isEmpty || query.problem != null) {
      setState(() {
        _results = null;
        _failure = null;
        _busy = false;
      });
      return;
    }
    setState(() {
      _busy = true;
      _failure = null;
    });
    if (!query.regex && !query.caseSensitive && !query.wholeWord && !query.fuzzy) {
      final fts = await widget.repository.text.searchFts(
        query.text,
        folderIds: _filter.folderId == null ? null : _folderTreeIds(_filter.folderId!),
        favoritesOnly: _filter.favoritesOnly,
        isPdf: switch (_filter.kind) {
          SearchKind.any => null,
          SearchKind.notes => false,
          SearchKind.pdfs => true,
        },
        sinceMs: _filter.age.span == null ? null : DateTime.now().subtract(_filter.age.span!).millisecondsSinceEpoch,
        places: _filter.places.length == SearchPlace.values.length ? null : _filter.places,
        tags: _filter.tags.isEmpty ? null : _filter.tags,
        wait: false,
      );
      if (_gone || turn != _searchTurn) return;
      final filling = widget.repository.text.indexing != null;
      if (fts != null && (fts.isNotEmpty || filling)) {
        // (while the index is filled the titles are taken from the list of notes, so that every one of them is found at once; what
        // was said is not in that index: it is looked through as it is)
        final found = !filling
            ? fts
            : [
                for (final s in fts)
                  if (s.place != SearchPlace.title) s,
                for (final n in _notes.values)
                  if (n.title.isNotEmpty) SearchSource(n.id, SearchPlace.title, n.title),
              ];
        final ftsSources = _filter.apply([...found, ..._spokenSources()], _notes, _folders, tagsOfNotes: _tagsOfNotes);
        if (ftsSources.isNotEmpty) {
          final run = RunningSearch.start(query, ftsSources);
          _running = run;
          try {
            final r = await run.results;
            if (_gone || turn != _searchTurn || _running != run) return;
            if (r.total > 0 && !r.similar && !r.partial) {
              setState(() {
                _results = r;
                _busy = false;
              });
              return;
            }
          } catch (e) {
            if (_gone || searchWasCancelled(e) || turn != _searchTurn || _running != run) return;
          }
        }
      }
    }
    final all = await _allSources();
    if (_gone || turn != _searchTurn) return;
    final sources = _filter.apply(all, _notes, _folders, tagsOfNotes: _tagsOfNotes);
    final run = RunningSearch.start(query, sources);
    _running = run;
    try {
      final r = await run.results;
      if (_gone || turn != _searchTurn || _running != run) return;
      setState(() {
        _results = r;
        _busy = _saidReading && r.total == 0; // (nothing written fits, and what was said is still being read: not "nothing found" yet)
      });
    } catch (e) {
      if (_gone || searchWasCancelled(e) || turn != _searchTurn || _running != run) return;
      setState(() {
        _results = null;
        _busy = false;
        _failure = e is SearchTooSlow ? tr('That pattern takes too long to try.') : tr('The search failed.');
      });
    }
  }

  @override
  void dispose() {
    _gone = true;
    for (final sub in _changeSubs) {
      sub.cancel();
    }
    _debounce?.cancel();
    _running?.cancel();
    _text.dispose();
    _soundSub?.cancel();
    _indexSub?.cancel();
    super.dispose();
  }

  String _where(NoteSummary? n) {
    final names = <String>[];
    var id = n?.folderId;
    while (id != null && names.length < 6) {
      final f = _folders[id];
      if (f == null) break;
      names.insert(0, f.name);
      id = f.parentId;
    }
    return names.join(' / ');
  }

  String _placeLabel(SearchHit h) => switch (h.place) {
        SearchPlace.title => tr('Title'),
        SearchPlace.pdfName => tr('PDF name'),
        SearchPlace.document => tr('Document'),
        SearchPlace.textBox => tr('Text box, page {n}', {'n': h.page + 1}),
        SearchPlace.pdfText => tr('PDF, page {n}', {'n': h.page + 1}),
        SearchPlace.handwriting => tr('Handwriting, page {n}', {'n': h.page + 1}),
        SearchPlace.spoken => '${tr('Recording')} ${_momentOf(h)?.label ?? ''}',
      };

  Future<void> _remember() async {
    await _memory.remember(_query, _filter);
    final recent = await _memory.recent();
    if (!_gone) setState(() => _recent = recent);
  }

  /// Puts [s] in the page, as if it had been typed and set there, and runs it.
  void _apply(SavedSearch s) {
    _text.text = s.query.text;
    setState(() {
      _regex = s.query.regex;
      _case = s.query.caseSensitive;
      _word = s.query.wholeWord;
      _filter = s.filter;
      _showFilters = !s.filter.isDefault;
    });
    widget.onFilterChanged?.call(s.filter);
    widget.onChanged?.call(_query);
    _search();
  }

  Future<void> _saveCurrent() async {
    final query = _query;
    if (query.isEmpty || query.problem != null) return;
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _NameDialog(initial: query.text),
    );
    if (name == null || name.trim().isEmpty) return;
    await _memory.save(SavedSearch(name.trim(), query, _filter));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Saved as "{name}"', {'name': name.trim()}))));
  }

  Future<void> _showSaved() async {
    final picked = await showDialog<SavedSearch>(
      context: context,
      builder: (_) => _SavedSearchesDialog(memory: _memory),
    );
    if (picked != null) _apply(picked);
  }

  Future<void> _pickTags() async {
    final picked = await showDialog<Set<String>>(
      context: context,
      builder: (_) => _TagPickDialog(counts: _tagCounts, chosen: _filter.tags),
    );
    if (picked != null) _setFilter(_filter.copyWith(tags: picked));
  }

  /// How many matches there are, and in how many notes: one of either is said in the singular.
  String _foundIn(int n, int notes) {
    if (n == 1) return tr('1 match in 1 note');
    if (notes == 1) return tr('{n} matches in 1 note', {'n': n});
    return tr('{n} matches in {notes} notes', {'n': n, 'notes': notes});
  }

  String _orderLabel(SearchOrder o) => switch (o) {
        SearchOrder.relevance => tr('Best match'),
        SearchOrder.changed => tr('Recently changed'),
        SearchOrder.mostMatches => tr('Most matches'),
        SearchOrder.title => tr('Title'),
      };

  void _setFilter(SearchFilter f) {
    setState(() => _filter = f);
    widget.onFilterChanged?.call(f);
    if (!_query.isEmpty) _search();
  }

  String _placeGroupLabel(SearchPlace first) => switch (first) {
        SearchPlace.title || SearchPlace.pdfName => tr('Titles'),
        SearchPlace.document => tr('Documents'),
        SearchPlace.textBox => tr('Text boxes'),
        SearchPlace.pdfText => tr('PDF text'),
        SearchPlace.handwriting => tr('Handwriting'),
        SearchPlace.spoken => tr('Recordings'),
      };

  String _ageLabel(SearchAge a) => switch (a) {
        SearchAge.any => tr('Any time'),
        SearchAge.day => tr('Past day'),
        SearchAge.week => tr('Past week'),
        SearchAge.month => tr('Past month'),
        SearchAge.year => tr('Past year'),
      };

  /// The folders as a list in tree order, each with how deep it lies.
  List<(FolderEntry, int)> _folderTree() {
    final children = <String?, List<FolderEntry>>{};
    for (final f in _folders.values) {
      children.putIfAbsent(_folders.containsKey(f.parentId) ? f.parentId : null, () => []).add(f);
    }
    for (final l in children.values) {
      l.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    }
    final out = <(FolderEntry, int)>[];
    void walk(String? parent, int depth) {
      for (final f in children[parent] ?? const <FolderEntry>[]) {
        out.add((f, depth));
        if (depth < 12) walk(f.id, depth + 1);
      }
    }

    walk(null, 0);
    return out;
  }

  Widget _filterRow(String label, Widget child) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          SizedBox(width: 84, child: Text.verbatim(label, style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant))),
          Expanded(child: Align(alignment: AlignmentDirectional.centerStart, child: child)),
        ]),
      );

  Widget _filterPanel() {
    final f = _filter;
    final tree = _folderTree();
    return Padding(
      key: const ValueKey('search-filters'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _filterRow(
          tr('Look in'),
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (final group in searchPlaceGroups)
              FilterChip(
                key: ValueKey('search-place-${group.first.name}'),
                label: Text.verbatim(_placeGroupLabel(group.first)),
                selected: group.every(f.places.contains),
                showCheckmark: false,
                visualDensity: compactForMouse(context),
                onSelected: (on) {
                  final next = {...f.places};
                  on ? next.addAll(group) : next.removeAll(group);
                  if (next.isEmpty) return; // looking nowhere finds nothing
                  _setFilter(f.copyWith(places: next));
                },
              ),
          ]),
        ),
        _filterRow(
          tr('Type'),
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (final (k, label) in [(SearchKind.any, 'All'), (SearchKind.notes, 'Notes'), (SearchKind.pdfs, 'PDFs')])
              ChoiceChip(
                key: ValueKey('search-kind-${k.name}'),
                label: Text.verbatim(tr(label)),
                selected: f.kind == k,
                showCheckmark: false,
                visualDensity: compactForMouse(context),
                onSelected: (_) => _setFilter(f.copyWith(kind: k)),
              ),
          ]),
        ),
        _filterRow(
          tr('Changed'),
          DropdownButton<SearchAge>(
            key: const ValueKey('search-age'),
            value: f.age,
            isDense: true,
            isExpanded: true,
            items: [for (final a in SearchAge.values) DropdownMenuItem(value: a, child: Text.verbatim(_ageLabel(a), overflow: TextOverflow.ellipsis))],
            onChanged: (a) => a == null ? null : _setFilter(f.copyWith(age: a)),
          ),
        ),
        if (tree.isNotEmpty)
          _filterRow(
            tr('Folder'),
            DropdownButton<String?>(
              key: const ValueKey('search-folder'),
              value: tree.any((e) => e.$1.id == f.folderId) ? f.folderId : null,
              isDense: true,
              isExpanded: true,
              items: [
                DropdownMenuItem<String?>(value: null, child: Text.verbatim(tr('All folders'), overflow: TextOverflow.ellipsis)),
                for (final (folder, depth) in tree)
                  DropdownMenuItem<String?>(value: folder.id, child: Text.verbatim('${'    ' * depth}${folder.name}', overflow: TextOverflow.ellipsis)),
              ],
              onChanged: (id) => _setFilter(id == null ? f.copyWith(clearFolder: true) : f.copyWith(folderId: id)),
            ),
          ),
        if (widget.tags != null && (_tagCounts.isNotEmpty || f.tags.isNotEmpty))
          _filterRow(
            tr('Tags'),
            Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              for (final t in (f.tags.toList()..sort()))
                InputChip(
                  key: ValueKey('search-tag-$t'),
                  label: Text.verbatim('#$t'),
                  visualDensity: compactForMouse(context),
                  onDeleted: () => _setFilter(f.copyWith(tags: {...f.tags}..remove(t))),
                ),
              ActionChip(
                key: const ValueKey('search-tags-add'),
                avatar: const Icon(Symbols.add, size: 16),
                label: Text.verbatim(tr(f.tags.isEmpty ? 'Choose tags' : 'More')),
                visualDensity: compactForMouse(context),
                onPressed: _pickTags,
              ),
            ]),
          ),
        _filterRow(
          tr('Only'),
          Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            FilterChip(
              key: const ValueKey('search-favorites'),
              avatar: const Icon(Symbols.star_outline, size: 16),
              label: Text.verbatim(tr('Favourites')),
              selected: f.favoritesOnly,
              showCheckmark: false,
              visualDensity: compactForMouse(context),
              onSelected: (v) => _setFilter(f.copyWith(favoritesOnly: v)),
            ),
            if (!f.isDefault)
              TextButton(
                key: const ValueKey('search-filters-reset'),
                onPressed: () => _setFilter(SearchFilter()),
                child: Text.verbatim(tr('Reset filters')),
              ),
          ]),
        ),
      ]),
    );
  }

  Widget _toggle(String key, String label, String tip, bool on, ValueChanged<bool> set) => Tooltip(
        message: tr(tip),
        child: FilterChip(
          key: ValueKey(key),
          label: Text.verbatim(label),
          selected: on,
          showCheckmark: false,
          visualDensity: compactForMouse(context),
          onSelected: (v) {
            set(v);
            _changed();
          },
        ),
      );

  @override
  Widget build(BuildContext context) {
    final problem = _query.problem;
    final r = _results;
    _syncGroupedResults();
    final byNote = _cachedByNote;
    final order = _cachedOrder;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Search'),
        actions: [
          if (!_query.isEmpty && problem == null)
            IconButton(key: const ValueKey('search-save'), icon: const Icon(Symbols.bookmark_add), tooltip: tr('Save this search'), onPressed: _saveCurrent),
          IconButton(key: const ValueKey('search-saved'), icon: const Icon(Symbols.bookmarks), tooltip: tr('Saved searches'), onPressed: _showSaved),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: TextField(
            key: const ValueKey('search-field'),
            controller: _text,
            autofocus: true,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: tr(_regex ? 'A regular expression' : 'Search all notes'),
              prefixIcon: const Icon(Symbols.search),
              errorText: problem == null ? null : tr('Not a valid expression: {why}', {'why': problem}),
              suffixIcon: _text.text.isEmpty
                  ? null
                  : IconButton(
                      key: const ValueKey('search-clear'),
                      icon: const Icon(Symbols.clear),
                      tooltip: tr('Clear'),
                      onPressed: () {
                        _text.clear();
                        _changed();
                      },
                    ),
            ),
            onChanged: (_) => _changed(),
            onSubmitted: (_) {
              _search();
              _remember();
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: SizedBox(width: double.infinity, child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            if (!_meaning) ...[
              _toggle('search-case', 'Aa', 'Match the case', _case, (v) => _case = v),
              _toggle('search-word', 'ab', 'Whole words only', _word, (v) => _word = v),
              _toggle('search-regex', '.*', 'Regular expression', _regex, (v) => _regex = v),
            ],
            if (widget.knowledge != null)
              FilterChip(
                key: const ValueKey('search-meaning'),
                avatar: const Icon(Symbols.auto_awesome, size: 16),
                label: Text.verbatim(tr('By meaning')),
                tooltip: tr('Find notes by what they say about it, not by the words you typed'),
                selected: _meaning,
                showCheckmark: false,
                visualDensity: compactForMouse(context),
                onSelected: (v) {
                  setState(() {
                    _meaning = v;
                    _results = null;
                    _found = null;
                  });
                  _search();
                },
              ),
            FilterChip(
              key: const ValueKey('search-filters-toggle'),
              avatar: const Icon(Symbols.tune, size: 16),
              label: Text.verbatim(_filter.activeCount == 0 ? tr('Filters') : tr('Filters ({n})', {'n': _filter.activeCount})),
              selected: _showFilters,
              showCheckmark: false,
              visualDensity: compactForMouse(context),
              onSelected: (v) => setState(() => _showFilters = v),
            ),
            if (_busy) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
            if (_reading != null) Text.verbatim(_reading!, style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ])),
        ),
        if (widget.repository.text.indexing case final indexing? when !_meaning)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Text.verbatim(tr('Still indexing: {done} of {all} notes. Results may be missing.', {'done': indexing.done, 'all': indexing.all}),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
        Reveal(open: _showFilters, child: _filterPanel()),
        if (r != null && !(r.total == 0 && _saidReading))
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(children: [
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text.verbatim(
                    r.total == 0
                        ? tr('No matches.')
                        : (_similar ? tr('Nothing as typed. Similar words: ') : '') +
                            (r.partial ? tr('Not all the words are in one place. Notes with the most words come first. ') : '') +
                            _foundIn(r.total, r.countByNote.length) +
                            (r.cutOff ? tr(' (the first ones are shown)') : ''),
                    style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
              ),
              if (order.length > 1)
                PopupMenuButton<SearchOrder>(
                  key: const ValueKey('search-order'),
                  tooltip: tr('Order'),
                  initialValue: _order,
                  onSelected: (o) => setState(() => _order = o),
                  itemBuilder: (_) => [for (final o in SearchOrder.values) PopupMenuItem(value: o, child: Text.verbatim(_orderLabel(o)))],
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: touchMin(context), minWidth: touchMin(context)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Symbols.sort, size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
                      const SizedBox(width: 4),
                      Text.verbatim(_orderLabel(_order), style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                    ]),
                  ),
                ),
            ]),
          ),
        if (_failure != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(children: [
              Expanded(child: Semantics(liveRegion: true, child: Text.verbatim(_failure!, key: const ValueKey('search-failure'), style: TextStyle(color: Theme.of(context).colorScheme.error)))),
              TextButton(key: const ValueKey('search-retry'), onPressed: _search, child: Text.verbatim(tr('Try again'))),
            ]),
          ),
        Expanded(
          child: () {
            final hasRecent = _query.isEmpty && _recent.isNotEmpty;
            final meaningCards = _meaning ? _meaningCards() : const <Widget>[];
            final head = hasRecent ? 1 : 0;
            if (!_meaning && _failure == null && !_query.isEmpty && _query.problem == null) {
              if (_busy && (r == null || (r.total == 0 && _saidReading))) return _searchingNote();
              if (r != null && r.total == 0 && !_busy) return _noMatches();
            }
            return ListView.builder(
              padding: const EdgeInsets.only(bottom: 24),
              itemCount: head + (_meaning ? meaningCards.length : order.length),
              itemBuilder: (context, index) {
                if (hasRecent && index == 0) return _recentList();
                final i = index - head;
                if (_meaning) return meaningCards[i];
                final id = order[i];
                return _noteCard(id, byNote[id]!, r!.countByNote[id] ?? 0);
              },
            );
          }(),
        ),
      ]),
    );
  }

  /// Shown while the first answer of a search is awaited.
  Widget _searchingNote() => Center(
        key: const ValueKey('search-searching'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Semantics(
            liveRegion: true,
            child: Text.verbatim(tr('Searching...'), style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
        ),
      );

  /// Nothing was found: what to try next, each as a button where the app can do it.
  Widget _noMatches() {
    final scheme = Theme.of(context).colorScheme;
    final narrowed = !_filter.isDefault;
    return ListView(key: const ValueKey('search-empty'), padding: const EdgeInsets.fromLTRB(16, 16, 16, 24), children: [
      Semantics(liveRegion: true, child: Text.verbatim(tr('Nothing found for "{q}".', {'q': _query.text.trim()}), style: Theme.of(context).textTheme.titleSmall)),
      const SizedBox(height: 8),
      Text.verbatim(tr('Check the spelling, or try fewer or shorter words.'), style: TextStyle(color: scheme.onSurfaceVariant)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 4, children: [
        if (narrowed)
          OutlinedButton(key: const ValueKey('search-empty-all'), onPressed: () => _setFilter(SearchFilter()), child: Text.verbatim(tr('Search in all folders and places'))),
        if (widget.knowledge != null)
          OutlinedButton(
            key: const ValueKey('search-empty-meaning'),
            onPressed: () {
              setState(() {
                _meaning = true;
                _results = null;
                _found = null;
              });
              _search();
            },
            child: Text.verbatim(tr('Try by meaning')),
          ),
      ]),
    ]);
  }

  /// The first words of a passage: enough to find it again in its note.
  static String _lead(String text) => text.trim().split(RegExp(r'\s+')).take(6).join(' ');

  /// The notes found by meaning, each with the passages that fit best.
  List<Widget> _meaningCards() {
    final found = _found;
    final scheme = Theme.of(context).colorScheme;
    final knowledge = widget.knowledge!;
    if (found == null) return const [];
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: Text.verbatim(
          found.notes.isEmpty
              ? tr('Nothing about that.')
              : (knowledge.ready() ? '' : tr('Only the words count: download the sentence model in the settings to find notes by what they mean. ')) +
                  tr('{n} notes', {'n': found.notes.length}),
          key: const ValueKey('search-meaning-count'),
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
      ),
      for (final n in found.notes)
        () {
          final note = _notes[n.id];
          final passages = ([for (final p in found.passages) if (p.noteId == n.id) p]..sort((a, b) => b.score.compareTo(a.score))).take(2).toList();
          return Card(
            key: ValueKey('search-meaning-${n.id}'),
            margin: const EdgeInsets.symmetric(horizontal: 16),
            shape: ruledCardShape(context),
            color: Colors.transparent,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              ListTile(
                leading: Icon(note?.isPdf ?? false ? Symbols.picture_as_pdf : Symbols.note_alt),
                title: Text.verbatim(isUntitled(n.title) ? tr('Untitled') : n.title),
                subtitle: _where(note).isEmpty ? null : Text.verbatim(_where(note)),
                onTap: () {
                  _remember();
                  widget.onOpen(n.id, const SearchQuery(''), passages.isEmpty ? -1 : (passages.first.page ?? -1));
                },
              ),
              for (final p in passages)
                InkWell(
                  onTap: () {
                    _remember();
                    if (p.at != null && widget.onOpenMoment != null) {
                      widget.onOpenMoment!(n.id, p.audioId, p.at!);
                    } else {
                      widget.onOpen(n.id, quoteQuery(_lead(p.text)), p.page ?? -1);
                    }
                  },
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text.verbatim(p.label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: scheme.onSurfaceVariant)),
                      Text.verbatim(p.text.replaceAll(RegExp(r'\s+'), ' ').trim(), maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                    ]),
                  ),
                ),
              const SizedBox(height: 4),
            ]),
          );
        }(),
    ];
  }

  Widget _recentList() => Padding(
        key: const ValueKey('search-recent'),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text.verbatim(tr('Recent searches'), style: PaperSection.style(context))),
            TextButton(
              key: const ValueKey('search-recent-clear'),
              onPressed: () async {
                await _memory.clearRecent();
                if (!_gone) setState(() => _recent = const []);
              },
              child: Text.verbatim(tr('Clear')),
            ),
          ]),
          for (var i = 0; i < _recent.length; i++)
            ListTile(
              key: ValueKey('search-recent-$i'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Symbols.history, size: 20),
              title: Text.verbatim(_recent[i].query.text, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: _recent[i].filter.isDefault ? null : Text.verbatim(tr('With {n} filters', {'n': _recent[i].filter.activeCount})),
              onTap: () => _apply(_recent[i]),
            ),
        ]),
      );

  Widget _noteCard(String id, List<SearchHit> hits, int count) {
    final note = _notes[id];
    final where = _where(note);
    final scheme = Theme.of(context).colorScheme;
    final query = _similar ? _query.withTypos : _query; // (a note opened from similar words finds them there too)
    return Card(
      key: ValueKey('search-note-$id'),
      margin: const EdgeInsets.symmetric(horizontal: 16),
            shape: ruledCardShape(context),
            color: Colors.transparent,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        GestureDetector(
          behavior: HitTestBehavior.deferToChild,
          onLongPressStart: note == null || _noteActions == null ? null : (d) => _noteActions.showAt(context, note, d.globalPosition),
          onSecondaryTapDown: note == null || _noteActions == null ? null : (d) => _noteActions.showAt(context, note, d.globalPosition),
          child: ListTile(
          leading: Icon(note?.isPdf ?? false ? Symbols.picture_as_pdf : Symbols.note_alt),
          title: Text.verbatim(isUntitled(note?.title ?? '') ? tr('Untitled') : note!.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: where.isEmpty ? null : Text.verbatim(where, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: note == null || _noteActions == null
              ? Text.verbatim('$count')
              : Row(mainAxisSize: MainAxisSize.min, children: [Text.verbatim('$count'), _noteActions.button(note)]),
          onTap: () {
            // (the note where it was written about, when it was: the moment otherwise)
            _openHit(id, query, hits.where((h) => h.place != SearchPlace.spoken).firstOrNull ?? hits.first);
          },
        )),
        for (final h in hits.take(5))
          InkWell(
            key: ValueKey('search-hit-$id-${hits.indexOf(h)}'),
            onTap: () => _openHit(id, query, h),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.verbatim(_placeLabel(h), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: scheme.onSurfaceVariant)),
                RichText(
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  text: TextSpan(style: DefaultTextStyle.of(context,).style.copyWith(fontSize: 13), children: [
                    TextSpan(text: h.before),
                    TextSpan(text: h.match, style: TextStyle(fontWeight: FontWeight.w500, backgroundColor: scheme.primaryContainer, color: scheme.onPrimaryContainer)),
                    TextSpan(text: h.after),
                  ]),
                ),
              ]),
            ),
          ),
        if (count > 5)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text.verbatim(tr('{n} more in this note', {'n': count - 5}), style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
      ]),
    );
  }
}

/// Asks what to call a search.
class _NameDialog extends StatefulWidget {
  final String initial;
  const _NameDialog({required this.initial});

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
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: Text.verbatim(tr('Save this search')),
        content: TextField(
          key: const ValueKey('search-save-name'),
          controller: _name,
          autofocus: true,
          decoration: InputDecoration(labelText: tr('Name')),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text.verbatim(tr('Cancel'))),
          FilledButton(key: const ValueKey('search-save-ok'), onPressed: () => Navigator.pop(context, _name.text), child: Text.verbatim(tr('Save'))),
        ],
      );
}

/// The searches that were saved: tap one to use it, or take it away.
class _SavedSearchesDialog extends StatefulWidget {
  final SearchMemory memory;
  const _SavedSearchesDialog({required this.memory});

  @override
  State<_SavedSearchesDialog> createState() => _SavedSearchesDialogState();
}

class _SavedSearchesDialogState extends State<_SavedSearchesDialog> {
  List<SavedSearch>? _saved;

  /// The search that was just taken away, which the Undo button of the dialog puts back (a snackbar would be hidden by the dialog).
  SavedSearch? _forgot;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final saved = await widget.memory.saved();
    if (mounted) setState(() => _saved = saved);
  }

  @override
  Widget build(BuildContext context) {
    final saved = _saved;
    return PlatformAlertDialog(
      title: Text.verbatim(tr('Saved searches')),
      content: SizedBox(
        width: 360,
        child: saved == null
            ? const SizedBox(height: 48, child: Center(child: CircularProgressIndicator.adaptive()))
            : saved.isEmpty
                ? Text.verbatim(tr('Nothing saved yet. Search for something and tap the bookmark to keep it.'))
                : ListView.builder(
                    shrinkWrap: true,
                    itemCount: saved.length,
                    itemBuilder: (_, i) {
                      final s = saved[i];
                      return ListTile(
                        key: ValueKey('search-saved-${s.name}'),
                        title: Text.verbatim(s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text.verbatim(s.query.text, maxLines: 1, overflow: TextOverflow.ellipsis),
                        onTap: () => Navigator.pop(context, s),
                        trailing: IconButton(
                          key: ValueKey('search-forget-${s.name}'),
                          icon: const Icon(Symbols.delete_outline),
                          tooltip: tr('Delete'),
                          onPressed: () async {
                            await widget.memory.forget(s.name);
                            _forgot = s;
                            await _reload();
                          },
                        ),
                      );
                    },
                  ),
      ),
      actions: [
        if (_forgot != null)
          TextButton(
            key: const ValueKey('search-forget-undo'),
            onPressed: () async {
              final back = _forgot!;
              _forgot = null;
              await widget.memory.save(back);
              await _reload();
            },
            child: Text.verbatim(tr('Undo')),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: Text.verbatim(tr('Close')))],
    );
  }
}

/// Picks the tags to look under.
class _TagPickDialog extends StatefulWidget {
  final Map<String, int> counts;
  final Set<String> chosen;
  const _TagPickDialog({required this.counts, required this.chosen});

  @override
  State<_TagPickDialog> createState() => _TagPickDialogState();
}

class _TagPickDialogState extends State<_TagPickDialog> {
  late final Set<String> _chosen = {...widget.chosen};

  @override
  Widget build(BuildContext context) {
    final tags = {...widget.counts.keys, ..._chosen}.toList()..sort();
    return PlatformAlertDialog(
      title: Text.verbatim(tr('Tags')),
      content: SizedBox(
        width: 360,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: tags.length,
          itemBuilder: (_, i) {
            final t = tags[i];
            return CheckboxListTile.adaptive(
              key: ValueKey('search-tag-pick-$t'),
              dense: true,
              value: _chosen.contains(t),
              title: Text.verbatim('#$t'),
              secondary: Text.verbatim('${widget.counts[t] ?? 0}'),
              onChanged: (v) => setState(() => v == true ? _chosen.add(t) : _chosen.remove(t)),
            );
          },
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text.verbatim(tr('Cancel'))),
        FilledButton(key: const ValueKey('search-tags-ok'), onPressed: () => Navigator.pop(context, _chosen), child: Text.verbatim(tr('Done'))),
      ],
    );
  }
}
