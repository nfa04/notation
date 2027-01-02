import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey, SystemChrome, SystemUiMode;
import 'package:image_picker/image_picker.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:path_provider/path_provider.dart';

import '../../ai/agent_changes.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notation_content/collab/session.dart';
import '../../core/page_moves.dart';
import '../../data/audio_repository.dart';
import '../../data/bookmark_repository.dart';
import '../../data/link_repository.dart';
import 'package:notation_content/data/note_data.dart';
import '../../data/note_repository.dart';
import '../../data/page_move_repository.dart';
import '../../editor/text_box_editing.dart';
import '../../history/note_history.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../lock/note_lock_service.dart';
import '../../markdown/live_markdown.dart';
import 'package:notation_content/models/authorship.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/models/layers.dart';
import '../../models/note_card.dart';
import 'package:notation_content/models/page_format.dart';
import '../../models/pdf_models.dart';
import '../../models/stamps.dart';
import '../../models/undo_stack.dart';
import '../../outline/outline.dart';
import '../../pdf/note_pdf_document.dart';
import '../../scan/ocr_service.dart';
import '../../style/platform_dialog.dart';
import '../../style/stylus_settings.dart';
import '../../util/user_message.dart';
import '../../widgets/needs_model.dart';
import '../../widgets/note_picker_dialog.dart';
import '../../widgets/board_card.dart';
import '../../editor/board_controller.dart';
import '../../editor/editor_save_controller.dart';
import '../history_panel.dart';
import '../lock_dialogs.dart';
import '../outline_panel.dart';
import '../panel_controller.dart';
import '../presentation_view.dart';
import '../replay_screen.dart';
import '../scan_screen.dart';
import '../speaker_notes.dart';
import '../stamps_dialog.dart';

/// Host contract for [EditorPanelActions], exposing only the editor state and
/// callbacks needed by split view, side panels, lock, history, outline, present,
/// replay, scan, board, and stamps.
abstract interface class EditorPanelActionsHost {
  BuildContext get context;
  bool get mounted;
  void setState(VoidCallback fn);

  // Core note & service references
  String get noteId;
  NoteRepository get repository;
  Future<void> get ready;
  NoteLockService? get locks;
  NoteHistory? get history;
  BookmarkRepository? get bookmarks;
  LinkRepository? get links;
  AudioRepository? get audio;
  OcrService? get ocr;
  StylusSettings? get stylus;
  VoidCallback? get onLeave;
  ValueChanged<String>? get onOpenNote;
  void Function(String noteId, int? page)? get onOpenNoteAt;
  ValueChanged<String>? get onOpenBeside;

  // Save & concurrency coordination (Track 2B stamp refresh contract)
  EditorSaveController get saveCtrl;
  int get saveFailures;
  Future<void> saveNow();
  Future<void> refreshDbStamp();
  void scheduleSave();
  void flushMeta();
  void recordMeta();

  // Lock & live-session state
  LockMode get lockMode;
  set lockMode(LockMode value);
  bool get sealedAway;
  set sealedAway(bool value);
  CollabSession? get live;
  AgentChanges get agentChanges;

  // Panels & layout
  PanelController get panels;
  void closeFindForPanel();
  void endPictureEdit(Object? reason);
  bool get outlineOpen;
  bool get stampsOpen;

  // Document, pages & media state
  bool get isBlank;
  PageFormat get pageFormat;
  bool get infinite;
  bool get hasDocument;
  int? get documentAt;
  int get pageCount;
  double get paperWidth;
  double heightOf(int page);
  bool isDocumentPage(int page);
  double get visibleLeft;
  (int page, double scrolled) visiblePage();
  ScrollController get pageScroll;
  TextEditingController get titleController;
  LiveMarkdownController get documentController;
  NotePdfDocument? get pdfDocument;
  Set<int> get nativePages;
  ValueNotifier<List<PageBookmark>> get bookmarksList;
  Map<int, List<DrawingStroke>> get strokesPerPage;
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage;
  Map<int, List<ImageItem>> get imagesPerPage;
  Map<String, GlobalKey> get boxKeys;

  // Selection, layers & board state
  List<DrawingStroke> get selection;
  set selection(List<DrawingStroke> value);
  set selectedStrokePage(int value);
  set activeSelectedBox(TextBoxWidgetModel? value);
  void clearSelection();
  UndoStack get undoStack;
  Authorship get authorship;
  NoteLayer get drawingLayer;
  String get placeLayer;
  void layerBlocked();
  BoardController get boardCards;

  // Presentation & onion-skin state
  bool get presenting;
  set presenting(bool value);
  set lookPeek(String? value);
  int get onionBack;
  bool get onionNext;
  void onionSelected(String value);
  List<PopupMenuEntry<String>> onionItems();
  void pageBuilt(int index, bool shown);
  Future<PdfPageData> getOrLoadPage(int index);
  Widget buildDocumentEditorPage(int index);
  Widget buildPageTile(int index, PdfPageData? data);

