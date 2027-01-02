import '../util/user_message.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../style/favourite_star.dart';
import 'folder_drop_strip.dart';
import '../widgets/bounded_image.dart';
import '../web/picked_file.dart';
import '../citations/citation_service.dart';
import '../citations/citation_style.dart';
import 'dart:async';
import 'dart:io';
import '../data/live_query.dart';
import '../data/repo_changes.dart';
import '../app/app_services.dart';
import '../features/feature.dart';
import '../l10n/language.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';
import '../l10n/text.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:notation_content/data/note_data.dart';
import 'mock_exam_screen.dart' show ExamTools;
import '../previews/note_preview.dart';
import '../data/note_file_service.dart';
import '../data/note_repository.dart';
import '../data/note_sort.dart';
import '../collab/collab_service.dart';
import '../collab/shared_notes.dart';
import 'bulk_note_actions.dart';
import 'note_actions.dart';
import '../export/bulk_export.dart';
import '../export/note_export_service.dart';
import '../export/note_publisher.dart' show NotePublisher;
import 'folder_picker.dart';
import 'share_people.dart';
import 'note_file_actions.dart';
import 'template_picker.dart';
import 'board_new.dart';
import '../templates/templates.dart';
import 'shared_badge.dart';
import 'sync_now_button.dart';
import '../devicesync/device_sync_service.dart';
import 'trash_view.dart';
import 'note_view_screen.dart';
import '../properties/note_view.dart';
import '../properties/view_repository.dart';
import 'tag_dialogs.dart';
import '../reminders/reminder_service.dart';
import '../data/tag_repository.dart';
import '../tags/tag_names.dart';
import '../style/motion.dart';
import '../style/platform_dialog.dart';
import '../style/touch_size.dart';
import '../data/card_repository.dart';
import '../review/case_briefs.dart';
import '../review/course.dart';
import '../review/study_planner.dart';
import 'course_plan_actions.dart';
import 'study_now.dart';
import 'study_session_screen.dart' show OpenNoteAt;
import '../review/mastery_service.dart';
import '../review/mock_exam.dart';
import '../sync/caldav_remote.dart' show DayEvent;
import '../nativeshare/share_model.dart';
import 'course_header.dart';

/// Folder tree on the left, the notes of the selected folder on the right.
class FolderView extends StatefulWidget {
  /// Tells the page it was brought to the front again (it was kept, out of sight): it reads what changed meanwhile.

  /// Set to true to show the favourites (taken once: the view puts it back to false).
  final ValueNotifier<bool>? showFavourites;
  final NoteRepository repository;
  final ValueChanged<String> onOpenNote;
  final NoteFileService? noteFiles;

  /// Notes from templates; null hides the buttons.
  final TemplateService? templates;

  /// Tells which notes are shared (a group symbol on them, and the "Shared with me" folder); null: none is.
  final CollabService? collab;

  /// Small pictures of the first page, drawn faintly over the banners of the notes; null: none.
  final NotePreviews? previews;

  /// The sync of the devices of the profile, for the "Sync now" button on top.
  final DeviceSyncService? sync;

  /// The tags of notes (a Tags list beside the folders, a Tags entry in a note's menu); null: no tags.
  final TagRepository? tags;

  /// "Remind me" in a note's menu; null hides it.
  final ReminderService? reminders;

  /// The courses (folders marked as one), the cards of their notes, the calendar (for their lectures) and the to-dos (for their
  /// deadlines); null: not offered.
  final CourseRepository? courses;
  final CardRepository? cards;
  final MockExamRepository? exams;

  /// What a practice exam can use besides the cards: a past paper, questions the assistant writes, the study plans.
  final ExamTools examTools;

  /// What is known of the course's notes (its recall is shown next to the grade); null: not shown.
  final MasteryService? mastery;
  final Future<List<DayEvent>> Function(DateTime from, DateTime to)? events;
  final Future<void> Function(String title, DateTime due)? onAddTask;

  /// "Ask this course" on a course: the assistant over its notes; null: not offered.
  final void Function(String folderId, String name)? onAskCourse;

  /// "Study now" in a note's menu and on a course; null: not offered. [onOpenNoteAt] opens a note at a page from the session.
  final StudyPlanner? planner;
  final OpenNoteAt? onOpenNoteAt;

  /// Exports notes as files, for the selection's Export button; null: not offered.
  final NoteExportService? exporter;

  /// Publishes a note as a web page; null: the menu does not offer it.
  final NotePublisher? publisher;

  /// A folder asked to be shown (a course opened from the calendar or the dashboard); it is set back to null when it was.
  final ValueNotifier<String?>? openFolder;

  const FolderView({super.key, this.openFolder, this.exporter, this.publisher, required this.repository, required this.onOpenNote, this.noteFiles, this.templates, this.collab, this.previews, this.sync, this.tags, this.reminders, this.showFavourites, this.courses, this.cards, this.exams, this.examTools = const ExamTools(), this.mastery, this.events, this.onAddTask, this.onAskCourse, this.planner, this.onOpenNoteAt});

  @override
  State<FolderView> createState() => _FolderViewState();
}

// pseudo folders of the tree
const _all = '__all__';
const _unfiled = '__unfiled__';
const _shared = '__shared__';
const _favorites = '__favorites__';
const _sortKey = 'notes_sort';
const _kindKey = 'notes_kind';
const _starredFirstKey = 'notes_starred_first';
const _trash = '__trash__';

/// A scope that shows the notes of a tag: this followed by the tag.
const _tagPrefix = '__tag__:';

/// What is being dragged.
sealed class _Dragged {
  final String id;
  const _Dragged(this.id);
}

class _DraggedNote extends _Dragged {
  const _DraggedNote(super.id);
}

class _DraggedFolder extends _Dragged {
  const _DraggedFolder(super.id);
}

class _FolderViewState extends State<FolderView> {
  List<FolderEntry> _foldersList = [];
  // (looked up by id and by parent, made when the list is set: a library with thousands of folders asks for these for every row and
  // every note shown, and a scan of the list each time made a screen quadratic)
  Map<String, FolderEntry> _folderById = {};
  Map<String?, List<FolderEntry>> _folderKids = {};

  List<FolderEntry> get _folders => _foldersList;

  set _folders(List<FolderEntry> list) {
    _foldersList = list;
    _folderById = {for (final f in list) f.id: f};
    _folderKids = {};
    for (final f in list) {
      (_folderKids[f.parentId] ??= []).add(f);
    }
  }
  static const int _pageSize = 100;

  List<NoteSummary> _notes = [];
  bool _hasMore = false;
  bool _loadingMore = false;
  ({int all, int favorites, int unfiled}) _counts = (all: 0, favorites: 0, unfiled: 0);
  int _sharedCount = 0;
  List<String> _courseNoteIds = const [];
  List<String> _courseStudyIds = const [];
  int _reloadGen = 0;
  String? _notesScope;

  /// Ids of the notes that appeared with the last reload.
  Set<String> _fresh = const {};
  int _trashCount = 0;
  bool _loaded = false;
  String _scope = _all;
  final Set<String> _expanded = {};

  /// The tags of the notes (note id -> tags) and the tree they make.
  Map<String, Set<String>> _noteTags = {};
  List<NoteViewDef> _savedViews = const [];
  List<TagNode> _tagTree = const [];

  /// How the notes are put in order, and whether starred ones come first (kept on this device).
  NoteSort _sort = NoteSort.changed;
  bool _starredFirst = true;
  NoteKind _kind = NoteKind.all;
  bool _sortChosen = false;

  // ---- selecting several notes
  bool _selecting = false;
  final Set<String> _selected = {};

  /// The selected notes that are shown now, in the order shown.
  List<String> get _selectedHere => [
    for (final n in _visibleNotes)
      if (_selected.contains(n.id)) n.id,
  ];

  static const double _longPressDragThreshold = 12.0;
  OverlayEntry? _longPressMenuPreview;
  NoteSummary? _longPressDragNote;
  Offset? _longPressDragOrigin;
  final ValueNotifier<bool> _longPressDragMoved = ValueNotifier<bool>(false);

  void _selectNote(String id) {
    if (_selecting && _selected.contains(id)) return;
    setState(() {
      _selecting = true;
      _selected.add(id);
    });
  }

  void _toggleSelected(String id) => setState(() {
    _selecting = true;
    if (!_selected.remove(id)) _selected.add(id);
  });

  void _endSelecting() => setState(() {
    _selecting = false;
    _selected.clear();
  });

  Future<void> _moveSelected() async {
    final ids = _selectedHere;
    if (ids.isEmpty) return;
    if (await moveNotesTo(context, _repo, ids, onUndone: () => unawaited(_reload()))) _endSelecting();
    await _reload();
  }

