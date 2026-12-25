part of 'history_panel.dart';

/// One entry of the review: a thing, or a word or line of handwriting, that is taken or left as one.
class _ReviewItem {
  final List<MergeChange> changes;
  final int page;
  final Rect? bounds;

  _ReviewItem(this.changes, this.page, this.bounds);

  MergeChange get first => changes.first;
  bool get conflict => first.conflict;
  Iterable<String> get keys => changes.map((c) => c.key);
}

/// The rectangle a thing takes on its page, from its data.
Rect? _boundsOf(MergeChange c) {
  final d = c.theirs ?? c.base;
  if (d == null) return null;
  double n(String k) => (d[k] as num?)?.toDouble() ?? 0;
  switch (c.kind) {
    case ElementKind.stroke:
      final points = decodePoints(base64Decode(d['pts'] as String));
      if (points.isEmpty) return null;
      var box = Rect.fromPoints(points.first, points.first);
      for (final p in points) {
        box = box.expandToInclude(Rect.fromPoints(p, p));
      }
      return box.inflate(n('w') / 2 + 2);
    case ElementKind.box:
      return Rect.fromLTWH(n('x'), n('y'), n('w'), n('h') < 40 ? 40 : n('h'));
    case ElementKind.image:
      return Rect.fromLTWH(n('x'), n('y'), n('w'), n('h'));
    case ElementKind.mark:
      return Rect.fromLTRB(n('l'), n('t'), n('r'), n('b'));
    case ElementKind.note || ElementKind.field || ElementKind.look:
      return null;
  }
}

/// The changes as the review offers them: conflicts first, then by page; strokes that are one word or line together.
List<_ReviewItem> _itemsOf(List<MergeChange> changes) {
  Rect? around(List<MergeChange> group) {
    Rect? out;
    for (final c in group) {
      final b = _boundsOf(c);
      if (b != null) out = out == null ? b : out.expandToInclude(b);
    }
    return out;
  }

  final items = <_ReviewItem>[];
  final ink = <(int, MergeChangeType, bool), Map<String, MergeChange>>{};
  for (final c in changes) {
    if (c.kind == ElementKind.stroke) {
      (ink[(c.page, c.type, c.conflict)] ??= {})[c.id] = c;
    } else {
      items.add(_ReviewItem([c], c.page, _boundsOf(c)));
    }
  }
  for (final e in ink.entries) {
    final (page, _, _) = e.key;
    final left = {...e.value};
    final strokes = [
      for (final c in left.values)
        if (c.theirs ?? c.base case final d?)
          DrawingStroke(id: c.id, color: Color((d['c'] as num).toInt()), width: (d['w'] as num).toDouble(), points: decodePoints(base64Decode(d['pts'] as String))),
    ];
    for (final cluster in clusterStrokes(page, strokes)) {
      final group = [for (final s in cluster.strokes) ?left.remove(s.id)];
      if (group.isNotEmpty) items.add(_ReviewItem(group, page, around(group)));
    }
    // (what is not writing, such as a long line, is taken one by one)
    items.addAll([for (final c in left.values) _ReviewItem([c], page, _boundsOf(c))]);
  }
  int rank(_ReviewItem i) => i.conflict ? 0 : 1;
  items.sort((a, b) {
    var c = rank(a) - rank(b);
    if (c == 0) c = a.page - b.page;
    if (c == 0) c = ((a.bounds?.top ?? 0) - (b.bounds?.top ?? 0)).sign.toInt();
    return c;
  });
  return items;
}

String _itemTitle(_ReviewItem item) {
  final c = item.first;
  final what = switch (c.kind) {
    ElementKind.stroke => trCount(item.changes.length, '1 drawing', '{n} drawings'),
    ElementKind.box => trCount(1, '1 text box', '{n} text boxes'),
    ElementKind.image => trCount(1, '1 picture', '{n} pictures'),
    ElementKind.mark => trCount(1, '1 highlight', '{n} highlights'),
    ElementKind.field => tr('Form field'),
    ElementKind.look => tr('Handwriting shown as text'),
    ElementKind.note => switch (c.id) { 'title' => tr('Title'), 'doc' => tr('Written text'), _ => tr('Page settings') },
  };
  final type = switch (c.type) { MergeChangeType.added => tr('Added'), MergeChangeType.removed => tr('Removed'), MergeChangeType.changed => tr('Changed') };
  return '$type: $what';
}

