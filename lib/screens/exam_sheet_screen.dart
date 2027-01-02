/// The exam sheet: its rules, the lines chosen for it from the course's notes (weakest places first), the typed pages with what no
/// longer fits, or the empty page written by hand with the list beside it, and printing at 100 %.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide Text;
import 'package:flutter/rendering.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../app/app_services.dart';
import '../data/learning_repository.dart';
import '../data/note_repository.dart';
import '../data/settings_repository.dart';
import '../export/exact_pdf.dart';
import '../export/file_dialogs.dart';
import '../export/image_export.dart';
import '../export/note_export_service.dart';
import '../ink/ink_grouping.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../models/editor_handles.dart';
import 'package:notation_content/models/page_format.dart';
import '../review/ai_role.dart';
import '../review/study_planner.dart';
import '../review/exam_collect.dart';
import '../review/exam_sheet.dart';
import '../review/mastery.dart';
import '../style/paper_tokens.dart';
import '../util/user_message.dart';
import '../widgets/exam_sheet_paper.dart';
import 'fixed_page_note_editor.dart';

/// Opens the exam sheet of the graded part [partId] of the course of [folderId], made from the notes [noteIds].
Future<void> openExamSheet(BuildContext context,
    {required String folderId, String? partId, required String title, required List<String> noteIds, MasteryIndex Function()? index}) async {
  final app = AppScope.maybeOf(context);
  if (app == null) return;
  final navigator = Navigator.of(context);
  final shared = app.aiRoles;
  final roles = shared ?? AiRoleRepository(SettingsRepository(app.repository.database));
  if (shared == null) await roles.load();
  final chosen = roles.roleOf(folderId);
  if (shared == null) roles.dispose();
  final repository = ExamSheetRepository(LearningRepository(app.repository.database));
  final sheet = await repository.open(folderId, partId, title);
  final log = app.mastery;
  final entries = index != null || log == null ? null : MasteryIndex.of(await app.cards?.all() ?? const [], await log.all());
  await navigator.push(MaterialPageRoute<void>(
      builder: (_) => ExamSheetScreen(repository: repository, notes: app.repository, sheetId: sheet.id, folderId: folderId, noteIds: noteIds, index: index ?? () => entries ?? MasteryIndex.empty, role: chosen)));
}

/// The exam sheet from a study plan: that of the course and exam the plan is linked to, else one of the plan's own notes.
Future<void> openExamSheetForPlan(BuildContext context, StudyPlanEntry plan, {MasteryIndex Function()? index}) async {
  final app = AppScope.maybeOf(context);
  if (app == null) return;
  final courses = app.courses;
  final course = courses?.courses.values.where((c) => c.plans.contains(plan.id)).firstOrNull;
  final noteIds = {for (final u in plan.units) if (!u.manual) u.noteId};
  if (course != null) {
    final parents = {for (final f in await app.repository.listFolders()) f.id: f.parentId};
    final ids = courses!.courses.keys.toSet();
    noteIds.addAll([for (final n in await app.repository.listNotes()) if (courseFolderOf(n.folderId, parents, ids) == course.folderId) n.id]);
  }
  final part = course == null ? null : courses!.links[plan.id]?.part;
  if (!context.mounted) return;
  await openExamSheet(context,
      folderId: course?.folderId ?? 'plan:${plan.id}', partId: part, title: tr('{name}: exam sheet', {'name': plan.name}), noteIds: noteIds.toList(), index: index);
}

class ExamSheetScreen extends StatefulWidget {
  final ExamSheetRepository repository;
  final NoteRepository notes;
  final String sheetId;

  /// Where a note to write the sheet in is made.
  final String? folderId;
  final List<String> noteIds;
  final MasteryIndex Function() index;
  final AiRole role;

  /// The page a sheet by hand is written on; null: the app's editor.
  final Widget Function(String noteId)? editor;
  final DateTime Function()? clock;

  const ExamSheetScreen(
      {super.key, required this.repository, required this.notes, required this.sheetId, this.folderId, required this.noteIds, required this.index, this.role = AiRole.youFirst, this.editor, this.clock});

  @override
  State<ExamSheetScreen> createState() => _ExamSheetScreenState();
}