  Future<void> _trashSelected() async {
    final ids = _selectedHere;
    if (ids.isEmpty) return;
    if (await trashNotes(context, _repo, ids, onRestored: () => unawaited(_run(() async {})))) _endSelecting();
    await _reload();
  }

  Future<void> _exportSelected(String format) async {
    final ids = _selectedHere;
    final exporter = _bulk;
    if (ids.isEmpty || exporter == null) return;
    final done = await exportNotesTo(context, exporter, () => exporter.itemsOfNotes(ids), format);
    if (done != null && !done.cancelled) _endSelecting();
  }

  BulkExporter? get _bulk => widget.exporter == null ? null : BulkExporter(_repo, widget.exporter!, files: widget.noteFiles);

  /// Exports the notes of [f] and of the folders below it, as files in a folder of the person's choice (one subfolder for each folder here).
  Future<void> _exportFolder(FolderEntry f) async {
    final exporter = _bulk;
    if (exporter == null) return;
    final kind = await pickExportKind(context, files: widget.noteFiles != null);
    if (kind == null || !mounted) return;
    await exportNotesTo(context, exporter, () => exporter.itemsOfFolder(f.id), kind, combinedName: f.name);
  }

  Future<void> _starSelected(bool value) async {
    final ids = _selectedHere;
    if (ids.isEmpty) return;
    await favoriteNotes(context, _repo, ids, value, onUndone: () => unawaited(_reload()));
    await _reload();
  }

  NoteRepository get _repo => widget.repository;

  /// Loads again when notes, folders or tags change under the list (an agent, a sync).
  late final LiveQuery<void> _live = LiveQuery<void>(query: _reload, onResult: (_) {}, relevant: LiveQuery.ofKinds(const {RepoKind.note, RepoKind.folder, RepoKind.tag}));

  void _wantFavourites() {
    if (widget.showFavourites?.value != true) return;
    widget.showFavourites!.value = false;
    if (_scope != _favorites) {
      if (mounted && _reloadGen > 0) {
        _selectScope(_favorites);
      } else {
        _scope = _favorites;
        if (mounted) setState(() {});
      }
    }
  }

  void _wantFolder() {
    final id = widget.openFolder?.value;
    if (id == null) return;
    widget.openFolder!.value = null;
    if (mounted && _reloadGen > 0) {
      _selectScope(id);
    } else {
      _scope = id;
    }
  }

  @override
  void initState() {
    super.initState();
    widget.showFavourites?.addListener(_wantFavourites);
    _wantFavourites();
    widget.openFolder?.addListener(_wantFolder);
    _wantFolder();
    _reload().then((_) => _loadSort());
    _live.start(runNow: false);
  }

  @override
  void dispose() {
    _live.dispose();
    _removeLongPressMenuPreview();
    _longPressDragMoved.dispose();
    widget.showFavourites?.removeListener(_wantFavourites);
    widget.openFolder?.removeListener(_wantFolder);
    super.dispose();
  }

  Future<void> _loadSort() async {
    final name = await _repo.settings.get(_sortKey);
    final starred = await _repo.settings.get(_starredFirstKey);
    final kind = await _repo.settings.get(_kindKey);
    if (!mounted || _sortChosen) return; // (a choice made while this was read wins)
    final nextSort = NoteSort.values.where((s) => s.name == name).firstOrNull ?? NoteSort.changed;
    final nextStarred = starred != 'false';
    final nextKind = NoteKind.values.where((k) => k.name == kind).firstOrNull ?? NoteKind.all;
    final changed = nextSort != _sort || nextStarred != _starredFirst || nextKind != _kind;
    setState(() {
      _sort = nextSort;
      _starredFirst = nextStarred;
      _kind = nextKind;
    });
    if (changed) unawaited(_reload());
  }

  void _setSort({NoteSort? sort, bool? starredFirst, NoteKind? kind}) {
    _sortChosen = true;
    setState(() {
      _sort = sort ?? _sort;
      _starredFirst = starredFirst ?? _starredFirst;
      _kind = kind ?? _kind;
    });
    _repo.settings.set(_kindKey, _kind.name);
    _repo.settings.set(_sortKey, _sort.name);
    _repo.settings.set(_starredFirstKey, '$_starredFirst');
    unawaited(_reload());
  }

  String _sortLabel(NoteSort s) => switch (s) {
        NoteSort.changed => tr('Recently changed'),
        NoteSort.oldest => tr('Least recently changed'),
        NoteSort.titleAscending => tr('Title A to Z'),
        NoteSort.titleDescending => tr('Title Z to A'),
        NoteSort.type => tr('Notes before PDFs'),
        NoteSort.created => tr('Recently created'),
      };

  String _kindLabel(NoteKind k) => switch (k) {
        NoteKind.all => tr('All kinds'),
        NoteKind.notes => tr('Notes only'),
        NoteKind.pdfs => tr('PDFs only'),
      };

