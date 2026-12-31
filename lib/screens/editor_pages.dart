part of 'fixed_page_note_editor.dart';

/// Width of the strip of the page's own move and delete buttons, the gap to the page, and the total room left beside the page.
const double _pageSideWidth = 32;
const double _pageSideGap = 6;
const double _pageSideGutter = _pageSideWidth + _pageSideGap + 4;

/// Moving, adding and deleting the pages of a notebook, or of the PDF a note is made from (which is rewritten with the new pages).
extension _EditorPages on _FixedPageNoteEditorState {
  /// The things placed on pages, kept by page, as they are now.
  ({
    Map<int, List<DrawingStroke>> strokes,
    Map<int, List<TextBoxWidgetModel>> boxes,
    Map<int, List<ImageItem>> images,
    Map<int, List<PdfHighlight>> highlights,
  }) _pageContents() => (
        strokes: {for (final e in _strokesPerPage.entries) e.key: List.of(e.value)},
        boxes: {for (final e in _textBoxesPerPage.entries) e.key: List.of(e.value)},
        images: {for (final e in _imagesPerPage.entries) e.key: List.of(e.value)},
        highlights: {for (final e in _highlightsPerPage.entries) e.key: List.of(e.value)},
      );

  void _setPageContents(({Map<int, List<DrawingStroke>> strokes, Map<int, List<TextBoxWidgetModel>> boxes, Map<int, List<ImageItem>> images, Map<int, List<PdfHighlight>> highlights}) c) {
    void put<T>(Map<int, List<T>> into, Map<int, List<T>> from) => into
      ..clear()
      ..addAll({for (final e in from.entries) e.key: List.of(e.value)});
    put(_strokesPerPage, c.strokes);
    put(_textBoxesPerPage, c.boxes);
    put(_imagesPerPage, c.images);
    put(_highlightsPerPage, c.highlights);
    _boxes.reflowAll(); // (a page with a frame of a chain may be gone)
    // (the writing is on other pages now: the underlines and marks follow it, instead of staying at the old page numbers)
    _inkFeatures.ink?.changed();
    _inkFeatures.inkProgressed();
  }

  /// Sets the notebook pages to [after] and moves the page kept for the written document to where [to] takes the page it is on now (so
  /// it stays with its page, wherever that goes); gives what puts both back and what does them again, for the step to take back.
  /// [document] is the page the written document goes to instead.
  ({VoidCallback undo, VoidCallback redo}) _moveNativePages(Set<int> after, int? Function(int page) to, {int? document}) {
    final nativeBefore = Set.of(_nativePages), keptBefore = _documentPageKept;
    final at = _isBlank ? null : _documentAt;
    final keptAfter = document ?? (at == null ? null : to(at));
    _nativePages = Set.of(after);
    _documentPageKept = keptAfter;
    return (
      undo: () {
        _nativePages = Set.of(nativeBefore);
        _documentPageKept = keptBefore;
      },
      redo: () {
        _nativePages = Set.of(after);
        _documentPageKept = keptAfter;
      },
    );
  }

  /// Writes down that page `i` went to page `to(i)`, so that what is kept by page number (cards, evidence, study plans) follows its
  /// page (see `PageMove`). Gives what takes that back and does it again, for the step to take back. To be called before the pages
  /// change. [live]: somebody changed them in a live session; only the person's own study data moves, here.
  VoidCallback _keepPageMove(int? Function(int page) to, {bool live = false}) {
    final store = PageMoveStore(widget.repository.database);
    var last = PageMoveStore.newId();
    unawaited(store.record(widget.noteId, _pageCount, to, id: last, live: live));
    // (a notebook says nothing else of where its pages went; a PDF's arrangement goes to the others by itself)
    void tell(PageMove move) {
      if (!live && _isBlank && !move.isIdentity) _live?.announceRenumber(move.id, move.dataJson());
    }

    tell(PageMove.of(id: last, noteId: widget.noteId, at: 0, count: _pageCount, page: to));
    return () {
      final id = PageMoveStore.newId();
      unawaited(store.reverse(widget.noteId, last, id: id));
      if (!live && _isBlank) _live?.announceRenumber(id, PageMove(id: id, noteId: widget.noteId, at: 0, undoes: last).dataJson());
      last = id;
    };
  }

  /// Gives everything on page `i` the page `to(i)` (null: it goes away), as one step to take back.
  ///
  /// [onUndo] and [onRedo] do what else goes with the step (the PDF is swapped for the one with the pages the other way).
  /// [relit]: the highlights of some pages (numbered as before) as they are from now on. [marks]: what else becomes of the bookmarks.
  void _reshapePages(
    int? Function(int page) to, {
    VoidCallback? onUndo,
    VoidCallback? onRedo,
    Map<int, List<PdfHighlight>> relit = const {},
    List<PageBookmark> Function(List<PageBookmark> moved)? marks,
  }) {
    final before = _pageContents();
    Map<int, List<T>> moved<T>(Map<int, List<T>> m) {
      final out = <int, List<T>>{};
      m.forEach((page, items) {
        final n = to(page);
        if (n != null) out.putIfAbsent(n, () => []).addAll(items);
      });
      return out;
    }

    // (undoing takes the move back, redoing takes that back)
    final turnMove = _keepPageMove(to);
    setState(() {
      _clearSelection();
      _activeSelectedBox = null;
      _selectedImage = null;
      _setPageContents((
        strokes: moved(before.strokes),
        boxes: moved(before.boxes),
        images: moved(before.images),
        highlights: moved({...before.highlights, ...relit}),
      ));
      final after = _pageContents();
      // the bookmarks stay on the pages they were on
      final marksBefore = _bookmarks.value, movedMarks = moveBookmarks(marksBefore, to);
      final marksAfter = marks?.call(movedMarks) ?? movedMarks;
      _panelActions.applyBookmarks(marksAfter);
      _undoStack.push(UndoStep(
        () {
          _setPageContents(before);
          _panelActions.applyBookmarks(marksBefore);
          turnMove();
          onUndo?.call();
        },
        () {
          _setPageContents(after);
          _panelActions.applyBookmarks(marksAfter);
          turnMove();
          onRedo?.call();
        },
      ));
    });
  }