class _ExamSheetScreenState extends State<ExamSheetScreen> {
  ExamSheet? _sheet;
  List<ExamCandidate> _candidates = const [];
  Map<String, String> _titles = const {};
  StreamSubscription<void>? _sub;
  final _pageKeys = [GlobalKey(), GlobalKey()];
  PackedSheet? _packed;
  bool _busy = false;

  /// What takes the last changes back, the latest last.
  final _undo = <Future<void> Function()>[];

  /// A first proposal is still to be made (a course that drafts first, a sheet with nothing on it yet).
  bool _propose = false, _loaded = false;

  /// What is wrong with the sheet written by hand, as last looked at.
  String _warning = '';

  @override
  void initState() {
    super.initState();
    _sub = widget.repository.changes.listen((_) => unawaited(_load()));
    unawaited(_start());
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final sheet = await widget.repository.load(widget.sheetId);
    if (!mounted) return;
    setState(() {
      // (another paper: the note to write on is looked at again)
      if (sheet?.rules.paper != _sheet?.rules.paper) _noteForWriting = null;
      _sheet = sheet;
    });
  }

  Future<void> _start() async {
    await _load();
    final here = [for (final id in widget.noteIds) if (id != _sheet?.handNote) id];
    final titles = {for (final n in await widget.notes.listNotes()) if (here.contains(n.id) && !n.locked) n.id: n.shownTitle};
    final found = await examCandidates(widget.notes, titles.keys, widget.index(), (widget.clock ?? DateTime.now)());
    if (!mounted) return;
    setState(() {
      _titles = titles;
      _candidates = found;
      _loaded = true;
      _propose = widget.role == AiRole.draftFirst && (_sheet?.lines.isEmpty ?? false) && !(_sheet?.rules.byHand ?? false) && found.isNotEmpty;
    });
  }

  /// The id [c] has on the sheet: that of its line when it was chosen (whatever page it was on then), else the one it would get.
  String _lineIdOf(ExamCandidate c) => _sheet?.lineOf(c.kind, c.noteId, c.text)?.id ?? ExamSheetRepository.lineId(widget.sheetId, c.kind, c.noteId, c.page, c.text);

  ExamLine _lineOf(ExamCandidate c, double order, {bool written = false}) =>
      ExamLine(id: _lineIdOf(c), kind: c.kind, term: c.term, text: c.text, noteId: c.noteId, page: c.page, order: order, written: written);

  double get _nextOrder => (_sheet?.lines.fold<double>(0, (most, l) => math.max(most, l.order)) ?? 0) + 1;

  /// Does [work] and keeps [back] to take it back with.
  Future<void> _do(Future<void> Function() work, Future<void> Function() back) async {
    _undo.add(back);
    await work();
    if (mounted) setState(() {});
  }

  Future<void> _add(ExamLine line) => _do(() => widget.repository.put(widget.sheetId, line), () => widget.repository.remove(line.id));

  Future<void> _remove(ExamLine line) => _do(() => widget.repository.remove(line.id), () => widget.repository.put(widget.sheetId, line));

  Future<void> _move(int at, int by) async {
    final lines = _sheet!.lines;
    final to = at + by;
    if (to < 0 || to >= lines.length) return;
    final a = lines[at], b = lines[to];
    // (two of the same order, as from two devices, get apart)
    final (first, second) = a.order == b.order ? (b.order + by * 0.5, a.order) : (b.order, a.order);
    await _do(() async {
      await widget.repository.setOrder(a.id, first);
      await widget.repository.setOrder(b.id, second);
    }, () async {
      await widget.repository.setOrder(a.id, a.order);
      await widget.repository.setOrder(b.id, b.order);
    });
  }

  Future<void> _setRules(SheetRules rules) {
    final old = _sheet!.rules;
    return _do(() => widget.repository.setRules(widget.sheetId, rules), () => widget.repository.setRules(widget.sheetId, old));
  }