/// A copy of [note] with [ops] applied, with the files its pages need. The note itself is not touched.
@visibleForTesting
Future<ParsedNoteFile> previewOf(NoteData note, List<CollabOp> ops, [PdfPagesChange? pages]) async {
  Future<Uint8List?> read(String? path) async {
    if (path == null) return null;
    try {
      return await File(path).readAsBytes();
    } catch (_) {
      return null;
    }
  }

  final images = <String, ({Uint8List bytes, String extension})>{};
  for (final m in note.images.values.expand((l) => l)) {
    final bytes = await read(m.path);
    if (bytes != null) images[m.id] = (bytes: bytes, extension: m.path.split('.').last);
  }
  final pdf = await read(note.pdfPath);
  final more = <Uint8List>[for (var i = 1; i < (note.pdfs?.files.length ?? 0); i++) await read(note.pdfs!.files[i].path) ?? Uint8List(0)];
  // (written and read back: applying changes moves the lines it is given, and these are the editor's own. The files stand in as one
  // byte each: without any, the pictures and the PDF would be left out, and the real ones are handed over below)
  final stand = Uint8List(1);
  final copy = decodeNoteFile(encodeNoteFile(NoteFileParts(note,
      pdf: pdf == null ? null : stand,
      morePdfs: [for (final _ in more) stand],
      images: {for (final m in note.images.values.expand((l) => l)) m.id: stand})));
  final raw = Replica('preview');
  for (final op in ops) {
    raw.apply(copy.note, op,
        ownPictures: true,
        makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
        saveImage: (id, bytes, extension) {
          images[id] = (bytes: bytes, extension: extension);
          return id;
        },
        onNoteField: (f, d) => Replica.applyNoteField(copy.note, f, d));
  }
  if (pages == null) return ParsedNoteFile(copy.note, pdf: pdf, morePdfs: more, images: images);
  // (the pages as they would be: the files are only looked at, so they have no places of their own)
  final files = [for (final (i, f) in pages.files.indexed) NotePdf(name: f.name, path: 'preview-$i', sha256: f.sha256, pages: f.pages)];
  copy.note
    ..pdfName = files.first.name
    ..pdfPath = files.first.path
    ..pdfSha256 = files.first.sha256
    ..pdfPageCount = pages.layout.length
    ..pdfs = pages.isSingle ? null : NotePdfs(files, pages.layout);
  return ParsedNoteFile(copy.note, pdf: pages.files.first.bytes, morePdfs: [for (final f in pages.files.skip(1)) f.bytes], images: images);
}

/// What a merge, cherry-pick or revert would do, to look at and choose from before it is done. Comes back with what was chosen
/// ([only] null: everything), or with nothing if it was closed.
class _ReviewPage extends StatefulWidget {
  final String title;
  final PreparedMerge prepared;
  final Future<NoteData> Function() current;

  const _ReviewPage({required this.title, required this.prepared, required this.current});