  /// The menu that picks which kind of notes are shown (all, written notes, PDFs); kept on this device like the order.
  Widget _kindMenu() => PopupMenuButton<NoteKind>(
        key: const ValueKey('folder-kind'),
        tooltip: tr('Show'),
        onSelected: (k) => _setSort(kind: k),
        itemBuilder: (_) => [
          for (final k in NoteKind.values) CheckedPopupMenuItem<NoteKind>(key: ValueKey('folder-kind-${k.name}'), value: k, checked: _kind == k, child: Text.verbatim(_kindLabel(k))),
        ],
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: fingerFriendly(context) ? 15 : 4, horizontal: 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Symbols.filter_list, size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(width: 4),
            Text.verbatim(_kindLabel(_kind), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ]),
        ),
      );

  /// The menu that sets the order of the notes.
  Widget _sortMenu() => PopupMenuButton<Object>(
        key: const ValueKey('folder-sort'),
        tooltip: tr('Sort notes'),
        onSelected: (v) => v is NoteSort ? _setSort(sort: v) : _setSort(starredFirst: !_starredFirst),
        itemBuilder: (_) => [
          for (final s in NoteSort.values)
            CheckedPopupMenuItem<Object>(key: ValueKey('folder-sort-${s.name}'), value: s, checked: _sort == s, child: Text.verbatim(_sortLabel(s))),
          const PopupMenuDivider(),
          CheckedPopupMenuItem<Object>(key: const ValueKey('folder-sort-starred'), value: 'starred', checked: _starredFirst, child: Text.verbatim(tr('Favourites first'))),
        ],
        child: Padding(
          // (a finger needs 48 dp: the row is 18 high)
          padding: EdgeInsets.symmetric(vertical: fingerFriendly(context) ? 15 : 4, horizontal: 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Symbols.sort, size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(width: 4),
            Text.verbatim(_sortLabel(_sort), style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ]),
        ),
      );

  ({String? folderId, bool unfiledOnly, bool favoritesOnly, Set<String>? onlyIds}) _scopeFilter([
    String? scope,
    Map<String, Set<String>>? noteTags,
  ]) {
    final s = scope ?? _scope;
    final tags = noteTags ?? _noteTags;
    if (s == _all) return (folderId: null, unfiledOnly: false, favoritesOnly: false, onlyIds: null);
    if (s == _unfiled) return (folderId: null, unfiledOnly: true, favoritesOnly: false, onlyIds: null);
    if (s == _favorites) return (folderId: null, unfiledOnly: false, favoritesOnly: true, onlyIds: null);
    if (s == _shared) return (folderId: null, unfiledOnly: false, favoritesOnly: false, onlyIds: _sharedWithMe);
    if (s == _trash) return (folderId: null, unfiledOnly: false, favoritesOnly: false, onlyIds: const <String>{});
    if (s.startsWith(_tagPrefix)) {
      final tag = s.substring(_tagPrefix.length);
      final ids = <String>{
        for (final e in tags.entries)
          if (e.value.any((t) => tagIsUnder(t, tag))) e.key,
      };
      return (folderId: null, unfiledOnly: false, favoritesOnly: false, onlyIds: ids);
    }
    return (folderId: s, unfiledOnly: false, favoritesOnly: false, onlyIds: null);
  }

  void _selectScope(String scope) {
    if (_scope == scope) return;
    setState(() {
      _scope = scope;
      _notes = [];
      _notesScope = null;
      _hasMore = false;
      _loadingMore = false;
      _fresh = const {};
      _courseNoteIds = const [];
      _courseStudyIds = const [];
    });
    unawaited(_reload());
  }

  Future<void> _reload() async {
    final gen = ++_reloadGen;
    final initialScope = _scope;
    final initialIsTag = initialScope.startsWith(_tagPrefix);
    final initialPrefetchFilter = (!initialIsTag && initialScope != _trash) ? _scopeFilter(initialScope) : null;

    final foldersF = _repo.listFolders();
    final countsF = _repo.noteScopeCounts();
    final trashedF = _repo.listTrash();
    final noteTagsF = widget.tags?.all() ?? Future<Map<String, Set<String>>>.value(const <String, Set<String>>{});
    final sharedIds = _sharedWithMe;
    final sharedCountF = sharedIds.isEmpty
        ? Future<int>.value(0)
        : _repo.listNotesPage(onlyIds: sharedIds, limit: sharedIds.length).then((l) => l.length);
    final prefetchPageF = initialPrefetchFilter == null
        ? Future<List<NoteSummary>?>.value(null)
        : _repo.listNotesPage(
            folderId: initialPrefetchFilter.folderId,
            unfiledOnly: initialPrefetchFilter.unfiledOnly,
            favoritesOnly: initialPrefetchFilter.favoritesOnly,
            kind: _kind,
            onlyIds: initialPrefetchFilter.onlyIds,
            sort: _sort,
            starredFirst: _starredFirst,
            limit: _pageSize,
            offset: 0,
          ).then<List<NoteSummary>?>((p) => p);

    final results = await Future.wait<Object?>([foldersF, countsF, trashedF, noteTagsF, sharedCountF, prefetchPageF]);
    if (!mounted || gen != _reloadGen) return;

    final folders = results[0]! as List<FolderEntry>;
    final counts = results[1]! as ({int all, int favorites, int unfiled});
    final trashed = (results[2]! as List).length;
    final noteTags = results[3]! as Map<String, Set<String>>;
    final sharedCount = results[4]! as int;
    final prefetchedPage = results[5] as List<NoteSummary>?;

    var scope = initialScope;
    final isTag = scope.startsWith(_tagPrefix);
    if (!isTag &&
        scope != _all &&
        scope != _unfiled &&
        scope != _shared &&
        scope != _favorites &&
        scope != _trash &&
        !folders.any((f) => f.id == scope)) {
      scope = _all;
    }
    if (isTag && !noteTags.values.any((t) => t.any((x) => tagIsUnder(x, scope.substring(_tagPrefix.length))))) {
      scope = _all;
    }

    final List<NoteSummary> page;
    if (scope == _trash) {
      page = const <NoteSummary>[];
    } else if (scope == initialScope && prefetchedPage != null) {
      page = prefetchedPage;
    } else {
      final filter = _scopeFilter(scope, noteTags);
      page = await _repo.listNotesPage(
        folderId: filter.folderId,
        unfiledOnly: filter.unfiledOnly,
        favoritesOnly: filter.favoritesOnly,
        kind: _kind,
        onlyIds: filter.onlyIds,
        sort: _sort,
        starredFirst: _starredFirst,
        limit: _pageSize,
        offset: 0,
      );
      if (!mounted || gen != _reloadGen) return;
    }

    final inRealFolder = !scope.startsWith(_tagPrefix) &&
        scope != _all &&
        scope != _unfiled &&
        scope != _shared &&
        scope != _favorites &&
        scope != _trash;
    List<String> courseNoteIds = const [];
    List<String> courseStudyIds = const [];
    if (inRealFolder && widget.courses != null) {
      final kids = <String?, List<FolderEntry>>{};
      for (final f in folders) {
        (kids[f.parentId] ??= []).add(f);
      }
      final subtree = <String>{scope};
      final todo = <String>[scope];
      while (todo.isNotEmpty) {
        for (final c in kids[todo.removeLast()] ?? const <FolderEntry>[]) {
          if (subtree.add(c.id)) todo.add(c.id);
        }
      }
      courseNoteIds = await _repo.noteIdsInFolders(subtree);
      courseStudyIds = await _repo.noteIdsInFolders(subtree, excludeLocked: true);
      if (!mounted || gen != _reloadGen) return;
    }

    setState(() {
      _noteTags = noteTags;
      _tagTree = buildTagTree(noteTags);
      // notes that were not there at the last load come in with a fade (not the first load or a scope switch)
      if (_loaded && _notesScope == scope) {
        final had = {for (final n in _notes) n.id};
        _fresh = {for (final n in page) if (!had.contains(n.id)) n.id};
      } else {
        _fresh = const {};
      }
      _folders = folders;
      _notes = page;
      _notesScope = scope;
      _hasMore = page.length == _pageSize;
      _loadingMore = false;
      _counts = counts;
      _sharedCount = sharedCount;
      _trashCount = trashed;
      _courseNoteIds = courseNoteIds;
      _courseStudyIds = courseStudyIds;
      _loaded = true;
      _scope = scope;
    });
    // (the saved views come after the first picture: they are not what the page waits for; awaited, so that what is read next (the sort)
    // does not wait on the database behind it)
    try {
      final views = await ViewRepository(_repo.settings).all();
      if (mounted && gen == _reloadGen) setState(() => _savedViews = views);
    } catch (e) {
      debugPrint('Could not load saved views: $e');
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    final gen = _reloadGen;
    setState(() => _loadingMore = true);
    try {
      final filter = _scopeFilter();
      final next = await _repo.listNotesPage(
        folderId: filter.folderId,
        unfiledOnly: filter.unfiledOnly,
        favoritesOnly: filter.favoritesOnly,
        kind: _kind,
        onlyIds: filter.onlyIds,
        sort: _sort,
        starredFirst: _starredFirst,
        limit: _pageSize,
        offset: _notes.length,
      );
      if (!mounted || gen != _reloadGen) return;
      final seen = {for (final n in _notes) n.id};
      final added = [for (final n in next) if (seen.add(n.id)) n];
      setState(() {
        _notes = [..._notes, ...added];
        _hasMore = next.length == _pageSize;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted && gen == _reloadGen) {
        setState(() => _loadingMore = false);
      }
    }
  }

  /// Runs a change, reloads and reports failures instead of failing silently.
  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context,).showSnackBar(SnackBar(content: Text.verbatim(userMessage(e))));
    }
    await _reload();
  }

  // ---- derived data --------------------------------------------------------

  List<FolderEntry> _childrenOf(String? parentId) => _folderKids[parentId] ?? const [];

  FolderEntry? _folder(String id) => _folderById[id];

  bool get _isTagScope => _scope.startsWith(_tagPrefix);

  bool get _inRealFolder => !_isTagScope && _scope != _all && _scope != _unfiled && _scope != _shared && _scope != _favorites && _scope != _trash;

  /// The tag of the tag scope shown, if one is.
  String? get _shownTag => _isTagScope ? _scope.substring(_tagPrefix.length) : null;

  Set<String> get _sharedWithMe => widget.collab?.shared.withMe ?? const {};

  String _path(String? folderId) {
    final names = <String>[];
    // (the count keeps a folder that is its own ancestor, which a damaged library may hold, from looping for ever)
    var steps = 0;
    for (var f = folderId == null ? null : _folder(folderId); f != null && steps <= _folders.length; f = f.parentId == null ? null : _folder(f.parentId!)) {
      names.insert(0, f.name);
      steps++;
    }
    return names.join(' / ');
  }

  Set<String> _subtreeOf(String id) {
    final ids = {id};
    final todo = [id];
    while (todo.isNotEmpty) {
      for (final c in _childrenOf(todo.removeLast())) {
        if (ids.add(c.id)) todo.add(c.id);
      }
    }
    return ids;
  }

  /// The notes of the place shown, in the order chosen.
  List<NoteSummary> get _visibleNotes => _notes;

  // ---- drag and drop ---------------------------------------------------------

  /// Whether [item] may be dropped into [target] (null = no folder / top
  /// level): not where it already is, and no folder into its own subtree.
  bool _canDrop(_Dragged item, String? target) {
    switch (item) {
      case _DraggedNote():
        final note = _notes.where((n) => n.id == item.id).firstOrNull;
        return note != null && (note.folderId != target || _draggedTogether(item).length > 1);
      case _DraggedFolder():
        final folder = _folder(item.id);
        return folder != null && folder.parentId != target && (target == null || !_subtreeOf(item.id).contains(target));
    }
  }

  /// A selected note that is dragged takes the other selected notes along.
  List<String> _draggedTogether(_DraggedNote item) {
    final here = _selectedHere;
    return here.length > 1 && here.contains(item.id) ? here : [item.id];
  }

  Future<void> _drop(_Dragged item, String? target) async {
    if (target != null) _expanded.add(target);
    await _run(() async {
      switch (item) {
        case _DraggedNote():
          final together = _draggedTogether(item);
          final single = _notes.where((n) => n.id == item.id).firstOrNull;
          if (_narrow && together.length == 1 && single != null) {
            // (a phone: the move says where the note went, with an Undo)
            final name = target == null ? tr('No folder') : (_folder(target)?.name ?? '');
            await moveNoteWithUndo(context, _repo, noteId: single.id, from: single.folderId, to: target, title: single.shownTitle, toName: name);
          } else {
            for (final id in together) {
              await _repo.moveNote(id, target);
            }
          }
          _selecting = false;
          _selected.clear();
        case _DraggedFolder():
          await _repo.moveFolder(item.id, target);
      }
    });
  }

  /// Highlights [child] while something droppable hovers over it.
  Widget _dropTarget(String? folderId, Widget child, {BorderRadius? radius}) {
    return DragTarget<_Dragged>(
      onWillAcceptWithDetails: (d) => _canDrop(d.data, folderId),
      onAcceptWithDetails: (d) => _drop(d.data, folderId),
      builder: (context, candidates, _) => DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius ?? BorderRadius.circular(10),
          color: candidates.isEmpty ? null : Theme.of(context).colorScheme.primaryContainer,
        ),
        child: child,
      ),
    );
  }

  void _showLongPressMenuPreview(NoteSummary n, Offset position) {
    _removeLongPressMenuPreview();
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    final items = _noteActions.items(n, narrow: MediaQuery.sizeOf(context).width < 600);
    final padding = MediaQuery.paddingOf(context);
    final textDirection = Directionality.of(context);
    final entry = OverlayEntry(
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final popupTheme = PopupMenuTheme.of(ctx);
        return IgnorePointer(
          child: ExcludeSemantics(
            child: CustomSingleChildLayout(
              delegate: _MenuPreviewLayout(position, padding, textDirection),
              child: Material(
                type: MaterialType.card,
                color: popupTheme.color ?? (theme.useMaterial3 ? theme.colorScheme.surfaceContainer : theme.cardColor),
                surfaceTintColor: popupTheme.surfaceTintColor ?? Colors.transparent,
                shape: popupTheme.shape ?? RoundedRectangleBorder(borderRadius: BorderRadius.circular(4), side: BorderSide(color: theme.colorScheme.outlineVariant)),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 112.0, maxWidth: 280.0),
                  child: IntrinsicWidth(
                    stepWidth: 56.0,
                    child: SingleChildScrollView(
                      padding: popupTheme.menuPadding ?? const EdgeInsets.symmetric(vertical: 8),
                      child: ListBody(children: items),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    _longPressMenuPreview = entry;
    overlay.insert(entry);
  }

  void _removeLongPressMenuPreview() {
    _longPressMenuPreview?.remove();
    _longPressMenuPreview?.dispose();
    _longPressMenuPreview = null;
  }

  void _onNoteLongPressStart(NoteSummary n, Offset position) {
    _longPressDragNote = n;
    _longPressDragOrigin = position;
    _longPressDragMoved.value = false;
    _selectNote(n.id);
    _showLongPressMenuPreview(n, position);
  }

  void _onNoteLongPressDragUpdate(DragUpdateDetails details) {
    if (_longPressDragMoved.value) return;
    final origin = _longPressDragOrigin;
    if (origin != null && (details.globalPosition - origin).distance > _longPressDragThreshold) {
      _longPressDragMoved.value = true;
      _removeLongPressMenuPreview();
    }
  }

  void _onNoteLongPressDragEnd(DraggableDetails details) {
    final note = _longPressDragNote;
    final origin = _longPressDragOrigin;
    final moved = _longPressDragMoved.value;
    _longPressDragNote = null;
    _longPressDragOrigin = null;
    _longPressDragMoved.value = false;
    _removeLongPressMenuPreview();
    if (!moved && !details.wasAccepted && note != null && origin != null && mounted) {
      unawaited(_noteActions.showAt(context, note, origin, popUpAnimationStyle: AnimationStyle.noAnimation, shadowColor: Colors.transparent)); // (flat, as the preview it replaces)
    }
  }

  Widget _dragFeedback(BuildContext context, _Dragged data, String label, IconData icon) =>
      _narrow && data is _DraggedNote
          ? DraggedNoteChip(label: label, icon: icon)
          : Material(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
              color: Theme.of(context).colorScheme.surface,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 240),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 18),
                      const SizedBox(width: 8),
                      Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
                    ],
                  ),
                ),
              ),
            );

  Widget _draggable(_Dragged data, String label, IconData icon, Widget child, {NoteSummary? note}) {
    final feedback = _dragFeedback(context, data, label, icon);
    final ghost = Opacity(opacity: 0.35, child: child);
    final Widget touchChild;
    if (note != null) {
      touchChild = _TouchLongPressDraggable<_Dragged>(
        data: data,
        hapticFeedbackOnStart: true,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        onLongPressStart: (pos) => _onNoteLongPressStart(note, pos),
        onDragUpdate: _onNoteLongPressDragUpdate,
        onDragEnd: _onNoteLongPressDragEnd,
        feedback: ValueListenableBuilder<bool>(
          valueListenable: _longPressDragMoved,
          builder: (ctx, moved, _) {
            if (!moved || !mounted) return const SizedBox.shrink();
            final together = _draggedTogether(_DraggedNote(note.id)).length;
            final dynamicLabel = together > 1 ? trCount(together, '1 note', '{n} notes') : note.shownTitle;
            return _dragFeedback(ctx, data, dynamicLabel, icon);
          },
        ),
        childWhenDragging: ValueListenableBuilder<bool>(
          valueListenable: _longPressDragMoved,
          builder: (_, moved, c) => Opacity(opacity: moved ? 0.35 : 1.0, child: c),
          child: child,
        ),
        child: child,
      );
    } else {
      touchChild = _TouchLongPressDraggable<_Dragged>(
        data: data,
        hapticFeedbackOnStart: true,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: feedback,
        childWhenDragging: ghost,
        child: child,
      );
    }
    // Touch/stylus/trackpad drags wait for a long press so swiping still scrolls the list;
    // mouse drags start immediately.
    return _MouseDraggable<_Dragged>(
      data: data,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: feedback,
      childWhenDragging: ghost,
      child: touchChild,
    );
  }

  // ---- dialogs -------------------------------------------------------------

  Future<String?> _askName(String title, {String initial = '', String verb = 'Create'}) =>
      showDialog<String>(
        context: context,
        builder: (_) => _FolderNameDialog(title: title, initial: initial, verb: verb),
      ).then((name) => name == null || name.isEmpty ? null : name);

  /// Picks a folder (see [pickFolder]).
  Future<(String?,)?> _pickFolder(String title, {Set<String> exclude = const {}, String? current}) =>
      pickFolder(context, folders: _folders, title: title, exclude: exclude, current: current);

  Future<bool> _confirm(String title, String message) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    return ok == true;
  }

  // ---- actions -------------------------------------------------------------

  /// Makes a note of a note file, in folder [folderId], and refreshes the list.
  Future<void> _openNoteFile(String folderId) async {
    await openNoteFile(context, widget.noteFiles!, folderId: folderId);
    if (mounted) _reload();
  }

  Future<void> _newFolder({String? parentId}) async {
    final name = await _askName(parentId == null ? tr('New folder') : tr('New subfolder in "{name}"', {'name': _folder(parentId)?.name}));
    if (name == null) return;
    await _run(() async {
      final id = await _repo.createFolder(name, parentId: parentId);
      if (parentId != null) _expanded.add(parentId);
      _scope = id;
    });
  }

  /// Asks in which style the notes of the folder cite their sources (those that have no style of their own).
  Future<void> _chooseCitationStyle(CitationService citations, FolderEntry f) async {
    final own = citations.ownStyleOfFolder(f.id);
    const none = '';
    final chosen = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text.verbatim(tr('Citation style of "{name}"', {'name': f.name})),
        children: [
          RadioGroup<String>(
            groupValue: own?.id ?? none,
            onChanged: (v) => Navigator.pop(context, v ?? none),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              RadioListTile<String>.adaptive(
                key: const ValueKey('folder-style-none'),
                value: none,
                title: Text.verbatim(tr('As the folder around it, or as every note ({name})', {'name': citations.style.name})),
              ),
              for (final s in citationStyles) RadioListTile<String>.adaptive(key: ValueKey('folder-style-${s.id}'), value: s.id, title: Text.verbatim(s.name)),
            ]),
          ),
        ],
      ),
    );
    if (chosen == null) return;
    await citations.setFolderStyle(f.id, chosen.isEmpty ? null : citationStyleById(chosen));
  }

  /// Makes the folder a course (and asks its details), or shows the details of the course it is.
  /// A note with the rule and holding of the case briefs in [f], under their topics.
  Future<void> _briefOutline(FolderEntry f) async {
    final messenger = ScaffoldMessenger.of(context);
    final id = await buildBriefOutline(_repo, f.id);
    if (!mounted) return;
    if (id == null) {
      messenger.showSnackBar(const SnackBar(content: Text('There is no case brief in this folder.')));
    } else {
      widget.onOpenNote(id);
    }
  }

  Future<void> _course(FolderEntry f) async {
    final courses = widget.courses!;
    final course = courses.of(f.id) ?? Course(folderId: f.id);
    _selectScope(f.id);
    await showCourseDialog(context, courses, course, onAddTask: widget.onAddTask);
  }

  Future<void> _renameFolder(FolderEntry f) async {
    final name = await _askName('Rename folder', initial: f.name, verb: 'Rename');
    if (name != null) await _run(() => _repo.renameFolder(f.id, name));
  }

  Future<void> _moveFolder(FolderEntry f) async {
    final target = await _pickFolder(tr('Move "{name}" to', {'name': f.name}), exclude: _subtreeOf(f.id), current: f.parentId);
    if (target != null) await _run(() => _repo.moveFolder(f.id, target.$1));
  }

  /// Lets the user pick an image for [f]. A copy is kept in the app's storage,
  /// so the banner survives the original being moved or deleted.
  Future<void> _pickThemeImage(FolderEntry f) async {
    final picked = await pickedPath(await FilePicker.pickFile(type: FileType.image));
    if (picked == null) return;
    await _run(() async {
      final dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'folder_images'));
      await dir.create(recursive: true);
      // a new name each time, so that the image widget does not show a cached old one
      final copy = p.join(dir.path, '${f.id}-${DateTime.now().millisecondsSinceEpoch}${p.extension(picked)}');
      await File(picked).copy(copy);
      await _repo.setFolderThemeImage(f.id, copy);
      _deleteImageFile(f.themeImage);
    });
  }

  Future<void> _removeThemeImage(FolderEntry f) => _run(() async {
    await _repo.setFolderThemeImage(f.id, null);
    _deleteImageFile(f.themeImage);
  });

  void _deleteImageFile(String? path) {
    if (path == null) return;
    File(path,).delete().catchError((Object _) => File(path)); // already gone is fine
  }

  Future<void> _deleteFolder(FolderEntry f) async {
    final subfolders = _subtreeOf(f.id).length - 1;
    final ok = await _confirm(
      tr('Delete folder?'),
      tr(
        subfolders > 0
            ? '"{name}" and its {n} subfolders will be deleted. The notes inside are kept, without a folder.'
            : '"{name}" will be deleted. The notes inside are kept, without a folder.',
        {'name': f.name, 'n': subfolders},
      ),
    );
    if (!ok) return;
    final images = [for (final id in _subtreeOf(f.id)) _folder(id)?.themeImage];
    await _run(() => _repo.deleteFolder(f.id));
    images.forEach(_deleteImageFile);
  }

  Future<void> _fromTemplate() async {
    final id = await newNoteFromTemplate(context, widget.templates!, folderId: _inRealFolder ? _scope : null);
    if (id != null) widget.onOpenNote(id);
  }

  Future<void> _newBoard() async {
    final id = await createBoard(_repo, folderId: _inRealFolder ? _scope : null);
    widget.onOpenNote(id);
  }

  Future<void> _newNote() async {
    final id = await _repo.createNote(folderId: _inRealFolder ? _scope : null);
    widget.onOpenNote(id);
  }

  /// Studies [noteIds] step by step without a plan; of a [course] only its own notes can be added.
  void _studyNow({required List<String> noteIds, bool course = false}) {
    final ids = noteIds.toSet();
    openStudyNow(context, planner: widget.planner!, repository: _repo, cards: widget.cards, onOpenNoteAt: widget.onOpenNoteAt, noteIds: noteIds, inScope: course ? ids.contains : null);
  }

  /// The menu of a note: the one every list of notes has (see [NoteActions]).
  late final NoteActions _noteActions = NoteActions(
    repository: _repo,
    onOpenNote: widget.onOpenNote,
    onChanged: () => unawaited(_reload()),
    onSelect: _selectNote,
    tags: widget.tags,
    reminders: widget.reminders,
    templates: widget.templates,
    noteFiles: widget.noteFiles,
    publisher: widget.publisher,
    planner: widget.planner,
    cards: widget.cards,
    onOpenNoteAt: widget.onOpenNoteAt,
    coach: () => AppScope.maybeOf(context)?.features?.on(Feature.coach) ?? false,
    folders: () => _folders,
  );

  // ---- UI ------------------------------------------------------------------

  /// What the course header says when the folder is shared with people through a cloud service; null: it is not.
  String? _sharedCourseLabel(String? folderId) {
    for (final s in widget.collab?.nativeShares?.shares ?? const <NativeShare>[]) {
      if (s.kind == ShareKind.folder && s.state == ShareState.active && s.rootId == folderId) return sharedCourseLabel(given: s.outgoing, owner: s.owner);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final collab = widget.collab;
    if (collab == null) return widget.courses == null ? _page(context) : ListenableBuilder(listenable: widget.courses!, builder: (context, _) => _page(context));
    // the group symbols and the "Shared with me" folder follow what is shared
    return ListenableBuilder(listenable: Listenable.merge([collab, collab.shared, ?collab.nativeShares, ?widget.courses]), builder: (context, _) => _page(context));
  }

  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// On a phone the folder tree does not fit beside the notes: it slides in from the left instead.
  bool get _narrow => MediaQuery.sizeOf(context).width < 700;

  void _closeDrawer() {
    if (_scaffoldKey.currentState?.isDrawerOpen ?? false) Navigator.of(context).pop();
  }

  Widget _page(BuildContext context) {
    if (!_loaded) return const Center(child: CircularProgressIndicator.adaptive());
    final selectedHere = _selectedHere;
    final narrow = _narrow;
    final more = <({String key, IconData icon, String label, VoidCallback onTap})>[
      (key: 'select-notes', icon: Symbols.checklist_rtl, label: tr('Select notes'), onTap: () => setState(() => _selecting = true)),
      (key: 'new-board', icon: Symbols.dashboard, label: tr('New board'), onTap: _newBoard),
      if (widget.templates != null) (key: 'new-from-template', icon: Symbols.dashboard_customize, label: tr('New note from a template'), onTap: _fromTemplate),
    ];
    return Appear(rise: 0, child: PopScope(
      canPop: !(narrow && _inRealFolder && !_selecting),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _goUp();
      },
      child: Scaffold(
      key: _scaffoldKey,
      drawer: narrow ? Drawer(child: SafeArea(child: _buildTree())) : null,
      appBar: _selecting
          ? SelectionBar(
              count: selectedHere.length,
              total: _visibleNotes.length,
              onClose: _endSelecting,
              onSelectAll: () => setState(() => _selected.addAll(_visibleNotes.map((n) => n.id))),
              onMove: _moveSelected,
              onDelete: _trashSelected,
              onFavorite: _starSelected,
              onExport: widget.exporter == null ? null : _exportSelected,
              exportFiles: widget.noteFiles != null,
              allFavorite: selectedHere.isNotEmpty && _visibleNotes.where((n) => _selected.contains(n.id)).every((n) => n.favorite),
            )
          : AppBar(
              // (narrow: the shell puts its menu button over this corner, so the bar must not add the button of the drawer of the folders there
              // too; the title starts after that corner, and what is used less is in the menu, or no room is left for the title)
              automaticallyImplyLeading: false,
              leading: narrow ? const SizedBox.shrink() : null,
              leadingWidth: narrow ? AppBarTheme.of(context).titleSpacing ?? NavigationToolbar.kMiddleSpacing : null,
              titleSpacing: narrow ? 0 : null,
              title: const Text('Folders'),
              actions: [
                if (narrow) IconButton(icon: const Icon(Symbols.account_tree), tooltip: tr('Folders'), onPressed: () => _scaffoldKey.currentState?.openDrawer()),
                if (widget.sync != null) SyncNowButton(sync: widget.sync!, shares: widget.collab?.nativeShares),
                if (!narrow)
                  for (final a in more) IconButton(key: ValueKey(a.key), tooltip: a.label, icon: Icon(a.icon), onPressed: a.onTap),
                IconButton(
                  icon: const Icon(Symbols.create_new_folder),
                  tooltip: tr(_inRealFolder ? 'New subfolder' : 'New folder'),
                  onPressed: () => _newFolder(parentId: _inRealFolder ? _scope : null),
                ),
                if (narrow)
                  PopupMenuButton<String>(
                    key: const ValueKey('folders-more'),
                    tooltip: tr('More'),
                    onSelected: (key) => more.firstWhere((a) => a.key == key).onTap(),
                    itemBuilder: (_) => [
                      for (final a in more) PopupMenuItem(key: ValueKey('menu-${a.key}'), value: a.key, child: ListTile(leading: Icon(a.icon), title: Text.verbatim(a.label), contentPadding: EdgeInsets.zero)),
                    ],
                  ),
                const SizedBox(width: 8),
              ],
            ),
      body: narrow
          ? Column(children: [if (_scope != _trash) _phoneStrip(), Expanded(child: _buildContent())])
          : Row(
              children: [
                SizedBox(width: 280, child: _buildTree()),
                const VerticalDivider(width: 1, thickness: 1),
                Expanded(child: _buildContent()),
              ],
            ),
      floatingActionButton: _scope == _trash
          ? null
          : FloatingActionButton.extended(
              onPressed: _newNote,
              icon: const Icon(Symbols.add),
              label: Text(_inRealFolder ? 'New note here' : 'New note'),
            ),
    ),
    ));
  }

  Widget _buildTree() {
    final rows = <Widget>[
      _pseudoRow(_all, 'All notes', Symbols.notes_rounded, _counts.all),
      _pseudoRow(_favorites, 'Favourites', Symbols.star_outline_rounded, _counts.favorites),
      _pseudoRow(_unfiled, 'No folder', Symbols.inbox, _counts.unfiled),
      if (widget.collab != null)
        _pseudoRow(_shared, 'Shared with me', Symbols.folder_shared, _sharedCount,
            waiting: widget.collab?.nativeShares?.pending.length ?? 0),
      _pseudoRow(_trash, 'Trash', Symbols.delete_outline, _trashCount),
      const Divider(height: 16),
    ];
    void add(String? parent, int depth) {
      for (final f in _childrenOf(parent)) {
        rows.add(_folderRow(f, depth));
        if (_expanded.contains(f.id)) add(f.id, depth + 1);
      }
    }

    add(null, 0);
    rows.addAll(_viewRows());
    if (widget.tags != null) rows.addAll(_tagRows());
    if (_folders.isEmpty) {
      rows.add(
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text('No folders yet. Use the button at the top to create one.', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
      itemCount: rows.length,
      itemBuilder: (_, i) => rows[i],
    );
  }

  /// A saved view opens as a screen of its own.
  Future<void> _openView(NoteViewDef v) async {
    _closeDrawer();
    await openNoteView(context, _repo, v, onOpenNote: widget.onOpenNote, tags: widget.tags);
    if (mounted) await _reload();
  }

  /// "New view of this folder": a table of the folder's notes, saved, and opened.
  Future<void> _newViewOf(FolderEntry f) async {
    final v = ViewRepository.blank(f.name, folderId: f.id);
    await ViewRepository(_repo.settings).save(v);
    await _openView(v);
  }

  /// The Views part of the tree: the saved views of notes, under the folders.
  List<Widget> _viewRows() {
    if (_savedViews.isEmpty) return const [];
    final scheme = Theme.of(context).colorScheme;
    return [
      const Divider(height: 16),
      Padding(padding: const EdgeInsetsDirectional.only(start: 16, top: 4, bottom: 4), child: Text('Views', style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant))),
      for (final v in _savedViews)
        ListTile(
          key: ValueKey('view-row-${v.id}'),
          dense: true,
          contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 8),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          leading: Icon(v.kind == ViewKind.kanban ? Symbols.view_kanban : Symbols.table, size: 18),
          title: Text.verbatim(v.name, overflow: TextOverflow.ellipsis),
          onTap: () => _openView(v),
        ),
    ];
  }

  /// The Tags part of the tree: a heading with the manage button, then the tags nested as deep as they go (a tag with tags under it
  /// opens and closes like a folder).
  List<Widget> _tagRows() {
    final scheme = Theme.of(context).colorScheme;
    final rows = <Widget>[
      const Divider(height: 16),
      Padding(
        padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
        child: Row(children: [
          Expanded(child: Text('Tags', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant, letterSpacing: 0.5))),
          IconButton(
            key: const ValueKey('manage-tags'),
            tooltip: tr('Manage tags'),
            visualDensity: VisualDensity.compact,
            icon: const Icon(Symbols.sell, size: 18),
            onPressed: () => manageTags(context, widget.tags!, onChanged: _reload).then((_) => _reload()),
          ),
        ]),
      ),
    ];
    void add(List<TagNode> nodes) {
      for (final n in nodes) {
        final open = _expanded.contains('$_tagPrefix${n.tag}');
        rows.add(ListTile(
          key: ValueKey('tag-row-${n.tag}'),
          dense: true,
          contentPadding: EdgeInsetsDirectional.only(start: 16.0 + 16 * n.depth, end: 8),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          selected: _scope == '$_tagPrefix${n.tag}',
          leading: n.children.isEmpty
              ? const Icon(Symbols.tag, size: 18)
              : InkWell(
                  key: ValueKey('tag-toggle-${n.tag}'),
                  onTap: () => setState(() => open ? _expanded.remove('$_tagPrefix${n.tag}') : _expanded.add('$_tagPrefix${n.tag}')),
                  child: Tooltip(message: tr(open ? 'Collapse' : 'Expand'), child: Icon(open ? Symbols.expand_more : Symbols.chevron_right, size: 18)),
                ),
          title: Text.verbatim(tagLeaf(n.tag), overflow: TextOverflow.ellipsis),
          trailing: Text('${n.notes}', style: const TextStyle(fontSize: 12)),
          onTap: () {
            _selectScope('$_tagPrefix${n.tag}');
            _closeDrawer();
          },
        ));
        if (open) add(n.children);
      }
    }

    add(_tagTree);
    if (_tagTree.isEmpty) {
      rows.add(Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Text('Give a note a tag from its menu to find it here.', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
      ));
    }
    return rows;
  }

  Widget _pseudoRow(String scope, String label, IconData icon, int count, {int waiting = 0}) {
    final row = ListTile(
      dense: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      selected: _scope == scope,
      leading: Icon(icon, size: 20),
      title: Text(label),
      trailing: waiting > 0
          ? Badge(key: const ValueKey('invitations-badge'), label: Text('$waiting'), child: Text('$count', style: const TextStyle(fontSize: 12)))
          : Text('$count', style: const TextStyle(fontSize: 12)),
      onTap: () {
        _selectScope(scope);
        _closeDrawer();
      },
    );
    // dropping on "No folder" takes a note out of its folder / a folder to the top
    return scope == _unfiled ? _dropTarget(null, row) : row;
  }

  Widget _folderRow(FolderEntry f, int depth) {
    final hasChildren = _childrenOf(f.id).isNotEmpty;
    final expanded = _expanded.contains(f.id);
    final row = ListTile(
      dense: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      selected: _scope == f.id,
      contentPadding: EdgeInsetsDirectional.only(start: 4.0 + depth * 18, end: 0),
      leading: SizedBox(
        width: 48,
        child: Row(
          children: [
            hasChildren
                ? InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => setState(() => expanded ? _expanded.remove(f.id) : _expanded.add(f.id)),
                    child: Tooltip(message: tr(expanded ? 'Collapse' : 'Expand'), child: Icon(expanded ? Symbols.expand_more : Symbols.chevron_right, size: 22)),
                  )
                : const SizedBox(width: 22),
            Icon(expanded ? Symbols.folder_open : Symbols.folder, size: 20),
          ],
        ),
      ),
      title: Row(children: [
        Flexible(child: Text.verbatim(f.name, overflow: TextOverflow.ellipsis)),
        // shared with people at the cloud service (the folder itself, or one below a shared one)
        if (widget.collab?.shared.folderKind(f.id).isShared ?? false)
          Padding(padding: const EdgeInsetsDirectional.only(start: 6), child: SharedBadge(key: ValueKey('shared-badge-folder-${f.id}'), kind: widget.collab!.shared.folderKind(f.id), size: 14)),
      ]),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text.verbatim('${f.noteCount}', style: const TextStyle(fontSize: 12)),
          PopupMenuButton<VoidCallback>(
            tooltip: tr('Folder actions'),
            icon: const Icon(Symbols.more_vert, size: 18),
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              PopupMenuItem(
                value: () => _newFolder(parentId: f.id),
                child: const Text('New subfolder'),
              ),
              if (widget.noteFiles != null) PopupMenuItem(value: () => _openNoteFile(f.id), child: const Text('Open a note file here...')),
              if (widget.exporter != null) PopupMenuItem(key: ValueKey('export-folder-${f.id}'), value: () => _exportFolder(f), child: const Text('Export folder...')),
              if (widget.collab?.nativeShares != null)
                PopupMenuItem(value: () => showShareFolder(context, widget.collab!.nativeShares!, folderId: f.id, name: f.name), child: const Text('Share with people...')),
              if (CitationScope.maybeOf(context) case final citations? when citations.enabled())
                PopupMenuItem(value: () => _chooseCitationStyle(citations, f), child: const Text('Citation style...')),
              if (CitationScope.maybeOf(context)?.enabled() ?? false)
                PopupMenuItem(value: () => _briefOutline(f), child: const Text('Build outline from briefs')),
              if (widget.courses != null)
                PopupMenuItem(value: () => _course(f), child: Text(widget.courses!.of(f.id) == null ? 'Make this a course' : 'Course details...')),
              if (widget.courses?.of(f.id) != null) PopupMenuItem(value: () => widget.courses!.remove(f.id), child: const Text('No longer a course')),
              PopupMenuItem(key: ValueKey('view-of-folder-${f.id}'), value: () => _newViewOf(f), child: const Text('New view of this folder')),
              PopupMenuItem(value: () => _renameFolder(f), child: const Text('Rename')),
              PopupMenuItem(value: () => _moveFolder(f), child: const Text('Move to...')),
              PopupMenuItem(value: () => _pickThemeImage(f), child: Text(f.themeImage == null ? 'Set theme image...' : 'Change theme image...')),
              if (f.themeImage != null) PopupMenuItem(value: () => _removeThemeImage(f), child: const Text('Remove theme image')),
              PopupMenuItem(value: () => _deleteFolder(f), child: const Text('Delete')),
            ],
          ),
        ],
      ),
      onTap: () {
        if (hasChildren && _expanded.add(f.id)) setState(() {});
        _selectScope(f.id);
        _closeDrawer();
      },
    );
    return _dropTarget(f.id, _draggable(_DraggedFolder(f.id), f.name, Symbols.folder, row));
  }

  void _openFolder(FolderEntry f) {
    if (_inRealFolder) _expanded.add(_scope);
    _selectScope(f.id);
  }

  /// One level up from the folder shown (to "All notes" from a top-level folder).
  void _goUp() => _selectScope(_folder(_scope)?.parentId ?? _all);

  /// Where you are as a path of plain text ("All notes > Uni > Maths"); each part above the current folder goes back to it.
  Widget _upRow() {
    final scheme = Theme.of(context).colorScheme;
    final chain = <FolderEntry>[];
    var steps = 0;
    for (var f = _folder(_scope); f != null && steps <= _folders.length; f = f.parentId == null ? null : _folder(f.parentId!)) {
      chain.insert(0, f);
      steps++;
    }
    Widget part(String text, VoidCallback? onTap) => InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text.verbatim(text, style: TextStyle(color: onTap == null ? scheme.onSurfaceVariant : scheme.primary)),
          ),
        );
    final sep = Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: Text.verbatim('›', style: TextStyle(color: scheme.onSurfaceVariant)));
    return Wrap(
      key: const ValueKey('folder-path'),
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        part(tr('All notes'), () => _selectScope(_all)),
        for (final f in chain) ...[sep, part(f.name, f.id == _scope ? null : () => _selectScope(f.id))],
      ],
    );
  }

  /// The folders a phone shows above the notes, always in sight and taking dropped notes: the folder one level up (or "no folder") and the
  /// folders inside the one that is open, or the top level when none is.
  Widget _phoneStrip() {
    final inFolder = _inRealFolder;
    final parent = inFolder ? _folder(_scope)?.parentId : null;
    final places = [
      DropPlace(parent, parent == null ? tr('No folder') : (_folder(parent)?.name ?? ''), icon: inFolder ? Symbols.arrow_upward : Symbols.folder_off),
      for (final f in _childrenOf(inFolder ? _scope : null)) DropPlace.of(f),
    ];
    return FolderDropStrip<_Dragged>(
      places: places,
      canDrop: _canDrop,
      onDrop: _drop,
      onOpen: (place) {
        final f = place.id == null ? null : _folder(place.id!);
        if (place == places.first) {
          if (inFolder) {
            _goUp();
          } else {
            _selectScope(_unfiled);
          }
        } else if (f != null) {
          _openFolder(f);
        }
      },
      onActions: (place) {
        final f = place.id == null ? null : _folder(place.id!);
        if (place != places.first && f != null) _folderActions(f);
      },
    );
  }

  /// The folder's actions as a sheet, for a long press on a phone (the same ones as the tree's menu).
  void _folderActions(FolderEntry f) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) {
        Widget item(IconData icon, String label, VoidCallback run) => ListTile(
              leading: Icon(icon),
              title: Text(label),
              onTap: () {
                Navigator.pop(ctx);
                run();
              },
            );
        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            item(Symbols.create_new_folder, tr('New subfolder'), () => _newFolder(parentId: f.id)),
            if (CitationScope.maybeOf(context)?.enabled() ?? false) item(Symbols.account_tree, tr('Build outline from briefs'), () => _briefOutline(f)),
            if (widget.courses != null) item(Symbols.school, tr(widget.courses!.of(f.id) == null ? 'Make this a course' : 'Course details...'), () => _course(f)),
            item(Symbols.table, tr('New view of this folder'), () => _newViewOf(f)),
            item(Symbols.edit, tr('Rename'), () => _renameFolder(f)),
            item(Symbols.drive_file_move, tr('Move to...'), () => _moveFolder(f)),
            item(Symbols.delete_outline, tr('Delete'), () => _deleteFolder(f)),
          ]),
        );
      },
    );
  }

  Widget _buildContent() {
    if (_scope == _trash) return TrashView(key: const ValueKey('folder-trash'), repository: _repo, onChanged: _reload);
    final notes = _visibleNotes;
    // (on a phone the top level lists its folders too - the tree is out of sight there, and this is how a folder is opened)
    final subfolders = _inRealFolder ? _childrenOf(_scope) : (_narrow && _scope == _all ? _childrenOf(null) : <FolderEntry>[]);
    final title = switch (_scope) {
      _all => 'All notes',
      _unfiled => 'Notes without a folder',
      _shared => 'Shared with me',
      _favorites => 'Favourites',
      _ when _isTagScope => '#$_shownTag',
      _ => _path(_scope),
    };

    // (what comes before the notes is a few widgets; the notes are made as they scroll into view - a folder may hold thousands)
    final head = <Widget>[
      if (widget.collab?.nativeShares != null) ShareInvitations(service: widget.collab!.nativeShares!),
      if (_narrow && _inRealFolder) _upRow(),
      _buildHeader(title),
      if ((_inRealFolder ? widget.courses?.of(_scope) : null) case final course?)
        CourseHeader(
          key: ValueKey('course-$_scope'),
          shared: _sharedCourseLabel(_scope),
          course: course,
          courses: widget.courses!,
          noteIds: _courseNoteIds,
          cards: widget.cards,
          exams: widget.exams,
          examTools: widget.examTools,
          mastery: widget.mastery,
          planning: widget.planner == null
              ? null
              : CoursePlanning(planner: widget.planner!, courses: widget.courses!, repository: _repo, cards: widget.cards, onOpenNoteAt: widget.onOpenNoteAt),
          name: _folder(_scope)?.name ?? '',
          events: widget.events,
          onAddTask: widget.onAddTask,
          onStudyNow: widget.planner == null ? null : () => _studyNow(noteIds: _courseStudyIds, course: true),
          onAsk: widget.onAskCourse == null ? null : () => widget.onAskCourse!(course.folderId, _folder(_scope)?.name ?? ''),
        ),
      if (subfolders.isNotEmpty) ...[
        const SizedBox(height: 16),
        if (!_narrow)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final f in subfolders)
                _dropTarget(
                  f.id,
                  ActionChip(
                    avatar: const Icon(Symbols.folder, size: 18),
                    label: Text.verbatim('${f.name} (${f.noteCount})'),
                    onPressed: () => _openFolder(f),
                  ),
                  radius: BorderRadius.circular(8),
                ),
            ],
          ),
      ],
      const SizedBox(height: 8),
      if (notes.length > 1 || _kind != NoteKind.all) Align(alignment: AlignmentDirectional.centerEnd, child: Wrap(alignment: WrapAlignment.end, children: [_kindMenu(), _sortMenu()])),
      const SizedBox(height: 8),
      if (notes.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 32),
          child: Text(_kind != NoteKind.all ? 'No notes of this kind here. Choose "All kinds" to see the rest.' : (_inRealFolder ? 'This folder has no notes yet.' : 'No notes here.'), style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
    ];
    return ListView.builder(
      padding: EdgeInsets.all(_narrow ? 12 : 24),
      itemCount: head.length + notes.length + (_hasMore ? 1 : 0),
      itemBuilder: (_, i) {
        if (i >= head.length + notes.length - 10 && _hasMore && !_loadingMore) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(_loadMore());
          });
        }
        if (i == head.length + notes.length) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: CircularProgressIndicator.adaptive(),
            ),
          );
        }
        return i < head.length ? head[i] : _noteTile(notes[i - head.length]);
      },
    );
  }

  /// Folder title; with a theme image it becomes a banner with the title on it.
  Widget _buildHeader(String title) {
    final folder = _inRealFolder ? _folder(_scope) : null;
    final titleStyle = Theme.of(context,).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w300);
    final image = folder?.themeImage;

    if (folder == null) return Text(title, style: titleStyle);
    if (image == null) {
      return Row(
        children: [
          Expanded(child: Text.verbatim(title, style: titleStyle)),
          OutlinedButton.icon(
            onPressed: () => _pickThemeImage(folder),
            icon: const Icon(Symbols.image, size: 18),
            label: const Text('Theme image'),
          ),
        ],
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        height: 180,
        child: Stack(
          fit: StackFit.expand,
          children: [
            BoundedFileImage(
              File(image),
              key: ValueKey(image),
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => ColoredBox(color: Theme.of(context).colorScheme.surfaceContainerHighest),
            ),
            // darkens the bottom so the title stays readable on any picture
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x00000000), Color(0xB3000000)]),
              ),
            ),
            PositionedDirectional(
              start: 20,
              end: 20,
              bottom: 16,
              child: Text.verbatim(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: titleStyle?.copyWith(
                  color: Colors.white,
                  shadows: const [Shadow(blurRadius: 6, color: Colors.black54)],
                ),
              ),
            ),
            PositionedDirectional(
              top: 8,
              end: 8,
              child: Row(
                children: [
                  IconButton.filledTonal(
                    tooltip: tr('Change theme image'),
                    icon: const Icon(Symbols.image, size: 18),
                    onPressed: () => _pickThemeImage(folder),
                  ),
                  const SizedBox(width: 4),
                  IconButton.filledTonal(
                    tooltip: tr('Remove theme image'),
                    icon: const Icon(Symbols.hide_image, size: 18),
                    onPressed: () => _removeThemeImage(folder),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _toggleFavorite(NoteSummary n) async {
    await widget.repository.setFavorite(n.id, !n.favorite);
    await _reload();
  }

  Widget _noteTile(NoteSummary n) {
    final kind = widget.collab?.shared.kindOf(n.id) ?? SharedKind.none;
    final where = (_scope == _all || _scope == _shared || _scope == _favorites) && n.folderId != null ? '  -  ${_path(n.folderId)}' : '';
    final scheme = Theme.of(context).colorScheme;
    // a row with a hairline under it, not a card
    final card = GestureDetector(behavior: HitTestBehavior.translucent, excludeFromSemantics: true, onSecondaryTapUp: (d) => _noteActions.showAt(context, n, d.globalPosition), child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      // the highlight of a selected row fades in and out
      child: TweenAnimationBuilder<Color?>(
        tween: ColorTween(end: _selected.contains(n.id) ? scheme.secondaryContainer : scheme.secondaryContainer.withValues(alpha: 0)),
        duration: Motion.of(context, Motion.fast),
        builder: (context, tint, _) => ListTile(
        tileColor: tint,
        leading: _selecting
            ? Checkbox.adaptive(key: ValueKey('select-${n.id}'), value: _selected.contains(n.id), onChanged: (_) => _toggleSelected(n.id))
            : SizedBox(
                width: 44,
                height: 44,
                child: Stack(
                  fit: StackFit.expand,
                  alignment: Alignment.center,
                  children: [
                    if (n.themeImage == null)
                      Icon(n.locked ? Symbols.lock_outline : (n.isPdf ? Symbols.picture_as_pdf : Symbols.edit_note_rounded))
                    else
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: BoundedFileImage(
                          File(n.themeImage!),
                          key: ValueKey(n.themeImage),
                          width: 44,
                          height: 44,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => Icon(n.isPdf ? Symbols.picture_as_pdf : Symbols.edit_note_rounded),
                        ),
                      ),
                    if (widget.previews != null)
                      NotePreviewImage(
                        previews: widget.previews,
                        noteId: n.id,
                        changed: n.updatedAt,
                        locked: n.locked,
                        opacity: n.themeImage == null ? 1.0 : 0.8,
                        borderRadius: BorderRadius.circular(8),
                      ),
                  ],
                ),
              ),
        title: Text.verbatim(n.shownTitle, overflow: TextOverflow.ellipsis),
        subtitle: Text.verbatim('${n.favorite && _narrow ? '★ ' : ''}${agoText(n.updatedAt)}$where${_tagLabel(n)}', overflow: TextOverflow.ellipsis),
        onTap: () => _selecting || selectModifierPressed ? _toggleSelected(n.id) : widget.onOpenNote(n.id),
        trailing: _selecting
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!_narrow) IconButton(
                    key: ValueKey('star-${n.id}'),
                    tooltip: tr(n.favorite ? 'Remove from favourites' : 'Add to favourites'),
                    icon: FavouriteStar(on: n.favorite),
                    onPressed: () => _toggleFavorite(n),
                  ),
                  SharedBadge(key: ValueKey('shared-badge-${n.id}'), kind: kind, from: widget.collab?.shared.fromWhom(n.id)),
                  _noteActions.button(n, iconSize: 24),
                ],
              ),
      ),
      ),
    ));
    final together = _selected.contains(n.id) ? _selectedHere.length : 1;
    final tile = _draggable(
      _DraggedNote(n.id),
      together > 1 ? trCount(together, '1 note', '{n} notes') : n.shownTitle,
      n.locked ? Symbols.lock_outline : (n.isPdf ? Symbols.picture_as_pdf : Symbols.edit_note_rounded),
      card,
      note: n,
    );
    return _fresh.contains(n.id) ? Appear(key: ValueKey('fresh-${n.id}'), child: tile) : tile;
  }

  /// "  -  #a #b" for a note that has tags; nothing otherwise.
  String _tagLabel(NoteSummary n) {
    final tags = _noteTags[n.id];
    return tags == null || tags.isEmpty ? '' : '  -  ${(tags.toList()..sort()).map((t) => '#$t').join(' ')}';
  }
}

