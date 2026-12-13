part of 'fixed_page_note_editor.dart';

// What the selection toolbar was last asked about (the lasso does not change while the bar is built again and again).
int _tableProbeKey = 0;
bool _tableProbeValue = false;

/// A table drawn by hand becomes a real table: the lines of the grid are found (see `ink_table.dart`), every cell's writing is read by
/// the handwriting reader, and the table is put on the page as a text box, beside the drawing or in its place, as one step to take back.
extension _EditorInkTable on _FixedPageNoteEditorState {
  /// Whether the selection holds a grid of lines (the button "Make a table" is there then). Worked out once for a selection.
  bool get _mayMakeTableFromInk {
    if (!_on(Feature.tables) || (widget.handwriting == null && widget.math == null) || _selection.length < 3 || _mode == CanvasInteractionMode.document) return false;
    final key = Object.hashAll([for (final s in _selection) s.stamp]);
    if (key != _tableProbeKey) {
      _tableProbeKey = key;
      _tableProbeValue = readInkTable(_selection).table != null;
    }
    return _tableProbeValue;
  }

  Future<void> _tableFromInk({bool vocabulary = false}) async {
    final strokes = List.of(_selection);
    final page = _selectedStrokePage;
    final messenger = ScaffoldMessenger.of(context);
    final found = readInkTable(strokes);
    final table = found.table;
    if (table == null) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr(found.problem ?? noGridProblem))));
      return;
    }
    final reader = [widget.handwriting, widget.math].whereType<InkRecognizer>().where((r) => r.status == HandwritingStatus.installed).firstOrNull;
    if (reader == null) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Reading the writing needs the handwriting model: select some writing and convert it once to download it.'))));
      return;
    }
    final replace = vocabulary ? false : await _askInkTable(table);
    if (replace == null || !mounted) return;

    // the cells are read one after the other (with what is being read in the background: one job at a time)
    final total = table.cells.expand((r) => r).where((c) => c.isNotEmpty).length;
    final done = ValueNotifier<int>(0);
    var cancelled = false;
    var busyClosed = false;
    final navigator = Navigator.of(context);
    void closeBusy() {
      if (busyClosed) return;
      busyClosed = true;
      if (navigator.mounted) navigator.pop();
    }

    unawaited(showGeneralDialog<void>(
      context: context,
      barrierDismissible: false,
      pageBuilder: (context, _, _) => PopScope(
        canPop: false,
        child: Center(
          child: PlatformAlertDialog(
            content: ValueListenableBuilder<int>(
              valueListenable: done,
              builder: (context, n, _) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    const SizedBox(width: 24, height: 24, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
                    const SizedBox(width: 16),
                    Text.verbatim(tr('Reading the table... {done} of {total} cells', {'done': n, 'total': total})),
                  ]),
                  const SizedBox(height: 8),
                  LinearProgressIndicator(value: total == 0 ? null : n / total),
                ],
              ),
            ),
            actions: [TextButton(key: const ValueKey('ink-table-cancel'), onPressed: () => cancelled = true, child: Text(tr('Cancel')))],
          ),
        ),
      ),
    ));

    final rows = <List<String>>[];
    final unread = <String>[];
    for (var r = 0; r < table.rows; r++) {
      final row = <String>[];
      for (var c = 0; c < table.columns; c++) {
        final cell = table.cells[r][c];
        var text = '';
        if (cell.isNotEmpty && !cancelled) {
          try {
            text = _ink?.lookupText(cell) ??
                await (_ink?.exclusive(() => reader.recognize(cell)) ?? reader.recognize(cell));
            if (text.trim().isNotEmpty) _ink?.remember(cell, text);
          } catch (_) {
            text = '';
          }
          if (text.trim().isEmpty) unread.add(tr('row {row}, column {column}', {'row': r + 1, 'column': c + 1}));
          done.value++;
        }
        row.add(_cellText(text));
      }
      rows.add(row);
    }
    closeBusy();
    done.dispose();
    if (cancelled || !mounted) return;
    if (vocabulary) {
      await _keepVocabulary(vocabularyFromRows(rows), page: page);
      return;
    }
    _putInkTable(table, rows, page, replace: replace);
    final notes = [
      for (final (text, params) in table.notes) tr(text, params),
      if (unread.isNotEmpty) tr('{n} cells could not be read and are left empty: {cells}', {'n': unread.length, 'cells': unread.join('; ')}),
    ];
    if (notes.isNotEmpty) messenger.showSnackBar(SnackBar(content: Text.verbatim(notes.join('\n'))));
  }

  /// One cell's text on one line (a table cell holds no line breaks); a formula the reader gave as LaTeX is set between dollars.
  String _cellText(String read) {
    final one = read.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (one.isEmpty) return '';
    final maths = !one.startsWith(r'$') && (one.contains(r'\') || RegExp(r'[\^_]\{').hasMatch(one));
    return maths ? '\$$one\$' : one;
  }

  /// Asks whether the drawing stays or goes: true to replace it, false to keep it and put the table beside it; null when cancelled.
  Future<bool?> _askInkTable(InkTable table) {
    var replace = false;
    return showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => PlatformAlertDialog(
          title: Text(tr('Make a table')),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.verbatim(tr('Found a table of {rows} rows and {columns} columns. The writing in each cell is read and the table is put on the page.', {'rows': table.rows, 'columns': table.columns})),
              for (final (text, params) in table.notes) Padding(padding: const EdgeInsets.only(top: 8), child: Text.verbatim(tr(text, params))),
              const SizedBox(height: 8),
              SwitchListTile(
                key: const ValueKey('ink-table-replace'),
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Replace my drawing with the table')),
                subtitle: Text(tr('Off: the drawing stays and the table is put beside it.')),
                value: replace,
                onChanged: (v) => setLocal(() => replace = v),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
            FilledButton(key: const ValueKey('ink-table-make'), onPressed: () => Navigator.pop(context, replace), child: Text(tr('Make the table'))),
          ],
        ),
      ),
    );
  }

  /// Puts the table of [rows] on page [page] as a text box: in the place of the drawing when [replace] (its lines and writing go), else
  /// beside it, to its right where there is room and else below it. One step to take back.
  void _putInkTable(InkTable table, List<List<String>> rows, int page, {required bool replace}) {
    final text = tableText(rows);
    final widest = [for (var c = 0; c < table.columns; c++) rows.map((r) => r[c].length).fold(0, math.max) * 8.5 + 26];
    final width = widest.fold(0.0, (a, b) => a + b).clamp(160.0, math.max(160.0, _paperWidth - 40)).toDouble();
    final b = table.bounds;
    Offset at;
    if (replace) {
      at = b.topLeft;
    } else if (b.right + 24 + width <= _paperWidth) {
      at = Offset(b.right + 24, b.top);
    } else {
      at = Offset(b.left, b.bottom + 24);
    }
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    _addTextBoxAt(page, at, initialText: text, id: id, width: width);
    final made = (_textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]).where((x) => x.id == id).firstOrNull;
    if (made == null) return;
    final gone = <(int, DrawingStroke)>[];
    setState(() {
      if (replace) {
        final list = _strokesPerPage[page] ?? <DrawingStroke>[];
        final away = {...table.ruling, ...table.writing};
        for (var i = 0; i < list.length; i++) {
          if (away.contains(list[i])) gone.add((i, list[i]));
        }
        list.removeWhere(away.contains);
      }
      _clearSelection();
      _undoStack.push(UndoStep(
        () {
          _textBoxesPerPage[page]?.remove(made);
          if (_activeSelectedBox == made) _activeSelectedBox = null;
          for (final (i, st) in gone) {
            final l = _strokesPerPage.putIfAbsent(page, () => []);
            l.insert(math.min(i, l.length), st);
          }
          _clearSelection();
        },
        () {
          final away = {for (final (_, st) in gone) st};
          _strokesPerPage[page]?.removeWhere(away.contains);
          _textBoxesPerPage.putIfAbsent(page, () => []).add(made);
        },
      ));
    });
    _scheduleSave();
  }
}