  @override
  State<_ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<_ReviewPage> {
  NoteData? _current;
  List<_ReviewItem> _items = const [];

  /// What the version does to the pages of the PDF, taken or left as one; null: nothing.
  PageMergeResult? _pageMerge;
  final Set<String> _left = {};
  final Map<String, MergeSide> _choices = {};
  ParsedNoteFile? _preview;
  Future<ParsedNoteFile>? _before;
  MergeResult? _result;
  VersionDiff? _diff, _diffBefore;
  bool _after = true;
  int _turn = 0;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      _current = await widget.current();
      final all = widget.prepared.run(_current!);
      _items = _itemsOf(all.changes);
      _pageMerge = all.pages;
      await _update();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// What is picked: null for all there is.
  Set<String>? get _only => _left.isEmpty ? null : {for (final i in _items) ...i.keys, if (_pageMerge != null) PreparedMerge.pagesKey}.difference(_left);

  Future<void> _update() async {
    final current = _current;
    if (current == null) return;
    final turn = ++_turn;
    try {
      final result = widget.prepared.run(current, only: _only, choices: _choices);
      final preview = await previewOf(current, result.ops, widget.prepared.pagesChange(current, result));
      if (!mounted || turn != _turn) return;
      setState(() {
        _result = result;
        _preview = preview;
        _diff = VersionDiff.between(_onPagesBy(current, result.pages?.map.ours), preview.note);
        // ("Before" shows the pages as they are now: what changes is marked there by those numbers)
        final back = result.pages == null ? null : {for (final e in result.pages!.map.ours.entries) if (e.value >= 0) e.value: e.key};
        _diffBefore = back == null ? _diff : VersionDiff.between(current, _onPagesBy(preview.note, back, dropOthers: true));
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// [note] with what is on its pages moved as [map] says (a page it has no place for keeps its number, or is left out with
  /// [dropOthers]), so that a page that only moved is not marked as changed.
  NoteData _onPagesBy(NoteData note, Map<int, int>? map, {bool dropOthers = false}) {
    if (map == null) return note;
    int to(int page) => map[page] ?? (dropOthers ? -1 : page);
    Map<int, List<T>> moved<T>(Map<int, List<T>> from) => {for (final e in from.entries) if (to(e.key) >= 0) to(e.key): e.value};
    return NoteData(id: note.id, title: note.title, documentText: note.documentText)
      ..formValues = note.formValues
      ..inkLooks = note.inkLooks
      ..layers = note.layers
      ..strokes = moved(note.strokes)
      ..textBoxes = moved(note.textBoxes)
      ..images = moved(note.images)
      ..highlights = moved(note.highlights);
  }

  void _take(_ReviewItem item, bool take) {
    setState(() => take ? _left.removeAll(item.keys) : _left.addAll(item.keys));
    _update();
  }

  void _choose(_ReviewItem item, MergeSide? side) {
    setState(() {
      for (final k in item.keys) {
        if (side == null) {
          _choices.remove(k);
        } else {
          _choices[k] = side;
        }
      }
      _left.removeAll(item.keys);
    });
    _update();
  }

  void _tapped(int page, Offset at) {
    // (an item's page is the one in the result of taking all; what is on screen is numbered for what is picked now, or as before)
    final merged = _after ? page : (_result?.pages?.map.ours[page] ?? page);
    final now = {for (final c in _result?.changes ?? const <MergeChange>[]) c.key: c.page};
    final hit = _items.where((i) => (now[i.first.key] ?? i.page) == merged && (i.bounds?.inflate(8).contains(at) ?? false)).firstOrNull;
    if (hit != null && !hit.conflict) _take(hit, _left.contains(hit.first.key));
  }

  /// The one entry for the pages of the PDF.
  Widget _pagesItem(BuildContext context, PageMergeResult merge) {
    final parts = [
      if (merge.added > 0) trCount(merge.added, '1 page added', '{n} pages added'),
      if (merge.removed > 0) trCount(merge.removed, '1 page removed', '{n} pages removed'),
      if (merge.moved > 0) trCount(merge.moved, '1 page moved', '{n} pages moved'),
      if (merge.edited > 0) trCount(merge.edited, '1 page edited', '{n} pages edited'),
    ];
    final taken = !_left.contains(PreparedMerge.pagesKey);
    final conflict = _result?.pages?.conflict ?? (merge.conflict);
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      CheckboxListTile(
        key: const ValueKey('review-pdf-pages'),
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        value: taken,
        title: const Text('PDF pages'),
        subtitle: Text.verbatim(parts.isEmpty ? tr('Your pages stay as they are') : parts.join(', ')),
        onChanged: (v) {
          setState(() => v == true ? _left.remove(PreparedMerge.pagesKey) : _left.add(PreparedMerge.pagesKey));
          _update();
        },
      ),
      if (taken && conflict)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Both changed the pages: choose whose way', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: 4),
            SegmentedButton<MergeSide>(
              key: const ValueKey('review-pdf-conflict'),
              showSelectedIcon: false,
              emptySelectionAllowed: true,
              segments: const [ButtonSegment(value: MergeSide.ours, label: Text('Keep mine')), ButtonSegment(value: MergeSide.theirs, label: Text('Take theirs'))],
              selected: {?_choices[PreparedMerge.pagesKey]},
              onSelectionChanged: (s) {
                setState(() {
                  if (s.isEmpty) {
                    _choices.remove(PreparedMerge.pagesKey);
                  } else {
                    _choices[PreparedMerge.pagesKey] = s.first;
                  }
                });
                _update();
              },
            ),
          ]),
        ),
    ]);
  }