  // History / CRDT hooks
  NoteData snapshot();
  NoteData liveNote();
  Future<void> takeHistoryPages(PdfPagesChange pages);
  void attachBox(TextBoxWidgetModel box);
  void takeNoteField(String key, Map<String, Object?> value);

  // Navigation & item actions
  void jumpToPage(int page);
  void jumpToText(int offset);
  Future<void> openLink(String target);
  void addTextBoxAt(int page, Offset position, {String initialText = '', String? id, double? width});
  void deleteTextBox(TextBoxWidgetModel box);
  Future<ImageItem?> placeImage(Uint8List bytes, {bool isPng = true, bool isJpeg = false, double maxWidth = 400});
}

/// Absorbs secondary editor actions and side panels: split view, side panels,
/// locking, history, outline, presentation, replay, scan, board cards, and stamps.
class EditorPanelActions {
  final EditorPanelActionsHost _host;

  /// Counts up when a stamp is added so an open [StampsPanel] reloads.
  final ValueNotifier<int> stampsTick = ValueNotifier<int>(0);

  EditorPanelActions(this._host);

  /// Releases notifiers owned by this helper.
  void dispose() {
    stampsTick.dispose();
  }

  // ===========================================================================
  // Split (from editor_split.dart)
  // ===========================================================================

  Future<void> chooseNoteBeside() async {
    final context = _host.context;
    final notes = await _host.repository.listNotes();
    if (!_host.mounted || !context.mounted) return;
    final picked = await showDialog<String>(
      context: context,
      builder: (_) => NotePickerDialog(notes: [for (final n in notes) if (n.id != _host.noteId) n]),
    );
    if (picked != null) _host.onOpenBeside?.call(picked);
  }

  // ===========================================================================
  // Side panels (from editor_side_panels.dart)
  // ===========================================================================

  /// Whether the screen has room for a panel beside the pages.
  bool get roomForSidePanel => MediaQuery.of(_host.context).size.width >= PanelController.sidePanelFrom;

  /// Shuts every panel beside the pages (the picture being edited too). Call it before opening another one, so that only one is open.
  void closeSidePanels() {
    _host.panels.closeAll();
    _host.endPictureEdit(null);
  }

  /// Opens [panel] beside the pages (and shuts the others), or shuts it if it is open.
  void toggleSidePanel(SidePanel panel) {
    _host.closeFindForPanel();
    _host.setState(() {
      _host.endPictureEdit(null);
      _host.panels.toggle(panel);
    });
  }