  /// Whether pages can be moved, added and deleted at all: in a notebook or a PDF, never the page with the written document, and not
  /// in a canvas.
  bool get _canShapePages => !_infinite && (_isBlank || _pdfTable != null || (_pdfDocument != null && pdfContentEditingSupported));

  Future<void> _movePage(int page, int by) => _movePageTo(page, page + by);

  /// Moves page [from] to where page [to] is (the pages in between move up or down by one), as one step to take back.
  Future<void> _movePageTo(int from, int to) async {
    if (from == to || from < 0 || to < 0 || from >= _pageCount || to >= _pageCount) return;
    // (a notebook's document is its first page; in a note from a PDF the document goes with its page)
    if (_isBlank && (_isDocumentPage(from) || _isDocumentPage(to))) return;
    if (!_isBlank) {
      final order = <int?>[for (var i = 0; i < _pageCount; i++) i]
        ..removeAt(from)
        ..insert(to, from);
      return _reshapePdf(order, jumpTo: to);
    }
    _reshapePages((i) {
      if (i == from) return to;
      if (from < to && i > from && i <= to) return i - 1;
      if (from > to && i >= to && i < from) return i + 1;
      return i;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToPage(to));
  }

  /// Shows all the pages small, to drag into a new order, and does what was arranged as one step to take back.
  Future<void> _arrangePages() async {
    // (the notebook shows one empty page after the last used one: that stays the last)
    final count = _isBlank ? math.max(1, _lastUsedBlankPage + 1) : _totalPages;
    if (count < 2) return;
    var order = await showPageArrangeDialog(
      context,
      count: count,
      locked: _isBlank && _hasDocument ? 1 : 0, // (a note from a PDF has its document after the PDF: no page is held)
      current: _visiblePage().$1 < count ? _visiblePage().$1 : null,
      aspect: (_isBlank ? basePageHeight : _heightOf(0)) / _paperWidth,
      thumbnail: (page) => _picturePage(page, ImagePreset.web, seeThrough: false, across: 240),
    );
    if (order == null || !mounted || order.isEmpty || order.length > count) return;
    // (in a note from a PDF the page with the written document cannot be taken out: it stays, last)
    final doc = _documentAt;
    if (!_isBlank && doc != null && _documentController.text.trim().isNotEmpty && !order.contains(doc)) order = [...order, doc];
    final viewed = _visiblePage().$1;
    final left = count - order.length;
    final at = viewed < count ? (order.contains(viewed) ? order.indexOf(viewed) : math.min(viewed, order.length - 1)) : viewed - left;
    if (!_isBlank) return _reshapePdf([...order, for (var i = count; i < _pageCount; i++) i], jumpTo: at);
    final to = {for (var n = 0; n < order.length; n++) order[n]: n};
    // (a page taken out takes what is on it along; the empty page after the last stays the last)
    _reshapePages((i) => i >= count ? i - left : to[i]);
    WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToPage(at));
  }