  Widget _list(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final conflicts = _items.where((i) => i.conflict).length;
    final pages = _pageMerge;
    if (_items.isEmpty && pages == null) {
      return Center(child: Padding(padding: const EdgeInsets.all(16), child: Text('Nothing to take: the note has all of it already.', textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant))));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (pages != null) _pagesItem(context, pages),
      if (conflicts > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Text.verbatim(tr('{n} changed on both sides: choose', {'n': conflicts}), key: const ValueKey('review-conflicts'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.error)),
        ),
      Expanded(
        child: ListView.builder(
          itemCount: _items.length,
          itemBuilder: (context, i) {
            final item = _items[i];
            final subtitle = item.first.kind == ElementKind.note || item.first.kind == ElementKind.field ? null : Text.verbatim(tr('Page {n}', {'n': item.page + 1}));
            if (!item.conflict) {
              return CheckboxListTile(
                key: ValueKey('review-item-${item.first.key}'),
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                value: !_left.contains(item.first.key),
                title: Text.verbatim(_itemTitle(item)),
                subtitle: subtitle,
                onChanged: (v) => _take(item, v ?? false),
              );
            }
            final chosen = _choices[item.first.key];
            final canKeepBoth = item.first.kind != ElementKind.field && (item.first.kind != ElementKind.note || item.first.id == 'doc');
            return ListTile(
              key: ValueKey('review-conflict-${item.first.key}'),
              dense: true,
              title: Text.verbatim(_itemTitle(item), style: TextStyle(color: scheme.error)),
              subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ?subtitle,
                const SizedBox(height: 4),
                SegmentedButton<MergeSide>(
                  showSelectedIcon: false,
                  emptySelectionAllowed: true, // (nothing is chosen for you: applying waits until you have)
                  segments: [
                    const ButtonSegment(value: MergeSide.ours, label: Text('Keep mine')),
                    const ButtonSegment(value: MergeSide.theirs, label: Text('Take theirs')),
                    if (canKeepBoth) const ButtonSegment(value: MergeSide.both, label: Text('Keep both')),
                  ],
                  selected: {?chosen},
                  onSelectionChanged: (s) => _choose(item, s.firstOrNull),
                ),
              ]),
            );
          },
        ),
      ),
    ]);
  }

  Widget _pages(BuildContext context) {
    final preview = _preview, current = _current;
    if (preview == null || current == null) return const Center(child: CircularProgressIndicator.adaptive());
    return Column(children: [
      Padding(
        padding: const EdgeInsets.all(8),
        child: SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [ButtonSegment(value: false, label: Text('Before')), ButtonSegment(value: true, label: Text('After'))],
          selected: {_after},
          onSelectionChanged: (s) => setState(() => _after = s.first),
        ),
      ),
      Expanded(
        child: FutureBuilder<ParsedNoteFile>(
          key: ValueKey('review-pages-$_turn-$_after'),
          future: _after ? Future.value(preview) : (_before ??= previewOf(current, const [])),
          builder: (context, snap) => snap.data == null
              ? const SizedBox.shrink()
              : NotePagesView(key: ValueKey(snap.data), file: snap.data!, diff: _after ? _diff : _diffBefore, newer: _after, onTapPage: _tapped),
        ),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final count = (_result?.ops.length ?? 0) + ((_result?.changesPages ?? false) ? 1 : 0);
    final settled = (_result?.conflicts.every((c) => _choices.containsKey(c.key)) ?? false) &&
        !(_result?.pages?.conflict == true && !_choices.containsKey(PreparedMerge.pagesKey));
    return Scaffold(
      key: const ValueKey('history-review'),
      appBar: AppBar(
        title: Text.verbatim(widget.title),
        actions: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 12),
            child: FilledButton(
              key: const ValueKey('review-apply'),
              onPressed: !settled || (count == 0 && _left.isNotEmpty) ? null : () => Navigator.pop(context, (only: _only, choices: _choices)),
              child: const Text('Apply'),
            ),
          ),
        ],
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text.verbatim(_error is StateError ? (_error as StateError).message : userMessage(_error!))))
          : LayoutBuilder(
              builder: (context, box) => box.maxWidth >= 700
                  ? Row(children: [SizedBox(width: 320, child: _list(context)), const VerticalDivider(width: 1), Expanded(child: _pages(context))])
                  : Column(children: [Expanded(flex: 3, child: _pages(context)), const Divider(height: 1), Expanded(flex: 2, child: _list(context))]),
            ),
    );
  }
}