  /// Puts on the sheet what fits of the candidates, in their order.
  Future<void> _fill(Map<String, Size> sizes) async {
    final rules = _sheet!.rules;
    final chosen = {for (final l in _sheet!.lines) l.id};
    final offered = [for (final c in _candidates) if (!chosen.contains(_lineIdOf(c))) c];
    final all = [
      for (final l in _sheet!.lines) (width: sizes[l.id]?.width ?? 0.0, height: sizes[l.id]?.height ?? 0.0),
      for (final c in offered) (width: sizes[_lineIdOf(c)]?.width ?? 0.0, height: sizes[_lineIdOf(c)]?.height ?? 0.0),
    ];
    final packed = packSheet(all, rules);
    final base = _nextOrder;
    final added = [
      for (final spot in packed.spots)
        if (spot.index >= chosen.length) _lineOf(offered[spot.index - chosen.length], base + spot.index),
    ];
    if (added.isEmpty) return;
    await _do(() async {
      for (final l in added) {
        await widget.repository.put(widget.sheetId, l);
      }
    }, () async {
      for (final l in added) {
        await widget.repository.remove(l.id);
      }
    });
  }

  void _onPacked(PackedSheet packed, Map<String, Size> sizes) {
    if (!mounted) return;
    setState(() => _packed = packed);
    if (_propose && sizes.length >= _candidates.length) {
      _propose = false;
      unawaited(_fill(sizes));
    }
    _sizes = sizes;
  }

  Map<String, Size> _sizes = const {};

  // ---- by hand

  Future<String> _handNote() async {
    final sheet = _sheet!;
    final old = sheet.handNote;
    final format = _formatOf(sheet.rules.paper);
    if (old != null) {
      // (what is loaded here may be saved again: nothing just written is to be lost)
      await _savePending(old);
      final there = await widget.notes.loadNote(old);
      if (there != null) {
        // (another paper was chosen before anything was written)
        if (there.pageFormat != format && there.strokes.values.every((s) => s.isEmpty)) {
          there.pageFormat = format;
          await widget.notes.saveNote(there);
        }
        return old;
      }
    }
    final id = await widget.notes.createNote(title: sheet.title, folderId: (widget.folderId?.startsWith('plan:') ?? true) ? null : widget.folderId);
    final data = (await widget.notes.loadNote(id))!;
    data.pageFormat = format;
    await widget.notes.saveNote(data);
    await widget.repository.setHandNote(widget.sheetId, id);
    return id;
  }

  static PageFormat _formatOf(ExamPaper paper) => switch (paper) { ExamPaper.a4 => PageFormat.a4, ExamPaper.a5 => PageFormat.a5, ExamPaper.letter => PageFormat.letter };

  /// Writes to the database what the page beside the list (or a tab the note is open in) has not saved yet: the editor saves a
  /// moment after the pen is lifted.
  Future<void> _savePending(String noteId) async {
    final beside = _editorKey.currentState;
    final there = AppScope.maybeOf(context)?.navigation.editorOf(noteId);
    for (final editor in [if (beside is NoteEditorHandle) beside as NoteEditorHandle, ?there]) {
      await editor.ready;
      await editor.saveNow();
    }
  }

  final _editorKey = GlobalKey();

  /// What of the handwriting would be hard to read on paper, or lies in the margin.
  Future<String> _checkWriting(String noteId) async {
    await _savePending(noteId);
    final data = await widget.notes.loadNote(noteId);
    final rules = _sheet!.rules;
    if (data == null) return '';
    final across = data.pageFormat.widthUnits(landscape: data.landscape);
    final down = across * data.pageFormat.aspect(landscape: data.landscape);
    final margin = rules.marginMm * across / rules.paper.widthMm;
    final inside = Rect.fromLTRB(margin, margin, across - margin, down - margin);
    var small = 0, outside = 0;
    for (final strokes in data.strokes.values) {
      final lines = [for (final line in groupIntoLines(strokes)) if (line.isNotEmpty) line.map((c) => c.bounds).reduce((a, b) => a.expandToInclude(b))];
      small += smallLines([for (final l in lines) l.height], across, rules.paper);
      outside += lines.where((l) => l.left < inside.left || l.top < inside.top || l.right > inside.right || l.bottom > inside.bottom).length;
    }
    final written = await writtenSides(NoteExportService(widget.notes), noteId, rules.sides);
    return [
      if (data.pageFormat != _formatOf(rules.paper)) tr('The page you wrote on is not {paper}: in the PDF it is scaled to fit.', {'paper': rules.paper.label}),
      if (small > 0) tr('Lines of writing smaller than 2 mm on paper: {n}. They may be too small to read.', {'n': small}),
      if (outside > 0) tr('Lines that reach into the margin: {n}.', {'n': outside}),
      if (written.more) tr('There is writing on more pages than the sheet has sides: only the first are printed.'),
    ].join(' ');
  }