class _MouseDraggable<T extends Object> extends Draggable<T> {
  const _MouseDraggable({
    required super.data,
    required super.feedback,
    required super.child,
    super.dragAnchorStrategy,
    super.childWhenDragging,
  });

  @override
  MultiDragGestureRecognizer createRecognizer(GestureMultiDragStartCallback onStart) =>
      ImmediateMultiDragGestureRecognizer(supportedDevices: const {PointerDeviceKind.mouse}, debugOwner: this)
        ..onStart = onStart;
}

class _TouchLongPressDraggable<T extends Object> extends LongPressDraggable<T> {
  final ValueChanged<Offset>? onLongPressStart;

  const _TouchLongPressDraggable({
    required super.data,
    required super.feedback,
    required super.child,
    super.dragAnchorStrategy,
    super.childWhenDragging,
    super.hapticFeedbackOnStart,
    super.onDragUpdate,
    super.onDragEnd,
    super.onDragStarted,
    super.onDraggableCanceled,
    super.onDragCompleted,
    this.onLongPressStart,
  });

  static const _nonMouse = {
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.unknown,
  };

  @override
  DelayedMultiDragGestureRecognizer createRecognizer(GestureMultiDragStartCallback onStart) =>
      DelayedMultiDragGestureRecognizer(delay: delay, supportedDevices: _nonMouse, debugOwner: this)
        ..onStart = (Offset position) {
          final result = onStart(position);
          if (result != null) {
            if (hapticFeedbackOnStart) {
              HapticFeedback.selectionClick();
            }
            onLongPressStart?.call(position);
          }
          return result;
        };
}

