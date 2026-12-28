part of 'fixed_page_note_editor.dart';

/// Putting a corrected version of a note's slides in place of the ones it has, with everything on them going to its slide.
extension _EditorReplaceSlides on _FixedPageNoteEditorState {
  /// Why the slides cannot be replaced now; null: they can.
  String? get _replaceSlidesBlocked {
    if (_live != null) return tr('Not in a live session');
    if (_lockMode != LockMode.none && widget.locks?.isOpen(widget.noteId) == false) return tr('The note is locked');
    if (_pdfEditBusy || _isLoadingPdf) return tr('The PDF is being changed');
    if (_pdfTable == null && !pdfContentEditingSupported) return tr('Not available on this device');
    return null;
  }

  /// The menu entry that replaces file [file] of a note with several PDFs (null: the note's one PDF).
  PopupMenuItem<VoidCallback> _replaceSlidesItem(int? file, {required Key key, required String label}) {
    final blocked = _replaceSlidesBlocked;
    return PopupMenuItem(
      key: key,
      value: () => unawaited(_replaceSlides(file)),
      enabled: blocked == null,
      child: blocked == null
          ? Text.verbatim(label)
          : Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [Text.verbatim(label), Text.verbatim(blocked, style: Theme.of(context).textTheme.bodySmall)]),
    );
  }

  Future<void> _replaceSlides(int? file) async {
    if (_replaceSlidesBlocked != null || _pdfFilePath == null || (file == null) != (_pdfTable == null)) return;
    final picked = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf', 'pptx']);
    if (picked.isEmpty || !mounted) return;
    final source = await pickedPath(picked.first);
    if (source == null || !mounted || _replaceSlidesBlocked != null) return;
    final table = _pdfTable;
    if ((file == null) != (table == null) || table != null && file! >= table.files.length) return;

    setState(() => _pdfEditBusy = true);
    _endPdfInlineEdit(apply: true);
    _showPageMessage(tr('Reading the new slides...'));
    Directory? temp;
    PdfDocument? oldDoc, newDoc;
    NotePdf? fresh;
    var used = false;
    try {
      await _pdfEditWork;
      var from = source;
      if (p.extension(source).toLowerCase() == '.pptx') {
        temp = await Directory.systemTemp.createTemp('notation_slides');
        final made = await pptxToPdf(await File(source).readAsBytes(), await loadStandInFonts());
        from = p.join(temp.path, '${p.basenameWithoutExtension(source)}.pdf');
        await File(from).writeAsBytes(made.pdf);
      }
      final (copy, doc) = await _takePdfCopy(from);
      fresh = copy;
      newDoc = doc;
      final old = table != null ? table.files[file!] : NotePdf(name: _importedPdfName ?? 'document.pdf', path: _pdfFilePath!, sha256: _pdfSha256 ?? '', pages: _totalPages);
      if (copy.sha256 == old.sha256) {
        _showPageMessage(tr('That is the same file as the one in the note.'));
        return;
      }
      oldDoc = await openPdfFile(old.path);

      // which page of the note shows which page of the file
      final slideOf = <int, int>{
        for (var k = 0; k < _totalPages; k++)
          if (table == null ? !_nativePages.contains(k) && k < oldDoc.pages.length : !table.layout[k].isBlank && table.layout[k].file == file)
            k: table == null ? k : table.layout[k].page,
      };
      final before = await readSlidePages(oldDoc);
      final after = await readSlidePages(newDoc);
      // (a note's one PDF also holds the blank pages put in it: they are no slides)
      final slides = table != null ? [for (var i = 0; i < before.length; i++) i] : slideOf.values.toList();
      final matching = matchSlides([for (final i in slides) before[i]], after);
      final matched = <int, SlideMatch>{for (final (n, i) in slides.indexed) i: matching.old[n]};
      final shown = {for (final e in slideOf.entries) e.value: e.key};
      final stuff = await _pagesWithMine({for (final e in shown.entries) e.value: before[e.key].text});

      // where the marks of each page go on each slide they could go to
      final oldWords = <int, PdfPageWords>{}, newWords = <int, PdfPageWords>{};
      Future<List<Rect?>> marksOn(int i, int j) async {
        final marks = [for (final h in _highlightsPerPage[shown[i]!] ?? const <PdfHighlight>[]) h.rect];
        if (marks.isEmpty) return const [];
        final a = oldWords[i] ??= await loadPdfWords(await oldDoc!.pages[i].ensureLoaded());
        final b = newWords[j] ??= await loadPdfWords(await newDoc!.pages[j].ensureLoaded());
        return relocateMarks(marks, a, b, basePageWidth);
      }

      final rows = <ReplaceRow>[];
      for (final i in shown.keys.toList()..sort()) {
        final match = matched[i]!;
        rows.add(ReplaceRow(
          slide: i,
          match: match,
          mine: stuff.contains(shown[i]),
          lostHighlights: !match.step && match.to != null && (await marksOn(i, match.to!)).contains(null),
        ));
      }
      var otherShape = false;
      for (final r in rows) {
        final j = r.proposed;
        if (j == null) continue;
        final a = await oldDoc.pages[r.slide].ensureLoaded(), b = await newDoc.pages[j].ensureLoaded();
        if ((a.height / a.width - b.height / b.width).abs() > 0.03) otherShape = true;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      final thumbs = (oldDoc, newDoc);
      final chosen = await showReplaceSlidesDialog(
        context,
        oldName: old.name,
        newName: copy.name,
        rows: rows,
        slides: after.length,
        leftOut: {for (final e in matched.entries) if (!shown.containsKey(e.key)) ?e.value.to},
        thumbnail: (isNew, i) => PdfPageView(document: isNew ? thumbs.$2 : thumbs.$1, pageNumber: i + 1),
        warnings: [
          if (otherShape) tr('The new slides have another shape: check where your writing lands.'),
          if (pdfContentEditingSupported) tr('Changes made inside the old PDF’s own text are not in the new file.'),
        ],
      );
      if (chosen == null || !mounted) return;

      final choice = <int?>[for (var i = 0; i < before.length; i++) shown.containsKey(i) ? chosen[i] : (table == null ? null : matched[i]?.to)];
      final plan = planReplacement(count: _totalPages, slideOf: slideOf, choice: choice, stuff: stuff, slides: after.length);
      final relit = <int, List<PdfHighlight>>{};
      for (final e in slideOf.entries) {
        final j = chosen[e.value];
        if (j == null) continue;
        final at = await marksOn(e.value, j);
        if (at.isEmpty) continue;
        relit[e.key] = [
          for (final (n, h) in _highlightsPerPage[e.key]!.indexed)
            at[n] == null ? h : PdfHighlight(id: h.id, rect: at[n]!, color: h.color, commentBox: h.commentBox, author: h.author),
        ];
      }
      if (!mounted) return;
      if (table == null) {
        await _replaceOnePdf(plan, old, copy, newDoc, relit);
      } else {
        await _replaceTableFile(plan, table, file!, copy, newDoc, relit);
      }
      // (the new file, or what was made of it, is the note's now)
      used = true;
      if (table != null) newDoc = null;
      if (mounted) _tellReplaced();
    } catch (e) {
      _pdfEditMessage(e);
    } finally {
      unawaited(oldDoc?.dispose());
      unawaited(newDoc?.dispose());
      final made = fresh;
      if (!used && made != null) {
        _tableDocs.remove(made.path);
        File(made.path).delete().catchError((Object _) => File(made.path));
      }
      unawaited(temp?.delete(recursive: true).catchError((Object _) => temp!));
      if (mounted) setState(() => _pdfEditBusy = false);
    }
  }

  /// The pages of the note with something of the person's on them, or that record their learning. [texts]: what each page says.
  Future<Set<int>> _pagesWithMine(Map<int, String> texts) async {
    final db = widget.repository.database;
    final records = await pagesWithRecords(widget.repository, widget.noteId,
        cards: widget.cards ?? CardRepository(db), mastery: widget.masteryLog ?? MasteryRepository(db), texts: texts);
    final document = _documentAt;
    final out = {
      // (recordings keep their marks by stroke and text box, so they are with these)
      for (final m in [_strokesPerPage, _textBoxesPerPage, _imagesPerPage, _highlightsPerPage])
        for (final e in m.entries)
          if (e.value.isNotEmpty) e.key,
      for (final b in _bookmarks.value) b.page,
      ...records,
      if (document != null && _documentController.text.trim().isNotEmpty) document,
    };
    // (fields of a form that were filled in; a page whose fields cannot be read is kept)
    if (_forms.values.isNotEmpty) {
      for (final k in texts.keys) {
        if (out.contains(k)) continue;
        try {
          if ((await _readPageForms(k)).fields.any((f) => _forms.values.containsKey(f.key))) out.add(k);
        } catch (_) {
          out.add(k);
        }
      }
    }
    return out;
  }

  /// The bookmarks after [plan]: the old slides that stay say so.
  List<PageBookmark> _markOldSlides(List<PageBookmark> moved, SlideReplacePlan plan) {
    final byPage = {for (final b in moved) b.page: b};
    final old = tr('old slide');
    for (final k in plan.keptOld) {
      final at = plan.page(k)!;
      final label = byPage[at]?.label ?? '';
      if (label.contains(old)) continue;
      byPage[at] = PageBookmark(at, label.isEmpty ? old : '$label ($old)');
    }
    return [for (final at in byPage.keys.toList()..sort()) byPage[at]!];
  }

  /// A note with one PDF keeps one: the new file, with the pages that stay (notebook pages, old slides) copied into it.
  Future<void> _replaceOnePdf(SlideReplacePlan plan, NotePdf old, NotePdf copy, PdfDocument copyDoc, Map<int, List<PdfHighlight>> relit) async {
    var path = copy.path, sha = copy.sha256;
    final asItIs = plan.items.length == copy.pages && [for (final (n, it) in plan.items.indexed) it.slide == n].every((same) => same);
    if (!asItIs) {
      final bytes = await combinePdfFiles(NotePdfs([copy, old], [for (final it in plan.items) it.slide != null ? PdfPageRef(0, it.slide!) : PdfPageRef(1, it.page!)]));
      path = p.join(p.dirname(old.path), '${widget.noteId}-${DateTime.now().millisecondsSinceEpoch}.pdf');
      await File(path).writeAsBytes(bytes, flush: true);
      sha = await sha256OfFile(path);
    }
    final doc = await openPdfFile(path);
    if (!mounted) {
      doc.dispose();
      return;
    }
    _pdfShaped.addAll([old.path, path, copy.path]);
    _discardEditedPdfs(keep: null);
    _closePdfEditor();
    final oldName = old.name, newName = copy.name;
    final native = _moveNativePages({for (final k in _nativePages) ?plan.page(k)}, plan.page);
    _importedPdfName = newName;
    _reshapePages(
      plan.page,
      relit: relit,
      marks: (moved) => _markOldSlides(moved, plan),
      onUndo: () {
        native.undo();
        _importedPdfName = oldName;
        unawaited(_swapPdfFile(old.path, old.sha256));
      },
      onRedo: () {
        native.redo();
        _importedPdfName = newName;
        unawaited(_swapPdfFile(path, sha));
      },
    );
    _showPdf(path, sha, doc);
    if (_mode == CanvasInteractionMode.document) unawaited(_openPdfEditor());
    _scheduleSave();
  }

  /// In a note with several PDFs only file [file] changes; when old slides of it stay, the old file stays with the note for them.
  Future<void> _replaceTableFile(SlideReplacePlan plan, NotePdfs table, int file, NotePdf copy, PdfDocument copyDoc, Map<int, List<PdfHighlight>> relit) async {
    final old = table.files[file];
    final keep = plan.keptOld.isNotEmpty;
    final files = [
      for (var f = 0; f < table.files.length; f++) f == file ? copy : table.files[f],
      if (keep) NotePdf(name: tr('{name} (old slides)', {'name': old.name}), path: old.path, sha256: old.sha256, pages: old.pages),
    ];
    PdfPageRef ref(ReplaceItem it) {
      if (it.slide != null) return PdfPageRef(file, it.slide!);
      final was = table.layout[it.page!];
      return !was.isBlank && was.file == file ? PdfPageRef(files.length - 1, was.page) : was;
    }

    final next = NotePdfs(files, [for (final it in plan.items) ref(it)]);
    _tableDocs[copy.path] = copyDoc;
    final native = _moveNativePages({for (final k in _nativePages) ?plan.page(k)}, plan.page);
    _reshapePages(
      plan.page,
      relit: relit,
      marks: (moved) => _markOldSlides(moved, plan),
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
  }

  /// Says it is done, and when the note is in a study plan that the new slides are not: a plan is not changed unasked.
  void _tellReplaced() {
    final plans = [for (final plan in widget.planner?.plans ?? const <StudyPlanEntry>[]) if (plan.units.any((u) => u.noteId == widget.noteId)) plan.name];
    _showPageMessage(plans.isEmpty
        ? tr('The slides were replaced.')
        : tr('The slides were replaced. New slides are not in the study plan “{name}” yet: open it and choose “Read the note again”.', {'name': plans.first}));
  }
}