  /// The resize bar and the box of the panel [name] (its bar is keyed '[name]-resize'). The width is not asked of the editor but of
  /// [_host.panels], and only the box of the panel is built again when it changes (the panel inside it is not, and nor is the editor).
  List<Widget> sidePanel(String name, Widget child) {
    final screen = MediaQuery.of(_host.context).size.width;
    const minW = PanelController.minWidth;
    final maxW = PanelController.maxWidthFor(screen);
    const step = 24.0;
    return [
      ListenableBuilder(
        listenable: _host.panels,
        builder: (context, handle) {
          final currentW = _host.panels.widthOn(screen);
          return Semantics(
            slider: true,
            label: tr('Resize panel'),
            value: '${currentW.round()} px',
            increasedValue: '${(currentW + step).clamp(minW, maxW).round()} px',
            decreasedValue: '${(currentW - step).clamp(minW, maxW).round()} px',
            onIncrease: () => _host.panels.drag(-step, screen),
            onDecrease: () => _host.panels.drag(step, screen),
            child: handle,
          );
        },
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeColumn,
          child: GestureDetector(
            key: ValueKey('$name-resize'),
            behavior: HitTestBehavior.opaque,
            onHorizontalDragUpdate: (d) => _host.panels.drag(d.delta.dx, screen),
            child: SizedBox(
              width: 14,
              child: Center(
                child: Container(
                  width: 4,
                  height: 48,
                  decoration: BoxDecoration(color: Theme.of(_host.context).dividerColor, borderRadius: BorderRadius.circular(2)),
                ),
              ),
            ),
          ),
        ),
      ),
      ListenableBuilder(
        listenable: _host.panels,
        builder: (context, child) => SizedBox(width: _host.panels.widthOn(screen), child: child),
        child: child,
      ),
    ];
  }

  // ===========================================================================
  // Lock (from editor_lock.dart) — preserves Track 2B saveCtrl.enqueue(refreshDbStamp)
  // ===========================================================================

  Widget lockButton() {
    final locked = _host.lockMode != LockMode.none;
    return PopupMenuButton<String>(
      key: const ValueKey('lock-note'),
      tooltip: tr(locked ? 'This note is locked' : 'Lock this note'),
      icon: Icon(locked ? Symbols.lock : Symbols.lock_open, size: 20, color: locked ? Theme.of(_host.context).colorScheme.primary : null),
      onSelected: lockAction,
      itemBuilder: (_) => [
        if (!locked) const PopupMenuItem(value: 'lock', child: Text('Lock this note...')),
        if (locked) ...[
          const PopupMenuItem(value: 'now', child: Text('Lock now')),
          if (_host.lockMode == LockMode.passcode)
            const PopupMenuItem(key: ValueKey('lock-encrypt'), value: 'encrypt', child: Text('Encrypt this note...')),
          PopupMenuItem(
            value: 'change',
            child: Text(_host.lockMode == LockMode.encrypted ? 'Change the passphrase...' : 'Change the passcode...'),
          ),
          const PopupMenuItem(value: 'remove', child: Text('Take the lock off')),
        ],
      ],
    );
  }

  Future<void> lockAction(String action) async {
    final locks = _host.locks;
    if (locks == null) return;
    final messenger = ScaffoldMessenger.of(_host.context);
    try {
      switch (action) {
        case 'lock':
          // what is shared live cannot be locked (the others would still have it)
          if (_host.live != null) {
            messenger.showSnackBar(const SnackBar(content: Text('End the live session of this note before locking it.')));
            return;
          }
          final mode = await lockNoteDialog(
            _host.context,
            locks,
            _host.noteId,
            beforeEncrypting: () async {
              await _host.saveNow();
              _host.sealedAway = true; // from here on nothing of it is written back
            },
            afterEncrypting: () => _host.onLeave?.call(),
          );
          if (mode != null && _host.mounted) {
            if (!_host.sealedAway) await _host.saveCtrl.enqueue(_host.refreshDbStamp);
            _host.agentChanges.clear(); // (the edits stay; the marks, which hold the old words, go)
            if (_host.mounted) _host.setState(() => _host.lockMode = mode);
          }
        case 'encrypt':
          if (_host.live != null) {
            messenger.showSnackBar(const SnackBar(content: Text('End the live session of this note before locking it.')));
            return;
          }
          await encryptNoteDialog(
            _host.context,
            locks,
            _host.noteId,
            beforeEncrypting: () async {
              _host.agentChanges.clear();
              await _host.saveNow();
              _host.sealedAway = true;
            },
            afterEncrypting: () => _host.onLeave?.call(),
          );
        case 'now':
          _host.onLeave?.call();
        case 'change':
          final ok = await changeSecretDialog(_host.context, locks, _host.noteId);
          if (ok && _host.mounted && !_host.sealedAway) await _host.saveCtrl.enqueue(_host.refreshDbStamp);
          if (ok) messenger.showSnackBar(const SnackBar(content: Text('The lock was changed.')));
        case 'remove':
          if (await removeLockAsking(_host.context, locks, _host.noteId) && _host.mounted) {
            await _host.saveCtrl.enqueue(_host.refreshDbStamp);
            if (_host.mounted) _host.setState(() => _host.lockMode = LockMode.none);
            messenger.showSnackBar(const SnackBar(content: Text('The lock was taken off.')));
          }
      }
    } catch (e) {
      _host.sealedAway = false;
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not lock the note: {error}', {'error': userMessage(e)}))));
    }
  }

  // ===========================================================================
  // History (from editor_history.dart)
  // ===========================================================================

  /// The history beside the note on a wide screen (resizable, like the web pages), else as a page over it.
  void openHistory() {
    if (roomForSidePanel) {
      toggleSidePanel(SidePanel.history);
      return;
    }
    Navigator.of(_host.context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (context) => Scaffold(body: SafeArea(child: historyPanel(onClose: () => Navigator.pop(context)))),
    ));
  }

  Widget historyPanel({required VoidCallback onClose}) => HistoryPanel(
        history: _host.history!,
        noteId: _host.noteId,
        current: () async {
          await _host.saveNow();
          // (nothing is done with a history that has not got the note as it is on screen)
          if (_host.saveFailures > 0) throw NotSaved();
          return _host.snapshot();
        },
        restore: restoreVersion,
        apply: applyVersion,
        applyChanges: applyChanges,
        applyPages: (changes, pages) => applyChanges(changes, pages: pages),
        keepPages: keepMergedPages,
        onClose: onClose,
      );

  /// Gives what writes down where pages went by changes taken from another line of the history, once they are in (the move is of the
  /// pages there are now, before).
  VoidCallback keepMergedPages(Map<int, int> oursPages) {
    final count = _host.pageCount;
    return () => unawaited(PageMoveStore(_host.repository.database).record(_host.noteId, count, pageMapOf(oursPages)));
  }

  /// Makes the note what it was in [version]. The note as it is now is kept as a version first. In a live session
  /// the others get the change like any other.
  Future<void> restoreVersion(NoteVersion version) async {
    await _host.saveNow();
    if (_host.saveFailures > 0) throw NotSaved();
    await _host.history!.safetySnapshot(_host.noteId, reason: VersionReason.restore);
    await applyVersion(version);
  }

  /// Makes the note what it was in [version], without keeping the note as it is (the caller did, as on switching branch).
  Future<void> applyVersion(NoteVersion version) async {
    final history = _host.history!;
    await _host.saveNow();
    final plan = await history.restorePlan(version, _host.snapshot());
    await applyChanges(plan.changes, pages: plan.pages);
    // (the pages are what they were then: what is kept by page number too)
    if (plan.changes.isNotEmpty || plan.pages != null) {
      await PageMoveStore(_host.repository.database).reverseSince(_host.noteId, version.at);
    }
  }

  /// Puts changes into the note (a restored version, a merged branch). In a live session the others get them like any other change.
  Future<void> applyChanges(List<CollabOp> changes, {PdfPagesChange? pages}) async {
    final history = _host.history!;
    if (changes.isEmpty && pages == null) return;
    if (!_host.mounted) throw StateError('the note was closed');
    final live = _host.live;
    final inSession = live != null && live.state != SessionState.ended && live.hasScreen;
    if (inSession && pages != null) {
      throw StateError(tr('Leave the live session first: the PDF pages cannot be changed from history while it is on.'));
    }
    if (inSession) {
      live.applyExternal(changes);
    } else {
      final saver = await history.pictureSaver();
      if (!_host.mounted) throw StateError('the note was closed');
      // (the pages first: the changes are numbered for them. No save comes between, nothing here waits after it)
      if (pages != null) await _host.takeHistoryPages(pages);
      if (!_host.mounted) throw StateError('the note was closed');
      final raw = Replica('restore');
      _host.setState(() {
        final note = _host.liveNote();
        for (final op in changes) {
          raw.apply(
            note,
            op,
            ownPictures: true,
            makeBox: (id) {
              final b = TextBoxWidgetModel(id: id, position: Offset.zero);
              _host.attachBox(b);
              return b;
            },
            saveImage: saver,
            onNoteField: _host.takeNoteField,
          );
        }
      });
      _host.live?.localChanged();
    }
    await _host.saveNow();
    if (_host.saveFailures > 0) throw NotSaved();
  }

  // ===========================================================================
  // Outline (from editor_outline.dart)
  // ===========================================================================

  Widget outlineButton() => ValueListenableBuilder<List<PageBookmark>>(
        valueListenable: _host.bookmarksList,
        builder: (context, marks, _) => IconButton(
          key: const ValueKey('outline-button'),
          tooltip: tr('Outline, bookmarks and links'),
          visualDensity: VisualDensity.compact,
          icon: Icon(
            marks.isEmpty ? Symbols.format_list_bulleted : Symbols.bookmarks,
            size: 20,
            color: _host.outlineOpen ? Theme.of(context).colorScheme.primary : null,
          ),
          onPressed: openOutline,
        ),
      );

  /// The outline as a panel beside the note: it stays open while the note is written, so it reads the headings again when the page in
  /// view changes (or on the button), and choosing a line does not shut it.
  Widget outlinePanel({required VoidCallback onClose}) => Material(
        color: Theme.of(_host.context).colorScheme.surface,
        child: ListenableBuilder(
          listenable: _host.pageScroll,
          builder: (context, _) => OutlinePanel(
            key: const ValueKey('outline-panel'),
            noteId: _host.noteId,
            noteTitle: _host.titleController.text,
            contents: const [],
            reload: outlineEntries,
            closeOnPick: false,
            bookmarks: _host.bookmarksList,
            pageCount: _host.pageCount,
            currentPage: _host.pageScroll.hasClients ? _host.visiblePage().$1 : 0,
            onJump: _host.jumpToPage,
            onJumpToText: _host.jumpToText,
            onToggleBookmark: toggleBookmark,
            onLabelBookmark: labelBookmark,
            links: _host.links,
            onOpenNote: (id, at) => _host.onOpenNoteAt != null ? _host.onOpenNoteAt!(id, at) : _host.onOpenNote?.call(id),
            onClose: onClose,
          ),
        ),
      );

  /// The headings of the note in reading order: the outline of the PDF if it has one, and the headings written in the document and
  /// the text boxes, page by page.
  Future<List<OutlineEntry>> outlineEntries() async {
    await _host.ready;
    final entries = <OutlineEntry>[];
    final doc = _host.pdfDocument;
    if (doc != null) {
      for (final e in await doc.outline()) {
        entries.add(OutlineEntry(e.title, e.level, e.page.clamp(0, _host.pageCount - 1)));
      }
    }
    final written = buildOutline(
      documentText: _host.hasDocument ? _host.documentController.text : '',
      documentPage: _host.hasDocument ? _host.documentAt : null,
      boxes: {
        for (final e in _host.textBoxesPerPage.entries)
          e.key: [for (final b in ([...e.value]..sort((a, b) => a.position.dy.compareTo(b.position.dy)))) b.controller.text],
      },
    );
    // by page, a page's own entries in the order they were found
    final all = [...entries, ...written];
    final order = {for (var i = 0; i < all.length; i++) all[i]: i};
    all.sort((a, b) => a.page != b.page ? a.page.compareTo(b.page) : order[a]!.compareTo(order[b]!));
    return all;
  }

  void applyBookmarks(List<PageBookmark> marks) {
    _host.bookmarksList.value = marks;
    final repo = _host.bookmarks;
    if (repo != null) unawaited(repo.replace(_host.noteId, marks));
  }

  Future<void> toggleBookmark(int page) async {
    final repo = _host.bookmarks;
    if (repo == null) return;
    await repo.toggle(_host.noteId, page);
    _host.bookmarksList.value = await repo.list(_host.noteId);
  }

  Future<void> labelBookmark(int page, String label) async {
    final repo = _host.bookmarks;
    if (repo == null) return;
    await repo.setLabel(_host.noteId, page, label);
    _host.bookmarksList.value = await repo.list(_host.noteId);
  }

  /// The outline beside the note on a wide screen (the button opens and shuts it), else in a sheet over it.
  Future<void> openOutline() async {
    if (roomForSidePanel) {
      toggleSidePanel(SidePanel.outline);
      return;
    }
    final context = _host.context;
    final contents = await outlineEntries();
    if (!_host.mounted || !context.mounted) return;
    final page = _host.visiblePage().$1;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (sheet) => SizedBox(
        height: MediaQuery.of(sheet).size.height * 0.7,
        child: OutlinePanel(
          noteId: _host.noteId,
          noteTitle: _host.titleController.text,
          contents: contents,
          bookmarks: _host.bookmarksList,
          pageCount: _host.pageCount,
          currentPage: page,
          onJump: _host.jumpToPage,
          onJumpToText: _host.jumpToText,
          onToggleBookmark: toggleBookmark,
          onLabelBookmark: labelBookmark,
          links: _host.links,
          onOpenNote: (id, at) => _host.onOpenNoteAt != null ? _host.onOpenNoteAt!(id, at) : _host.onOpenNote?.call(id),
          onClose: () => Navigator.pop(sheet),
        ),
      ),
    );
  }

  // ===========================================================================
  // Present (from editor_present.dart)
  // ===========================================================================

  /// The one Play pages button: the pages as slides (full screen, with a laser), or as an animation (a flipbook that plays round and round,
  /// with the onion skin as a drawing aid for its frames).
  Widget playPagesButton() => ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        child: PopupMenuButton<String>(
          key: const ValueKey('play-pages-button'),
          tooltip: tr('Play pages'),
          position: PopupMenuPosition.under,
          icon: Icon(
            Symbols.slideshow,
            size: 20,
            color: _host.onionBack > 0 || _host.onionNext ? Theme.of(_host.context).colorScheme.primary : null,
          ),
          onSelected: (v) {
            if (v == 'slides') {
              unawaited(present());
            } else if (v == 'presenter') {
              unawaited(present(presenter: true));
            } else if (v == 'animation') {
              unawaited(present(flipbook: true));
            } else {
              _host.onionSelected(v);
            }
          },
          itemBuilder: (context) => [
            PopupMenuItem<String>(
              key: const ValueKey('play-mode-slides'),
              value: 'slides',
              child: Row(children: [const Icon(Symbols.slideshow, size: 20), const SizedBox(width: 12), Text(tr('As slides'))]),
            ),
            PopupMenuItem<String>(
              key: const ValueKey('play-mode-presenter'),
              value: 'presenter',
              child: Row(children: [const Icon(Symbols.co_present, size: 20), const SizedBox(width: 12), Text(tr('Presenter view'))]),
            ),
            PopupMenuItem<String>(
              key: const ValueKey('play-mode-animation'),
              value: 'animation',
              child: Row(children: [const Icon(Symbols.movie_filter, size: 20), const SizedBox(width: 12), Text(tr('As animation'))]),
            ),
            const PopupMenuDivider(),
            ..._host.onionItems(),
          ],
        ),
      );

  /// Page [index] as it is shown in a presentation: the page itself, whatever the editor is doing.
  Widget presentedPage(int index) {
    if (_host.isBlank || _host.nativePages.contains(index)) {
      return _host.isDocumentPage(index) ? _host.buildDocumentEditorPage(index) : _host.buildPageTile(index, null);
    }
    return EditorBuiltPage(
      index: index,
      onShown: _host.pageBuilt,
      child: FutureBuilder<PdfPageData>(
        future: _host.getOrLoadPage(index),
        builder: (context, snapshot) => snapshot.hasData
            ? _host.buildPageTile(index, snapshot.data!)
            : SizedBox(width: _host.paperWidth, height: _host.heightOf(index), child: const EditorPageSpinner()),
      ),
    );
  }

  Future<void> present({bool flipbook = false, bool presenter = false}) async {
    await _host.ready;
    if (!_host.mounted || _host.pageCount == 0 || _host.presenting) return;
    final from = _host.visiblePage().$1.clamp(0, _host.pageCount - 1);
    var last = from;
    _host.clearSelection();
    // the pages of the editor are taken away first: the page widgets hold keys that only one place may use
    _host.setState(() {
      _host.activeSelectedBox = null;
      _host.presenting = true;
      _host.lookPeek = null; // (slides show the page as it is kept: text where the writing is shown as text)
    });
    final context = _host.context;
    final immersive = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    if (immersive) await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await WidgetsBinding.instance.endOfFrame;
    if (!_host.mounted || !context.mounted) return;
    try {
      await Navigator.of(context).push(PageRouteBuilder<void>(
        opaque: true,
        // no fade: the pages must be gone from this route before the editor draws its own again (they use the same keys)
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (route, _, _) => PresentationView(
          pageCount: _host.pageCount,
          initialPage: from,
          pageSize: (i) => Size(_host.paperWidth, _host.heightOf(i)),
          pageBuilder: (context, i) => presentedPage(i),
          onPageChanged: (i) => last = i,
          onClose: () => Navigator.of(route).pop(),
          flipbook: flipbook,
          startInPresenter: presenter,
          speakerNotes: (i) => parseSpeakerNotes(_host.documentController.text)[i + 1] ?? '',
          onSpeakerNotes: setSpeakerNotes,
        ),
      ));
      // the presentation is out of the tree after a frame or two
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
    } finally {
      if (immersive) await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      if (_host.mounted) {
        _host.setState(() => _host.presenting = false);
        // the editor comes back at the page that was shown last
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_host.mounted) _host.jumpToPage(last);
        });
      }
    }
  }

  /// The speaker notes of page [index] (zero-based) are set to [text] in the written document, as one step to take back (see `speaker_notes.dart`).
  void setSpeakerNotes(int index, String text) {
    if (!_host.mounted) return;
    final now = _host.documentController.text;
    final next = withSpeakerNotes(now, index + 1, text, heading: '## ${tr('Slide {n}', {'n': index + 1})}');
    if (next == now) return;
    _host.flushMeta();
    _host.setState(() => _host.documentController.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: math.min(_host.documentController.selection.baseOffset.clamp(0, next.length), next.length)),
        ));
    _host.recordMeta();
    _host.scheduleSave();
  }

  // ===========================================================================
  // Replay (from editor_replay.dart)
  // ===========================================================================

  Future<void> replayWriting() async {
    final context = _host.context;
    final lines = replayLinesOf(_host.strokesPerPage);
    // Where lines were written in a lecture recording (sound marks) gives their times; marks of one recording only, the one with most.
    final anchors = <String, int>{};
    final marks = await _host.audio?.marksOf(_host.noteId);
    if (!_host.mounted || !context.mounted) return;
    if (marks != null && marks.isNotEmpty) {
      final perRecording = <String, int>{};
      for (final m in marks.values) {
        perRecording[m.audioId] = (perRecording[m.audioId] ?? 0) + 1;
      }
      final best = perRecording.entries.reduce((a, b) => b.value > a.value ? b : a).key;
      for (final e in marks.entries) {
        if (e.value.audioId == best) anchors[e.key] = e.value.offsetMs;
      }
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => ReplayScreen(lines: lines, anchorsMs: anchors, pressureSensitivity: _host.stylus?.effectiveSensitivity ?? 0.6),
    ));
  }

  // ===========================================================================
  // Scan (from editor_scan.dart)
  // ===========================================================================

  /// Phones and tablets have a camera to scan with; a computer scans from a picture file.
  bool get hasCamera => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  Future<Uint8List?> pickPicture({required bool camera}) async {
    if (camera) {
      final shot = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 4000, imageQuality: 92);
      return shot == null ? null : await shot.readAsBytes();
    }
    final picked = await FilePicker.pickFile(type: FileType.image);
    return picked == null ? null : await picked.readAsBytes();
  }

  Future<void> scanAction(String action) async {
    final context = _host.context;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final photo = await pickPicture(camera: action == 'camera');
      if (photo == null || !_host.mounted || !context.mounted) return;
      if (action == 'read') {
        final ocr = _host.ocr;
        if (ocr == null || !ocr.installed) {
          if (ocr != null) {
            showNeedsModel(context, ocr, tr('The text reader is needed to read the text in a picture.'));
          } else {
            messenger.showSnackBar(const SnackBar(content: Text('Install the text reader in the settings first (AI and models).')));
          }
          return;
        }
        final text = await readTextOf(context, photo, ocr);
        if (text == null || !_host.mounted) return;
        if (text.trim().isEmpty) {
          messenger.showSnackBar(const SnackBar(content: Text('No text was found in that picture.')));
          return;
        }
        final (page, scrolled) = _host.visiblePage();
        _host.addTextBoxAt(page, Offset(_host.visibleLeft + 40, scrolled + 40), initialText: text, width: 560);
        return;
      }
      final result = await scanPage(context, photo, ocr: _host.ocr);
      if (result == null || !_host.mounted) return;
      final item = await _host.placeImage(result.page, isPng: result.isPng, isJpeg: !result.isPng, maxWidth: 700);
      final text = result.text;
      if (item != null && text != null && text.trim().isNotEmpty && _host.mounted) {
        // the text goes under the page, or at the top of the next one when there is no room
        final page = _host.imagesPerPage.entries.firstWhere((e) => e.value.contains(item)).key;
        final under = item.position.dy + item.size.height + 16;
        final room = _host.heightOf(page) - under;
        if (room > 120) {
          _host.addTextBoxAt(page, Offset(item.position.dx, under), initialText: text, width: item.size.width);
        } else if (page + 1 < _host.pageCount) {
          _host.addTextBoxAt(page + 1, const Offset(40, 40), initialText: text, width: 700);
        } else {
          _host.addTextBoxAt(page, Offset(item.position.dx, math.max(0.0, _host.heightOf(page) - 140)), initialText: text, width: item.size.width);
        }
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not scan: {error}', {'error': userMessage(e)}))));
    }
  }

  // ===========================================================================
  // Board (from editor_board.dart)
  // ===========================================================================

  /// The note is a board.
  bool get isBoard => _host.pageFormat.isBoard && _host.isBlank;

  /// The card [box] is on a board, drawn as a card; null: it is not one (an ordinary text box, or not a board).
  Widget? boardCardBody(TextBoxWidgetModel box, bool isSelected) {
    if (!isBoard || box.inChain) return null; // (a card never runs on from page to page)
    final id = noteCardId(box.text);
    if (id == null) return null;
    return ListenableBuilder(
      listenable: _host.boardCards,
      builder: (context, _) {
        final info = _host.boardCards.infoOf(id);
        void open() => unawaited(_host.openLink('note:$id'));
        return Focus(
          focusNode: box.focusNode,
          onKeyEvent: (_, e) {
            if (e is! KeyDownEvent || info == null || !info.exists) return KeyEventResult.ignored;
            if (e.logicalKey != LogicalKeyboardKey.enter && e.logicalKey != LogicalKeyboardKey.numpadEnter) return KeyEventResult.ignored;
            open();
            return KeyEventResult.handled;
          },
          child: Listener(
            key: ValueKey('note-card-${box.id}'),
            behavior: HitTestBehavior.translucent,
            onPointerDown: (e) {
              if (_host.boardCards.tapped(box.id, e.timeStamp) && info != null && info.exists) open();
            },
            child: Container(
              key: _host.boxKeys.putIfAbsent(box.id, () => GlobalKey()),
              child: BoardCardView(
                info: info,
                width: box.size.width,
                minHeight: box.size.height,
                selected: isSelected,
                onRemove: () => _host.deleteTextBox(box),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Asks which note and puts a card of it on the part of the board in view (the button "Add a note card").
  Future<void> addNoteCard() async {
    final context = _host.context;
    final notes = await _host.repository.listNotes();
    if (!_host.mounted || !context.mounted) return;
    final picked = await showDialog<String>(
      context: context,
      builder: (_) => NotePickerDialog(notes: [for (final n in notes) if (n.id != _host.noteId) n], title: tr('Add a note card')),
    );
    if (picked == null || !_host.mounted) return;
    final note = notes.firstWhere((n) => n.id == picked);
    putNoteCard(picked, note.shownTitle);
  }

  /// Puts a card of note [noteId] (called [title]) on the part of the board in view, one step further down and right for each card
  /// already there, and selects it.
  void putNoteCard(String noteId, String title) {
    if (!isBoard) return;
    final (page, scrolled) = _host.visiblePage();
    final boxes = _host.textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[];
    final count = boxes.where((b) => noteCardId(b.text) != null).length;
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    _host.addTextBoxAt(
      page,
      Offset(_host.visibleLeft + 40 + (count % 8) * 28, scrolled + 40 + (count % 8) * 28),
      initialText: noteCardText(noteId, title),
      id: id,
      width: noteCardWidth,
    );
    final made = (_host.textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]).where((b) => b.id == id).firstOrNull;
    if (made == null) return;
    _host.setState(() => made.size = const Size(noteCardWidth, noteCardHeight));
    _host.scheduleSave();
  }

  // ===========================================================================
  // Stamps (from editor_stamps.dart)
  // ===========================================================================

  StampLibrary get stamps => StampLibrary(getApplicationSupportDirectory);

  /// Keeps the selected drawings as a stamp, under a name that is asked for.
  Future<void> saveAsStamp() async {
    final lines = [for (final s in _host.selection) if (s.points.length >= 2) s];
    if (lines.isEmpty) return;
    final context = _host.context;
    final name = await showDialog<String>(
      context: context,
      builder: (context) => const SaveStampDialog(),
    );
    if (name == null || !_host.mounted || !context.mounted) return;
    final stamp = Stamp.of(NoteRepository.newId(), name, lines);
    try {
      await stamps.add(stamp);
      if (!_host.mounted || !context.mounted) return;
      stampsTick.value++;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(tr('Saved as a stamp.'))));
    } catch (e) {
      if (_host.mounted && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Could not save the stamp: {error}', {'error': userMessage(e)}))));
      }
    }
  }

  /// Opens the library; the stamp that is chosen is put on the page on screen.
  Future<void> openStamps() async {
    if (_host.stampsOpen) {
      toggleSidePanel(SidePanel.stamps);
      return;
    }
    if (!_host.drawingLayer.editable) {
      _host.layerBlocked();
      return;
    }
    if (roomForSidePanel) {
      toggleSidePanel(SidePanel.stamps);
      return;
    }
    final stamp = await showDialog<Stamp>(context: _host.context, builder: (_) => StampsDialog(library: stamps));
    if (stamp == null || !_host.mounted) return;
    placeStamp(stamp);
  }

  /// The library beside the note: a stamp that is chosen goes on the page, and the library stays open.
  Widget stampsPanel({required VoidCallback onClose}) => StampsPanel(
        key: const ValueKey('stamps-panel'),
        library: stamps,
        changed: stampsTick,
        onPick: (stamp) {
          if (!_host.drawingLayer.editable) return _host.layerBlocked();
          placeStamp(stamp);
        },
        onClose: onClose,
      );

  /// Puts the stamp near the top of the page on screen, in the middle, selected so that it can be moved or resized at once (a stamp
  /// wider or taller than half the page is made smaller).
  void placeStamp(Stamp stamp) {
    final box = stamp.bounds;
    if (stamp.strokes.isEmpty) return;
    final (page, scrolled) = _host.visiblePage();
    final scale = math.min(1.0, math.min(_host.paperWidth * 0.5 / math.max(1.0, box.width), _host.heightOf(page) * 0.5 / math.max(1.0, box.height)));
    final w = box.width * scale, h = box.height * scale;
    final topLeft = Offset(
      (_host.infinite ? _host.visibleLeft + 80 : (_host.paperWidth - w) / 2).clamp(0.0, math.max(0.0, _host.paperWidth - w)),
      (scrolled + 80).clamp(0.0, math.max(0.0, _host.heightOf(page) - h)),
    );
    final lines = stamp.placed(topLeft - box.topLeft * scale, scale: scale, author: _host.authorship.current, layer: _host.placeLayer);
    _host.setState(() {
      _host.clearSelection();
      _host.strokesPerPage.putIfAbsent(page, () => []).addAll(lines);
      _host.selection = lines;
      _host.selectedStrokePage = page;
      _host.undoStack.push(UndoStep(
        () => _host.strokesPerPage[page]?.removeWhere(lines.contains),
        () => _host.strokesPerPage.putIfAbsent(page, () => []).addAll(lines),
      ));
    });
  }
}

/// Tells the editor while a page is built (on screen or about to be): the work for a page that is shown is never dropped.
class EditorBuiltPage extends StatefulWidget {
  final int index;
  final void Function(int index, bool shown) onShown;
  final Widget child;
  const EditorBuiltPage({super.key, required this.index, required this.onShown, required this.child});

  @override
  State<EditorBuiltPage> createState() => _EditorBuiltPageState();
}

class _EditorBuiltPageState extends State<EditorBuiltPage> {
  @override
  void initState() {
    super.initState();
    widget.onShown(widget.index, true);
  }

  @override
  void didUpdateWidget(EditorBuiltPage old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index) {
      old.onShown(old.index, false);
      widget.onShown(widget.index, true);
    }
  }

  @override
  void dispose() {
    widget.onShown(widget.index, false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Placeholder shown while a PDF page image is loading.
class EditorPageSpinner extends StatelessWidget {
  final String? label;
  const EditorPageSpinner({super.key, this.label});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ColoredBox(
      color: scheme.surface,
      child: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(width: 28, height: 28, child: CircularProgressIndicator.adaptive(strokeWidth: 3)),
          if (label != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text.verbatim(label!, style: TextStyle(color: scheme.onSurfaceVariant)),
            ),
        ]),
      ),
    );
  }
}

/// Dialog prompting for a name when saving selected strokes as a reusable stamp.
class SaveStampDialog extends StatefulWidget {
  const SaveStampDialog({super.key});

  @override
  State<SaveStampDialog> createState() => _SaveStampDialogState();
}

class _SaveStampDialogState extends State<SaveStampDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: Text(tr('Save as a stamp')),
        content: TextField(
          key: const ValueKey('stamp-name'),
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(hintText: tr('Name')),
          onSubmitted: (v) => Navigator.pop(context, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(
            key: const ValueKey('stamp-save'),
            onPressed: () => Navigator.pop(context, _controller.text.trim()),
            child: Text(tr('Save')),
          ),
        ],
      );
}