  /// A blank page at index [at]; what was there and after moves down. In a PDF it is a notebook page (the paper of the note, not the
  /// file), as big as the page [at] is next to.
  /// [document]: in a note from a PDF the written document goes to the new page.
  Future<void> _insertPage(int at, {bool document = false}) async {
    if (at < 0 || _isBlank && _isDocumentPage(at)) return;
    if (!_isBlank) {
      final into = math.min(at, _pageCount);
      final order = <int?>[for (var i = 0; i < _pageCount; i++) i]..insert(into, null);
      return _reshapePdf(order, jumpTo: at, blankLike: math.min(at, _pageCount - 1), document: document ? into : null);
    }
    _reshapePages((i) => i >= at ? i + 1 : i);
    WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToPage(at));
  }

  Future<void> _deletePage(int page) async {
    if (_isDocumentPage(page)) return;
    if (!_isBlank) {
      // (a PDF without pages is none)
      if (_pageCount < 2) {
        _showPageMessage(tr('The last page of a PDF cannot be deleted.'));
        return;
      }
      // a change of the PDF still being made (a quick second tap, an edit being saved) is waited for, not dropped
      for (var i = 0; i < 100 && _pdfEditBusy && mounted; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (!mounted || page < 0 || page >= _pageCount) return;
      if (_pdfEditBusy) {
        _showPageMessage(tr('The PDF is still being changed. Try again in a moment.'));
        return;
      }
      final order = <int?>[for (var i = 0; i < _pageCount; i++) if (i != page) i];
      return _reshapePdf(order, jumpTo: math.min(page, _pageCount - 2), onDone: _showDeletedPageUndo);
    }
    // (the empty page after the last written one is not a page of the note: there is nothing to take out)
    if (page > _lastUsedBlankPage) {
      _showPageMessage(tr('This page is empty and always stays after the last page.'));
      return;
    }
    _reshapePages((i) => i == page ? null : (i > page ? i - 1 : i));
    _showDeletedPageUndo();
  }

  void _showDeletedPageUndo() {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(tr('Page deleted')),
        action: SnackBarAction(label: tr('Undo'), onPressed: _undoDrawing),
      ));
  }

  void _showPageMessage(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// Gives the PDF of the note the pages [order] says (each the number of the page it was, null for a new blank one of the size of
  /// [blankLike]), and everything placed on the pages goes with them. One step to take back.
  /// [document]: the new page the written document goes to (else it stays on its page).
  Future<void> _reshapePdf(List<int?> order, {required int jumpTo, int blankLike = 0, int? document, VoidCallback? onDone}) async {
    if (_pdfTable != null) return _reshapeTable(order, jumpTo: jumpTo, document: document, onDone: onDone);
    final oldPath = _pdfFilePath, oldSha = _pdfSha256;
    if (oldPath == null || _pdfEditBusy) return;
    setState(() => _pdfEditBusy = true);
    // a line still being typed in the PDF is put in it first
    _endPdfInlineEdit(apply: true);
    try {
      await _pdfEditWork;
      final from = _totalPages;
      final moved = await arrangePdfFile(oldPath, order, fileName: '${widget.noteId}-${DateTime.now().millisecondsSinceEpoch}.pdf', blankLike: blankLike);
      final path = moved.path, sha = moved.sha256;
      final PdfDocument doc;
      try {
        doc = await openPdfFile(path);
      } catch (_) {
        File(path).delete().catchError((Object _) => File(path));
        rethrow;
      }
      if (!mounted) {
        doc.dispose();
        return;
      }
      _pdfShaped.addAll([oldPath, path]);
      // (the states the edits of the text left have the old pages)
      _discardEditedPdfs(keep: null);
      _closePdfEditor();
      final to = {for (var n = 0; n < order.length; n++) if (order[n] != null) order[n]!: n};
      // the pages added here are notebook pages; the ones that were stay so wherever they went
      final nativeBefore = Set.of(_nativePages);
      final nativeAfter = {for (var n = 0; n < order.length; n++) if (order[n] == null || nativeBefore.contains(order[n])) n};
      final native = _moveNativePages(nativeAfter, (i) => to[i], document: document);
      _reshapePages(
        (i) => to[i],
        onUndo: () {
          native.undo();
          unawaited(_swapPdfFile(oldPath, oldSha ?? ''));
        },
        onRedo: () {
          native.redo();
          unawaited(_swapPdfFile(path, sha));
        },
      );
      _showPdf(path, sha, doc);
      if (_mode == CanvasInteractionMode.document) unawaited(_openPdfEditor());
      _scheduleSave();
      // the others do the same to their file (what is on the pages goes to them with the other changes)
      _live?.announcePages(PageArrangement(order, from, moved.blank));
      onDone?.call();
      WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToPage(jumpTo));
    } catch (e) {
      _pdfEditMessage(e);
    } finally {
      if (mounted) setState(() => _pdfEditBusy = false);
    }
  }

  /// Asks for PDFs and adds them to the note as files of their own: their pages come as page [at] and on (after the last page by default).
  /// What is on the pages from there on goes with them, and it is one step to take back.
  Future<void> _addPdfs({int? at}) async {
    if (_pdfFilePath == null || _pdfEditBusy || _isLoadingPdf) return;
    final picked = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
    if (picked.isEmpty || !mounted) return;
    final sources = <String>[];
    for (final file in picked) {
      final path = await pickedPath(file);
      if (path != null) sources.add(path);
    }
    await _addPdfFiles(sources, at: at);
  }

  /// Puts the PDFs at [sources] into a note that has written pages and no PDF: those [lead] pages stay as they are, first, and the pages of the
  /// PDFs follow them. Nothing that was written is taken away.
  Future<void> _importPdfsAfterPages(int lead, List<String> sources) async {
    setState(() => _isLoadingPdf = true);
    final taken = <NotePdf>[];
    try {
      for (final source in sources) {
        try {
          final (file, doc) = await _takePdfCopy(source);
          taken.add(file);
          _tableDocs[file.path] = doc;
        } catch (e) {
          throw StateError('${p.basename(source)}: ${userMessage(e)}');
        }
      }
      if (!mounted) return;
      final pdfs = NotePdfs.inOrder(taken);
      final table = pdfs.withLayout([for (var i = 0; i < lead; i++) const PdfPageRef.blank(), ...pdfs.layout]);
      _nativePages = {..._nativePages, for (var i = 0; i < lead; i++) i};
      await _applyTable(table);
      widget.onPdfImported?.call();
      WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToPage(lead));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('{pages} pages added from {files} PDFs', {'pages': pdfs.pageCount, 'files': taken.length}))));
      }
    } catch (e) {
      for (final file in taken) {
        _tableDocs.remove(file.path)?.dispose();
        File(file.path).delete().catchError((Object _) => File(file.path));
      }
      _pdfEditMessage(e);
    } finally {
      if (mounted) setState(() => _isLoadingPdf = false);
    }
  }

  /// Copies the PDF at [source] into the app's folder (the original may be moved or deleted later) and opens it.
  Future<(NotePdf, PdfDocument)> _takePdfCopy(String source) async {
    final dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'pdfs'));
    await dir.create(recursive: true);
    final path = p.join(dir.path, '${widget.noteId}-${DateTime.now().microsecondsSinceEpoch}.pdf');
    await File(source).copy(path);
    try {
      final sha = await sha256OfFile(path);
      final doc = await openPdfFile(path);
      return (NotePdf(name: p.basename(source), path: path, sha256: sha, pages: doc.pages.length), doc);
    } catch (_) {
      File(path).delete().catchError((Object _) => File(path));
      rethrow;
    }
  }

  /// Opens the files of [table] that are not open yet (the open ones are kept by the path they are at, until the editor closes).
  Future<void> _openTableFiles(NotePdfs table) async {
    for (final f in table.files) {
      if (_tableDocs.containsKey(f.path)) continue;
      _tableDocs[f.path] = await openPdfFile(f.path);
    }
  }

  /// Shows the PDFs of [table] (null: the one file [single], on its own as before); the files must be open (see [_openTableFiles]) unless
  /// it is [single]. What is on the pages is not touched.
  Future<void> _applyTable(NotePdfs? given, {NotePdf? single, bool announce = true}) async {
    final previous = _pdfTable;
    // (a file that was edited since is the edited one)
    final table = given == null ? null : NotePdfs([for (final f in given.files) _fileHeads[f.path] ?? f], given.layout);
    if (table == null) {
      final file = _fileHeads[single!.path] ?? single;
      final doc = await openPdfFile(file.path);
      if (!mounted) {
        doc.dispose();
        return;
      }
      _pdfTable = null;
      _closePdfEditor();
      _showPdf(file.path, file.sha256, doc);
      _importedPdfName = file.name;
      if (_mode == CanvasInteractionMode.document) unawaited(_openPdfEditor());
      _scheduleSave();
      if (announce) _announcePdfs(previous);
      return;
    }
    await _openTableFiles(table);
    if (!mounted) return;
    _pdfTable = table;
    _closePdfEditor();
    _showDocument(
      NotePdfDocument.table([for (final f in table.files) _tableDocs[f.path]!], table.layout),
      also: () {
        // (the first file is the one the note's other readers know)
        final first = table.files.first;
        _importedPdfName = first.name;
        _pdfFilePath = first.path;
        _pdfSha256 = first.sha256;
      },
    );
    if (_mode == CanvasInteractionMode.document) unawaited(_openPdfEditor());
    _scheduleSave();
    if (announce) _announcePdfs(previous);
  }

  /// Adds the PDFs at [sources] to the note, each as a file of its own (see [_addPdfs]). A note with one PDF becomes one with several.
  Future<void> _addPdfFiles(List<String> sources, {int? at}) async {
    final oldPath = _pdfFilePath;
    if (oldPath == null || _pdfEditBusy || sources.isEmpty) return;
    setState(() => _pdfEditBusy = true);
    _endPdfInlineEdit(apply: true);
    final taken = <NotePdf>[];
    try {
      await _pdfEditWork;
      for (final source in sources) {
        try {
          final (file, doc) = await _takePdfCopy(source);
          taken.add(file);
          _tableDocs[file.path] = doc;
        } catch (e) {
          throw StateError('${p.basename(source)}: ${userMessage(e)}');
        }
      }
      if (!mounted) return;
      final before = _pdfTable;
      final single = NotePdf(name: _importedPdfName ?? 'document.pdf', path: oldPath, sha256: _pdfSha256 ?? '', pages: _totalPages);
      final base = before ?? NotePdfs.inOrder([single]);
      final into = (at ?? base.pageCount).clamp(0, base.pageCount);
      final next = base.adding(taken, at: into);
      final brought = next.pageCount - base.pageCount;
      await _openTableFiles(next);
      if (!mounted) return;
      final nativeBefore = Set.of(_nativePages);
      final nativeAfter = {for (final n in nativeBefore) n < into ? n : n + brought};
      final native = _moveNativePages(nativeAfter, (i) => i < into ? i : i + brought);
      _reshapePages(
        (i) => i < into ? i : i + brought,
        onUndo: () {
          native.undo();
          unawaited(_applyTable(before, single: single));
        },
        onRedo: () {
          native.redo();
          unawaited(_applyTable(next));
        },
      );
      await _applyTable(next);
      WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToPage(into));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('{pages} pages added from {files} PDFs', {'pages': brought, 'files': taken.length}))));
      }
    } catch (e) {
      for (final file in taken) {
        _tableDocs.remove(file.path)?.dispose();
        File(file.path).delete().catchError((Object _) => File(file.path));
      }
      _pdfEditMessage(e);
    } finally {
      if (mounted) setState(() => _pdfEditBusy = false);
    }
  }

  /// Takes file number [file] out of the note with its pages (and what is drawn or written on them): one step to take back. The file is not
  /// deleted until the note is closed.
  Future<void> _removePdfFile(int file) async {
    final table = _pdfTable;
    if (table == null || table.files.length < 2 || file < 0 || file >= table.files.length || _pdfEditBusy) return;
    final name = table.files[file].name;
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Remove this PDF?')),
        content: Text(tr('"{name}" and its pages are taken out of the note, with what is drawn or written on them.', {'name': name})),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
          FilledButton(key: const ValueKey('remove-pdf-confirm'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Remove'))),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    final next = table.removing(file);
    // (where each page that stays goes)
    final to = <int, int>{};
    var n = 0;
    for (var i = 0; i < table.layout.length; i++) {
      if (table.layout[i].file != file) to[i] = n++;
    }
    if (n == 0) return;
    final nativeBefore = Set.of(_nativePages);
    final nativeAfter = {for (final i in nativeBefore) ?to[i]};
    final native = _moveNativePages(nativeAfter, (i) => to[i]);
    _reshapePages(
      (i) => to[i],
      onUndo: () {
        native.undo();
        unawaited(_applyTable(table));
      },
      onRedo: () {
        native.redo();
        unawaited(_applyTable(next));
      },
    );
    await _applyTable(next);
    if (mounted) setState(() {});
  }

  /// Where a run of pages of one PDF starts in a note with several, a small label with its name and the number of its page (not in the
  /// way of anything: it takes no room and no touch).
  Widget? _pdfFileLabel(int page) {
    final table = _pdfTable;
    if (table == null || page < 0 || page >= table.layout.length) return null;
    final ref = table.layout[page];
    if (ref.isBlank) return null;
    if (page > 0 && table.layout[page - 1].file == ref.file) return null;
    final file = table.files[ref.file];
    return Positioned(
      left: 8,
      top: 8,
      child: IgnorePointer(
        child: DecoratedBox(
          key: ValueKey('pdf-file-label-$page'),
          decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(10)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text.rich(
              TextSpan(children: [
                const WidgetSpan(alignment: PlaceholderAlignment.middle, child: Icon(Symbols.picture_as_pdf, size: 12, color: Colors.white)),
                TextSpan(text: ' ${file.name} · ${ref.page + 1}/${file.pages}'),
              ]),
              style: const TextStyle(color: Colors.white, fontSize: 11),
            ),
          ),
        ),
      ),
    );
  }

  /// The PDFs of a note that has several: a button that lists them, to go to one or take one out.
  Widget _pdfFilesMenu() {
    final table = _pdfTable!;
    return PopupMenuButton<VoidCallback>(
      key: const ValueKey('pdf-files-menu'),
      tooltip: tr('The PDFs of this note'),
      onSelected: (action) => action(),
      itemBuilder: (_) => [
        for (var f = 0; f < table.files.length; f++)
          PopupMenuItem(
            key: ValueKey('pdf-file-$f'),
            value: () => _goToPdfFile(f),
            enabled: table.firstPageOf(f) != null,
            child: Text.rich(TextSpan(text: table.files[f].name, children: [TextSpan(text: '  ${tr('{n} pages', {'n': table.layout.where((r) => r.file == f).length})}', style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant))])),
          ),
        const PopupMenuDivider(),
        for (var f = 0; f < table.files.length; f++) _media.replaceSlidesItem(f, key: ValueKey('replace-pdf-$f'), label: tr('Replace {name}...', {'name': table.files[f].name})),
        for (var f = 0; f < table.files.length; f++)
          PopupMenuItem(key: ValueKey('remove-pdf-$f'), value: () => _removePdfFile(f), enabled: table.files.length > 1, child: Text(tr('Remove {name}...', {'name': table.files[f].name}))),
      ],
      child: Chip(
        avatar: const Icon(Symbols.picture_as_pdf, size: 16),
        label: Text(tr('{n} PDFs ({pages} Pages)', {'n': table.files.length, 'pages': _totalPages}), style: const TextStyle(fontSize: 12)),
      ),
    );
  }

  /// Moves the view to the first page of file number [file].
  void _goToPdfFile(int file) {
    final page = _pdfTable?.firstPageOf(file);
    if (page != null) _jumpToPage(page);
  }

  /// Gives the pages of a note with several PDFs another order (see [_reshapePdf]): [order] has for each new page the number of the page it was, null
  /// for a new blank page. Only the page table changes; the files are not touched.
  Future<void> _reshapeTable(List<int?> order, {required int jumpTo, int? document, VoidCallback? onDone}) async {
    final table = _pdfTable;
    if (table == null || _pdfEditBusy) return;
    final next = table.withLayout([for (final i in order) i == null ? const PdfPageRef.blank() : table.layout[i]]);
    final to = {for (var n = 0; n < order.length; n++) if (order[n] != null) order[n]!: n};
    final nativeBefore = Set.of(_nativePages);
    final nativeAfter = {for (var n = 0; n < order.length; n++) if (order[n] == null || nativeBefore.contains(order[n])) n};
    final native = _moveNativePages(nativeAfter, (i) => to[i], document: document);
    _reshapePages(
      (i) => to[i],
      onUndo: () {
        native.undo();
        unawaited(_applyTable(table));
      },
      onRedo: () {
        native.redo();
        unawaited(_applyTable(next));
      },
    );
    await _applyTable(next);
    onDone?.call();
    WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToPage(jumpTo));
  }

  /// Tells the others in a live session what the PDFs are now: only the order of pages when the files are the ones [previous] had, else the
  /// files (all of them: what the others have must be what this note has).
  void _announcePdfs(NotePdfs? previous) {
    final live = _live, table = _pdfTable;
    if (live == null) return;
    if (table == null) {
      final path = _pdfFilePath;
      if (path == null) return;
      final name = _importedPdfName ?? 'document.pdf', sha = _pdfSha256 ?? '', pages = _totalPages;
      unawaited(() async {
        try {
          live.announcePdf(SharedPdf(name, sha, pages, await File(path).readAsBytes()));
        } catch (e) {
          debugPrint('sharing the PDF failed: $e');
        }
      }());
      return;
    }
    final same = previous != null && previous.files.length == table.files.length && [for (var i = 0; i < table.files.length; i++) previous.files[i].path == table.files[i].path].every((b) => b);
    if (same) {
      live.announceLayout(PdfLayoutChange(table.layout, [for (final f in table.files) f.pages]));
      return;
    }
    unawaited(() async {
      try {
        live.announcePdf(await sharedPdfOfTable(table));
      } catch (e) {
        debugPrint('sharing the PDFs failed: $e');
      }
    }());
  }

  /// Tells the others in a live session what the PDFs contain now, after an edit of their own text (or taking it back): the files as they are,
  /// a moment after the last change.
  void _announcePdfContent() {
    if (_live == null) return;
    _pdfContentTimer?.cancel();
    _pdfContentTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) _announcePdfs(null);
    });
  }

  /// Gives the note the PDFs and pages a version, a merge or a pick from history has. The files are written anew (never over one that
  /// is there, and never a file the history keeps); what was done before cannot be taken back step by step any more, as its page
  /// numbers are those of the pages that were.
  Future<void> _takeHistoryPages(PdfPagesChange change) async {
    for (var i = 0; i < 100 && _pdfEditBusy && mounted; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (change.files.isEmpty || change.layout.isEmpty) throw StateError(tr('The PDF of the note cannot be read.'));
    if (!mounted || _pdfEditBusy || _pdfFilePath == null) throw StateError(tr('The note could not be saved. It is tried again; nothing was recorded in the history.'));
    setState(() => _pdfEditBusy = true);
    _endPdfInlineEdit(apply: true);
    final written = <String>[];
    try {
      await _pdfEditWork;
      final dir = Directory(p.dirname(_pdfFilePath!));
      final stem = '${widget.noteId}-${DateTime.now().microsecondsSinceEpoch}';
      final files = <NotePdf>[];
      for (var i = 0; i < change.files.length; i++) {
        final file = change.files[i];
        final path = p.join(dir.path, '$stem-$i.pdf');
        await File(path).writeAsBytes(file.bytes, flush: true);
        written.add(path);
        files.add(NotePdf(name: file.name, path: path, sha256: file.sha256, pages: file.pages));
      }
      final table = change.isSingle ? null : NotePdfs(files, change.layout);
      // (opened before the note is changed: a file that cannot be read changes nothing)
      if (table != null) await _openTableFiles(table);
      if (!mounted) throw StateError('the note was closed');
      final old = [_pdfFilePath!, for (final f in _pdfTable?.files ?? const <NotePdf>[]) f.path];
      _discardEditedPdfs(keep: null);
      await _applyTable(table, single: table == null ? files.single : null, announce: false);
      _pdfShaped.addAll([...old, ...written]);
      _undoStack.clear();
    } catch (_) {
      for (final path in written) {
        _tableDocs.remove(path)?.dispose();
        File(path).delete().catchError((Object _) => File(path));
      }
      rethrow;
    } finally {
      if (mounted) setState(() => _pdfEditBusy = false);
    }
  }

  /// Gives the PDFs the order of pages somebody else gave theirs in the live session (what is on the pages comes with their other changes).
  /// Somebody moved pages of the notebook: the person's own cards and evidence follow them.
  Future<void> _takeRemoteRenumber(String id, Object? move) => PageMoveStore(widget.repository.database).take(widget.noteId, id, move);

  Future<void> _takeRemoteLayout(PdfLayoutChange change) async {
    for (var i = 0; i < 100 && _pdfEditBusy && mounted; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final table = _pdfTable;
    if (!mounted || table == null || _pdfEditBusy || !change.fits(table)) return;
    _endPdfInlineEdit(apply: true);
    Object? key(PdfPageRef r) => r.isBlank ? null : r;
    _keepPageMove(pageMapBetween([for (final r in table.layout) key(r)], [for (final r in change.layout) key(r)]), live: true);
    await _applyTable(table.withLayout(change.layout), announce: false);
  }

  /// Gives the PDF the pages somebody else arranged in the live session (what is on the pages comes with their other changes).
  Future<void> _takeRemotePages(PageArrangement arrangement) async {
    // (one change of the PDF after the other)
    for (var i = 0; i < 100 && _pdfEditBusy && mounted; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final oldPath = _pdfFilePath;
    if (!mounted || oldPath == null || _pdfTable != null || _pdfEditBusy || _totalPages != arrangement.from) return;
    setState(() => _pdfEditBusy = true);
    _endPdfInlineEdit(apply: true);
    try {
      await _pdfEditWork;
      final moved = await arrangePdfFile(oldPath, arrangement.order,
          fileName: '${widget.noteId}-${DateTime.now().millisecondsSinceEpoch}.pdf', blank: arrangement.blank);
      final doc = await openPdfFile(moved.path);
      if (!mounted) {
        doc.dispose();
        return;
      }
      _pdfShaped.addAll([oldPath, moved.path]);
      final to = {for (var n = 0; n < arrangement.order.length; n++) if (arrangement.order[n] != null) arrangement.order[n]!: n};
      _keepPageMove((i) => i < arrangement.from ? to[i] : i + arrangement.order.length - arrangement.from, live: true);
      _discardEditedPdfs(keep: null);
      _closePdfEditor();
      _showPdf(moved.path, moved.sha256, doc);
      if (_mode == CanvasInteractionMode.document) unawaited(_openPdfEditor());
      _scheduleSave();
    } catch (e) {
      _pdfEditMessage(e);
    } finally {
      if (mounted) setState(() => _pdfEditBusy = false);
    }
  }

  /// Puts the PDF somebody else sent in the place of this one (one PDF, or several with their order of pages: this note then has the same).
  Future<void> _takeRemotePdf(SharedPdf pdf) async {
    for (var i = 0; i < 100 && _pdfEditBusy && mounted; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    // (a note with no PDF yet takes it too: its written pages stay, as on the device that imported it)
    final oldPath = _pdfFilePath;
    if (!mounted || _pdfEditBusy) return;
    setState(() => _pdfEditBusy = true);
    _endPdfInlineEdit(apply: true);
    final written = <String>[];
    try {
      await _pdfEditWork;
      final dir = oldPath != null ? Directory(p.dirname(oldPath)) : await Directory(p.join((await getApplicationSupportDirectory()).path, 'pdfs')).create(recursive: true);
      final stem = '${widget.noteId}-${DateTime.now().millisecondsSinceEpoch}';
      final oldFiles = [?oldPath, for (final f in _pdfTable?.files ?? const <NotePdf>[]) f.path];
      if (pdf.isTable) {
        final table = await keepSharedTable(pdf, dir, stem);
        written.addAll([for (final f in table.files) f.path]);
        // (pages of the files that are the same ones are known by their file and number)
        final before = _pdfTable;
        final was = <Object?>[
          if (before != null)
            for (final r in before.layout) r.isBlank ? null : '${before.files[r.file].sha256}:${r.page}'
          else if (_pdfSha256 != null)
            for (var i = 0; i < _totalPages; i++) '$_pdfSha256:$i',
        ];
        final now = <Object?>[for (final r in table.layout) r.isBlank ? null : '${table.files[r.file].sha256}:${r.page}'];
        if (was.any((k) => k != null && now.contains(k))) _keepPageMove(pageMapBetween(was, now), live: true);
        _discardEditedPdfs(keep: null);
        // (the blank pages of the table are the written pages the note has)
        _nativePages = {..._nativePages, for (var i = 0; i < table.layout.length; i++) if (table.layout[i].isBlank) i};
        await _applyTable(table, announce: false);
      } else {
        final path = p.join(dir.path, '$stem.pdf');
        await File(path).writeAsBytes(pdf.bytes, flush: true);
        written.add(path);
        if (_pdfTable != null) {
          _discardEditedPdfs(keep: null);
          await _applyTable(null, single: NotePdf(name: pdf.name, path: path, sha256: pdf.sha256, pages: pdf.pages), announce: false);
        } else {
          final PdfDocument doc;
          try {
            doc = await openPdfFile(path);
          } catch (_) {
            File(path).delete().catchError((Object _) => File(path));
            rethrow;
          }
          if (!mounted) {
            doc.dispose();
            return;
          }
          _discardEditedPdfs(keep: null);
          _closePdfEditor();
          _showPdf(path, pdf.sha256, doc);
          if (_mode == CanvasInteractionMode.document) unawaited(_openPdfEditor());
          _scheduleSave();
        }
      }
      _pdfShaped.addAll(oldFiles);
    } catch (e) {
      for (final path in written) {
        if (path != _pdfFilePath && !(_pdfTable?.files.any((f) => f.path == path) ?? false)) File(path).delete().catchError((Object _) => File(path));
      }
      _pdfEditMessage(e);
    } finally {
      if (mounted) setState(() => _pdfEditBusy = false);
    }
  }

  /// Shows the file at [path] as the note's PDF, for taking back (or doing again) a change of its pages, and tells the others. Only the last asked counts.
  Future<void> _swapPdfFile(String path, String sha) async {
    final turn = ++_pdfSwapTurn;
    try {
      final doc = await openPdfFile(path);
      if (!mounted || turn != _pdfSwapTurn) {
        doc.dispose();
        return;
      }
      _closePdfEditor();
      _showPdf(path, sha, doc);
      if (_mode == CanvasInteractionMode.document) unawaited(_openPdfEditor());
      _scheduleSave();
      // the others get the file as it is now
      final live = _live;
      if (live != null) live.announcePdf(SharedPdf(_importedPdfName ?? 'document.pdf', sha, _totalPages, await File(path).readAsBytes()));
    } catch (e) {
      _pdfEditMessage(e);
    }
  }

  /// Deletes the files the PDF had before its pages were changed (all but [keep]).
  void _discardShapedPdfs({required String? keep}) {
    for (final path in _pdfShaped) {
      if (path != keep) File(path).delete().catchError((Object _) => File(path));
    }
    _pdfShaped.clear();
  }

  /// Whether the page's own move and delete pill is shown beside each page (never on a phone or narrow screen where there is no room beside the page).
  bool get _showPageSideControls => _canShapePages && _rulerExtent == 0 && _viewportW >= 540;

  /// Move up, move down and delete for page [page], in a small pill like the one over a selection, left of the page at the top of it
  /// (screen pixels, not scaled by the zoom): the same as the Pages menu, within reach of the pen instead of in the top bar.
  Widget _pageSideControls(int page, double left) {
    final document = _isDocumentPage(page);
    final scheme = Theme.of(context).colorScheme;
    final buttonSide = touchMin(context, mouse: _pageSideWidth - 4);
    final pillWidth = buttonSide + 4;
    final adjustedLeft = math.max(0.0, left - (pillWidth - _pageSideWidth));
    Widget button(String key, IconData icon, String tooltip, VoidCallback? onTap, {Color? color}) => IconButton(
          key: ValueKey('$key-$page'),
          icon: Icon(icon, size: 16, color: onTap == null ? null : color),
          tooltip: tr(tooltip),
          constraints: BoxConstraints.tightFor(width: buttonSide, height: buttonSide),
          style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap, minimumSize: Size.zero, padding: EdgeInsets.zero),
          padding: EdgeInsets.zero,
          onPressed: onTap,
        );
    final canUp = page > 0 && !(_isBlank && (document || _isDocumentPage(page - 1)));
    final canDown = !(_isBlank && document) && page + 1 < _pageCount;
    return Positioned(
      left: adjustedLeft,
      top: 0,
      child: Material(
        key: ValueKey('page-controls-$page'),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(pillWidth / 2), side: BorderSide(color: scheme.outlineVariant)),
        color: scheme.surface,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              button('page-up', Symbols.keyboard_arrow_up, 'Move page up', canUp ? () => unawaited(_movePage(page, -1)) : null),
              button('page-down', Symbols.keyboard_arrow_down, 'Move page down', canDown ? () => unawaited(_movePage(page, 1)) : null),
              button('page-delete', Symbols.delete_outline, 'Delete page', document ? null : () => unawaited(_deletePage(page)), color: scheme.error),
            ],
          ),
        ),
      ),
    );
  }

  /// The "Pages" menu of the top bar, acting on the page in view.
  Widget _pagesMenu() => ValueListenableBuilder<bool>(valueListenable: _documentHeld, builder: (_, _, _) => _pagesMenuNow());

  Widget _pagesMenuNow() {
    final page = _visiblePage().$1;
    final document = _isDocumentPage(page);
    return PopupMenuButton<VoidCallback>(
      key: const ValueKey('pages-menu'),
      tooltip: tr('Pages'),
      icon: const Icon(Symbols.auto_stories, size: 20),
      onSelected: (action) => action(),
      itemBuilder: (_) => [
        if (_canShapePages) ...[
          PopupMenuItem(value: () => _movePage(page, -1), enabled: page > 0 && !(_isBlank && (document || _isDocumentPage(page - 1))), child: Text(tr('Move page up'))),
          PopupMenuItem(value: () => _movePage(page, 1), enabled: !(_isBlank && document) && page + 1 < _pageCount, child: Text(tr('Move page down'))),
          PopupMenuItem(key: const ValueKey('arrange-pages'), value: _arrangePages, enabled: _pageCount > 2 || (!_isBlank && _pageCount > 1), child: Text(tr('Arrange pages...'))),
          const PopupMenuDivider(),
          PopupMenuItem(value: () => _insertPage(page), enabled: !(_isBlank && document), child: Text(tr('Insert a blank page before'))),
          PopupMenuItem(value: () => _insertPage(page + 1), child: Text(tr('Insert a blank page after'))),
          if (!_isBlank) PopupMenuItem(key: const ValueKey('insert-pdf-after'), value: () => _addPdfs(at: page + 1), enabled: _canShapePages, child: Text(tr('Insert PDFs after this page...'))),
          const PopupMenuDivider(),
        ],
        if (!_isBlank && !_infinite && _pdfTable == null && _pdfFilePath != null) _media.replaceSlidesItem(null, key: const ValueKey('replace-slides'), label: tr('Replace the slides...')),
        if (_studyTools.sheet case final sheet? when !sheet.shown)
          PopupMenuItem(key: const ValueKey('use-as-sheet'), value: () => unawaited(sheet.use(_totalPages)), child: Text(tr('Use as a problem sheet'))),
        PopupMenuItem(key: const ValueKey('replay-writing'), value: _panelActions.replayWriting, child: Text(tr('Replay writing'))),
        if (_canShapePages) PopupMenuItem(value: () => _deletePage(page), enabled: !document, child: Text(tr('Delete page'))),
        if (_studyTools.cardsOn) ...[
          const PopupMenuDivider(),
          PopupMenuItem(key: const ValueKey('practise-page'), value: () => unawaited(_studyTools.practisePage(page)), child: Text(tr('Practise this page'))),
          if (_lockMode == LockMode.none) PopupMenuItem(key: const ValueKey('cards-from-note'), value: () => unawaited(_studyTools.askForCards()), child: Text(tr('Cards from definitions and formulas...'))),
        ],
      ],
    );
  }
}