  Future<void> _print() async {
    final sheet = _sheet;
    if (sheet == null || _busy) return;
    setState(() => _busy = true);
    try {
      final rules = sheet.rules;
      final pages = <Uint8List>[];
      if (rules.byHand) {
        final note = await _handNote();
        final warning = await _checkWriting(note);
        if (mounted) setState(() => _warning = warning);
        final service = NoteExportService(widget.notes);
        final written = await writtenSides(service, note, rules.sides);
        pages.addAll(await service.exportImages(note, preset: ImagePreset.print, pages: written.pages));
      } else {
        for (var side = 0; side < rules.sides; side++) {
          final boundary = _pageKeys[side].currentContext?.findRenderObject();
          if (boundary is! RenderRepaintBoundary) continue;
          // (300 dots per inch: a point is 1/72 inch)
          final image = await boundary.toImage(pixelRatio: 300 / 72);
          try {
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            if (data != null) pages.add(data.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        }
      }
      if (pages.isEmpty) return;
      final bytes = await exactPagesPdf(pages, rules.widthPt, rules.heightPt);
      final path = await saveWithDialog(dialogTitle: tr('Save as PDF'), fileName: '${sheet.title}.pdf', extension: 'pdf', bytes: bytes);
      if (path != null && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Print it at 100 % (actual size), not fitted to the page.')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(userMessage(e))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---- the screen

  @override
  Widget build(BuildContext context) {
    final sheet = _sheet;
    return Scaffold(
      appBar: AppBar(title: Text.verbatim(sheet?.title ?? tr('Exam sheet')), actions: [
        IconButton(
            key: const ValueKey('sheet-undo-change'),
            tooltip: tr('Undo'),
            icon: const Icon(Symbols.undo),
            onPressed: _undo.isEmpty ? null : () => unawaited(_undo.removeLast()().then((_) => mounted ? setState(() {}) : null))),
      ]),
      body: sheet == null || !_loaded
          ? const Center(child: CircularProgressIndicator.adaptive())
          : LayoutBuilder(builder: (context, box) => sheet.rules.byHand ? _byHand(context, sheet, box.maxWidth) : _typed(context, sheet, box.maxWidth)),
    );
  }

  String _rulesText(SheetRules r) => [
        tr(r.sides == 2 ? '{paper}, both sides' : '{paper}, one side', {'paper': r.paper.label}),
        tr('{n} mm margins', {'n': r.marginMm.round()}),
        r.byHand ? tr('written by hand') : tr('text at least {n} pt', {'n': r.minPt.round()}),
      ].join(' · ');

  Widget _head(BuildContext context, ExamSheet sheet) {
    final quiet = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SegmentedButton<bool>(
        key: const ValueKey('sheet-mode'),
        showSelectedIcon: false,
        segments: const [ButtonSegment(value: false, label: Text('Typed')), ButtonSegment(value: true, label: Text('By hand'))],
        selected: {sheet.rules.byHand},
        onSelectionChanged: (v) => unawaited(_setRules(sheet.rules.copyWith(byHand: v.single))),
      ),
      Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: Paper.gapM, children: [
        Text.verbatim(_rulesText(sheet.rules)),
        TextButton(key: const ValueKey('sheet-rules'), onPressed: () => unawaited(_editRules(sheet.rules)), child: const Text('Change the rules')),
      ]),
      Text('What your exam allows is for you to check: the app cannot know it.', style: quiet),
      const SizedBox(height: Paper.gapM),
      Wrap(spacing: Paper.gapM, runSpacing: Paper.gapM, children: [
        FilledButton(key: const ValueKey('sheet-print'), onPressed: _busy ? null : () => unawaited(_print()), child: const Text('Save as PDF')),
        if (!sheet.rules.byHand && widget.role == AiRole.draftFirst)
          OutlinedButton(key: const ValueKey('sheet-fill'), onPressed: _candidates.isEmpty ? null : () => unawaited(_fill(_sizes)), child: const Text('Fill with a proposal')),
        OutlinedButton(key: const ValueKey('sheet-own'), onPressed: () => unawaited(_writeOwn()), child: const Text('Write a line of my own')),
      ]),
      Text('Print it at 100 % (actual size), not fitted to the page.', style: quiet),
    ]);
  }

  Widget _gauge(BuildContext context, ExamSheet sheet) {
    final packed = _packed;
    if (packed == null) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final (i, f) in packed.fill.indexed)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: Paper.gapS),
          child: Row(children: [
            Text.verbatim(tr('Side {n}', {'n': i + 1})),
            const SizedBox(width: Paper.gapM),
            Expanded(child: LinearProgressIndicator(value: f, minHeight: 8)),
            const SizedBox(width: Paper.gapM),
            Text.verbatim(f == 0 ? tr('empty') : tr('{n} % full', {'n': (f * 100).round()}), key: ValueKey('sheet-fill-${i + 1}')),
          ]),
        ),
      if (packed.left.isNotEmpty)
        Text.verbatim(tr('Does not fit: {n}. They are marked in the list and are not printed.', {'n': packed.left.length}),
            key: const ValueKey('sheet-left'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
    ]);
  }

  String _place(String? noteId, int? page) {
    final title = _titles[noteId] ?? '';
    return page == null ? title : '$title, ${tr('page {n}', {'n': page + 1})}';
  }

  String _said(ExamLineKind kind, String term, String text) => term.isEmpty ? (kind == ExamLineKind.formula ? '\$$text\$' : text) : '$term: $text';

  Widget _what(ExamLineKind kind, String term, String text) =>
      examLineWidget(ExamLine(id: '', kind: kind == ExamLineKind.formula ? ExamLineKind.formula : ExamLineKind.own, text: kind == ExamLineKind.formula ? text : _said(kind, term, text)), const SheetRules(textPt: 14, columns: 1, marginMm: 40));

  /// The chosen lines (typed) and what more the notes have.
  List<Widget> _lists(BuildContext context, ExamSheet sheet) {
    final quiet = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final hand = sheet.rules.byHand;
    final left = {for (final i in _packed?.left ?? const <int>[]) if (i < sheet.lines.length) sheet.lines[i].id};
    final chosen = {for (final l in sheet.lines) l.id: l};
    final candidates = {for (final c in _candidates) _lineIdOf(c): c};
    String about(ExamCandidate c) => [_place(c.noteId, c.page), c.recall == null ? tr('Not tested yet') : tr('You remember {r} %', {'r': (c.recall! * 100).round()})].join(' · ');
    return [
      if (!hand && sheet.lines.isNotEmpty) Text('On the sheet', style: Theme.of(context).textTheme.titleSmall),
      if (!hand)
        for (final (i, l) in sheet.lines.indexed)
          ListTile(
            key: ValueKey('sheet-line-$i'),
            contentPadding: EdgeInsets.zero,
            title: _scroll(_what(l.kind, l.term, l.text)),
            subtitle: Text.verbatim([if (left.contains(l.id)) tr('Does not fit'), if (l.noteId != null) _place(l.noteId, l.page)].join(' · '),
                style: left.contains(l.id) ? TextStyle(color: Theme.of(context).colorScheme.error) : quiet),
            trailing: PopupMenuButton<String>(
              key: ValueKey('sheet-line-menu-$i'),
              onSelected: (v) => unawaited(switch (v) { 'up' => _move(i, -1), 'down' => _move(i, 1), _ => _remove(l) }),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'up', child: Text('Move up')),
                PopupMenuItem(value: 'down', child: Text('Move down')),
                PopupMenuItem(value: 'remove', child: Text('Take off the sheet')),
              ],
            ),
          ),
      const SizedBox(height: Paper.gapM),
      Text('From your notes, what you know least first', style: Theme.of(context).textTheme.titleSmall),
      if (_candidates.isEmpty) const Text('No formulas or definitions were found in the notes of this course.'),
      for (final MapEntry(key: id, value: c) in candidates.entries)
        if (hand || !chosen.containsKey(id))
          CheckboxListTile(
            key: ValueKey('sheet-pick-$id'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: hand && (chosen[id]?.written ?? false),
            onChanged: (v) {
              final old = chosen[id];
              if (!hand) {
                unawaited(_add(_lineOf(c, _nextOrder)));
              } else if (old == null) {
                unawaited(_add(_lineOf(c, _nextOrder, written: true)));
              } else {
                unawaited(_do(() => widget.repository.setWritten(id, v ?? false), () => widget.repository.setWritten(id, old.written)));
              }
            },
            title: _scroll(_what(c.kind, c.term, c.text)),
            subtitle: Text.verbatim(about(c), style: quiet),
          ),
      // (the person's own lines, to tick off too)
      if (hand)
        for (final l in sheet.lines)
          if (!candidates.containsKey(l.id))
            CheckboxListTile(
              key: ValueKey('sheet-pick-${l.id}'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: l.written,
              onChanged: (v) => unawaited(_do(() => widget.repository.setWritten(l.id, v ?? false), () => widget.repository.setWritten(l.id, l.written))),
              title: _scroll(_what(l.kind, l.term, l.text)),
            ),
    ];
  }

  static Widget _scroll(Widget child) => SingleChildScrollView(scrollDirection: Axis.horizontal, child: child);

  Widget _paper(ExamSheet sheet) => ExamSheetPaper(
        rules: sheet.rules,
        lines: sheet.lines,
        // (measured only while a proposal may be asked for)
        extra: widget.role == AiRole.draftFirst ? [for (final c in _candidates) if (!sheet.lines.any((l) => l.id == _lineIdOf(c))) _lineOf(c, 0)] : const [],
        pageKeys: _pageKeys,
        onPacked: _onPacked,
      );

  Widget _typed(BuildContext context, ExamSheet sheet, double width) {
    final panel = [_head(context, sheet), _gauge(context, sheet), const SizedBox(height: Paper.gapM), ..._lists(context, sheet)];
    if (width >= 900) {
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: SingleChildScrollView(padding: const EdgeInsets.all(Paper.gapL), child: _paper(sheet))),
        SizedBox(width: 420, child: ListView(key: const ValueKey('sheet-panel'), padding: const EdgeInsets.all(Paper.gapL), children: panel)),
      ]);
    }
    // (all of it in one column: the pages must be there to be measured and printed)
    return SingleChildScrollView(
      key: const ValueKey('sheet-panel'),
      padding: const EdgeInsets.all(Paper.gapL),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...panel, const SizedBox(height: Paper.gapL), _paper(sheet)]),
    );
  }

  Widget _byHand(BuildContext context, ExamSheet sheet, double width) {
    final head = [
      _head(context, sheet),
      if (_warning.isNotEmpty) Text.verbatim(_warning, key: const ValueKey('sheet-warning'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
    ];
    Widget list() => ListView(key: const ValueKey('sheet-panel'), padding: const EdgeInsets.all(Paper.gapL), children: [...head, ..._lists(context, _sheet!)]);
    return FutureBuilder<String>(
      future: _noteForWriting ??= _handNote(),
      builder: (context, note) {
        final id = note.data;
        if (id == null) return const Center(child: CircularProgressIndicator.adaptive());
        final page = KeyedSubtree(key: ValueKey('sheet-page-$id-${sheet.rules.paper.name}'), child: widget.editor?.call(id) ?? _editor(context, id));
        if (width >= 900) return Row(children: [Expanded(child: page), SizedBox(width: 380, child: list())]);
        return Column(children: [
          Expanded(child: page),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('sheet-list'),
              icon: const Icon(Symbols.checklist),
              label: const Text('Your list'),
              // (the list is made again in the sheet when it changes)
              onPressed: () => unawaited(showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (context) => FractionallySizedBox(
                      heightFactor: 0.8,
                      child: StreamBuilder<void>(stream: widget.repository.changes.asyncMap((_) => _load()), builder: (context, _) => list())))),
            ),
          ),
        ]);
      },
    );
  }

  Future<String>? _noteForWriting;

  Widget _editor(BuildContext context, String id) {
    final app = AppScope.maybeOf(context);
    return FixedPageNoteEditor(key: _editorKey, noteId: id, repository: widget.notes, stylus: app?.stylus, shortcuts: app?.shortcuts, features: app?.features);
  }

  Future<void> _writeOwn() async {
    var text = '';
    var heading = false;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('Write a line of my own'),
          scrollable: true,
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(key: const ValueKey('sheet-own-text'), autofocus: true, maxLines: null, onChanged: (v) => text = v, decoration: InputDecoration(helperText: tr('Formulas go between dollar signs.'))),
            CheckboxListTile(
                key: const ValueKey('sheet-own-heading'), contentPadding: EdgeInsets.zero, value: heading, onChanged: (v) => setState(() => heading = v ?? false), title: const Text('A heading')),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(key: const ValueKey('sheet-own-add'), onPressed: () => Navigator.pop(context, true), child: const Text('Add')),
          ],
        ),
      ),
    );
    if (go != true || text.trim().isEmpty || !mounted) return;
    final id = 'xs.${widget.sheetId}.${LearningRepository.newId()}';
    await _add(ExamLine(id: id, kind: heading ? ExamLineKind.heading : ExamLineKind.own, text: text.trim(), order: _nextOrder));
  }

  Future<void> _editRules(SheetRules old) async {
    var rules = old;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) {
          Widget number(String key, String label, double value, List<double> values, SheetRules Function(double v) set) => Row(children: [
                Expanded(child: Text(label)),
                DropdownButton<double>(
                  key: ValueKey(key),
                  value: values.contains(value) ? value : null,
                  hint: Text.verbatim('${value.round()}'),
                  items: [for (final v in values) DropdownMenuItem(value: v, child: Text.verbatim('${v.round()}'))],
                  onChanged: (v) => setState(() => rules = set(v ?? value)),
                ),
              ]);
          return AlertDialog(
            title: const Text('Rules of the exam'),
            scrollable: true,
            content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('What your exam allows is for you to check: the app cannot know it.'),
              const SizedBox(height: Paper.gapM),
              DropdownButton<ExamPaper>(
                key: const ValueKey('rules-paper'),
                value: rules.paper,
                items: [for (final p in ExamPaper.values) DropdownMenuItem(value: p, child: Text.verbatim(p.label))],
                onChanged: (v) => setState(() => rules = rules.copyWith(paper: v)),
              ),
              CheckboxListTile(
                  key: const ValueKey('rules-sides'), contentPadding: EdgeInsets.zero, value: rules.sides == 2, onChanged: (v) => setState(() => rules = rules.copyWith(sides: v ?? false ? 2 : 1)), title: const Text('Both sides')),
              CheckboxListTile(key: const ValueKey('rules-hand'), contentPadding: EdgeInsets.zero, value: rules.byHand, onChanged: (v) => setState(() => rules = rules.copyWith(byHand: v ?? false)), title: const Text('Only handwriting is allowed')),
              number('rules-margin', 'Margins (mm)', rules.marginMm, const [5, 10, 15, 20, 25], (v) => rules.copyWith(marginMm: v)),
              number('rules-min', 'Smallest text (pt)', rules.minPt, const [6, 7, 8, 9, 10, 11, 12], (v) => rules.copyWith(minPt: v)),
              number('rules-text', 'Text size (pt)', rules.textPt, [for (var v = rules.minPt.round(); v <= 14; v++) v.toDouble()], (v) => rules.copyWith(textPt: v)),
              number('rules-columns', 'Columns', rules.columns.toDouble(), const [1, 2, 3, 4], (v) => rules.copyWith(columns: v.round())),
              const Text('Indices and exponents in formulas are set smaller than the text.'),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
              FilledButton(key: const ValueKey('rules-save'), onPressed: () => Navigator.pop(context, true), child: const Text('Save')),
            ],
          );
        },
      ),
    );
    if (go == true && mounted) await _setRules(rules);
  }
}