class _MenuPreviewLayout extends SingleChildLayoutDelegate {
  final Offset anchor;
  final EdgeInsets padding;
  final TextDirection textDirection;

  const _MenuPreviewLayout(this.anchor, this.padding, this.textDirection);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints.loose(
    Size(
      (constraints.maxWidth - padding.horizontal - 16).clamp(0, double.infinity),
      (constraints.maxHeight - padding.vertical - 16).clamp(0, double.infinity),
    ),
  );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    const margin = 8.0;
    final minX = padding.left + margin;
    final maxX = (size.width - padding.right - margin - childSize.width).clamp(minX, double.infinity);
    final minY = padding.top + margin;
    final maxY = (size.height - padding.bottom - margin - childSize.height).clamp(minY, double.infinity);
    final left = anchor.dx;
    final right = size.width - anchor.dx;
    final double wantedX;
    if (left < right) {
      wantedX = anchor.dx;
    } else if (right < left) {
      wantedX = anchor.dx - childSize.width;
    } else {
      wantedX = textDirection == TextDirection.rtl ? anchor.dx - childSize.width : anchor.dx;
    }
    return Offset(wantedX.clamp(minX, maxX), anchor.dy.clamp(minY, maxY));
  }

  @override
  bool shouldRelayout(_MenuPreviewLayout old) =>
      anchor != old.anchor || padding != old.padding || textDirection != old.textDirection;
}

class _FolderNameDialog extends StatefulWidget {
  final String title;
  final String initial;
  final String verb;
  const _FolderNameDialog({required this.title, required this.initial, required this.verb});

  @override
  State<_FolderNameDialog> createState() => _FolderNameDialogState();
}

class _FolderNameDialogState extends State<_FolderNameDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: Text(widget.title),
        content: TextField(
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(labelText: tr('Name')),
          onSubmitted: (v) => Navigator.pop(context, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, _controller.text.trim()), child: Text(tr(widget.verb))),
        ],
      );
}
