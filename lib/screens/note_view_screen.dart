import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../data/tag_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'package:notation_content/properties/note_property.dart';
import '../properties/note_view.dart';
import '../properties/view_repository.dart';
import '../style/paper_tokens.dart';
import '../style/platform_dialog.dart';
import '../style/touch_size.dart';
import '../widgets/note_properties_strip.dart';

/// Opens a saved view of notes (a table or a kanban) as a screen of its own.
Future<void> openNoteView(BuildContext context, NoteRepository repository, NoteViewDef view, {required ValueChanged<String> onOpenNote, TagRepository? tags}) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => NoteViewScreen(view: view, repository: repository, tags: tags, onOpenNote: onOpenNote)));

/// The name of the column a view can show or sort by.
String viewColumnLabel(String key) => switch (key) {
      viewTitleKey => tr('Title'),
      viewModifiedKey => tr('Modified'),
      viewFolderKey => tr('Folder'),
      _ => key,
    };

String viewOpLabel(ViewOp op) => switch (op) {
      ViewOp.equals => tr('is'),
      ViewOp.contains => tr('contains'),
      ViewOp.before => tr('is before'),
      ViewOp.after => tr('is after'),
      ViewOp.isSet => tr('is set'),
      ViewOp.isNotSet => tr('is not set'),
    };

/// Notes as a table (columns are properties, a click on a heading sorts) or as a kanban (columns are the values of a select property; a
/// card dragged to another column sets the value). The view is saved as it is changed.
class NoteViewScreen extends StatefulWidget {
  final NoteViewDef view;
  final NoteRepository repository;
  final TagRepository? tags;
  final ValueChanged<String> onOpenNote;
  const NoteViewScreen({super.key, required this.view, required this.repository, required this.onOpenNote, this.tags});

  @override
  State<NoteViewScreen> createState() => _NoteViewScreenState();
}

class _NoteViewScreenState extends State<NoteViewScreen> {
  static const int _tablePageSize = 100;

  late NoteViewDef _view = widget.view;
  List<ViewRow> _rows = const [];
  int _visibleRows = _tablePageSize;
  Map<String, String> _folderNames = const {}, _titles = const {};
  Map<String, PropertyType> _keys = const {};
  List<FolderEntry> _folders = const [];
  List<String> _groupValues = const [];
  bool _loaded = false;
  StreamSubscription<void>? _sub;

  ViewRepository get _views => ViewRepository(widget.repository.settings);

  @override
  void initState() {
    super.initState();
    _sub = widget.repository.properties.changes.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final repo = widget.repository;
    final notes = await repo.listNotes();
    final folders = await repo.listFolders();
    final props = await repo.properties.all();
    final tagsOf = await widget.tags?.all() ?? const <String, Set<String>>{};
    final keys = await repo.properties.keys();
    final names = {for (final f in folders) f.id: f.name};
    final titles = {for (final n in notes) n.id: n.shownTitle};
    final rows = runView(_view, notes, props, folderParents: {for (final f in folders) f.id: f.parentId}, tagsOf: tagsOf, folderNames: names, noteTitles: titles);
    final group = _view.groupKey;
    final values = group == null ? const <String>[] : await repo.properties.valuesOf(group);
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _visibleRows = _tablePageSize;
      _folderNames = names;
      _titles = titles;
      _keys = keys;
      _folders = folders;
      _groupValues = values;
      _loaded = true;
    });
  }

  Future<void> _change(NoteViewDef v) async {
    _view = v;
    await _views.save(v);
    await _load();
  }

  List<String> get _columns => _view.columns.isNotEmpty ? _view.columns : _keys.keys.take(4).toList();

  String _cell(ViewRow r, String key) {
    final p = r.properties[key];
    if (p != null && !p.removed && key != viewTitleKey && key != viewModifiedKey && key != viewFolderKey) return propertyDisplay(p, _titles);
    return viewCell(r, key, folderNames: _folderNames, noteTitles: _titles);
  }

  Widget _table() {
    final cols = [viewTitleKey, ..._columns];
    final sortIndex = cols.indexOf(_view.sortKey ?? viewTitleKey);
    final shown = _rows.length <= _visibleRows ? _rows : _rows.sublist(0, _visibleRows);
    return Scrollbar(
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.metrics.axis == Axis.vertical &&
              _visibleRows < _rows.length &&
              notification.metrics.pixels >= notification.metrics.maxScrollExtent - 200) {
            setState(() {
              _visibleRows = (_visibleRows + _tablePageSize).clamp(0, _rows.length);
            });
          }
          return false;
        },
        child: SingleChildScrollView(
          key: const ValueKey('view-table-scroll'),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              key: const ValueKey('view-table'),
              sortColumnIndex: sortIndex < 0 ? null : sortIndex,
              sortAscending: !_view.sortDescending,
              columns: [
                for (final c in cols)
                  DataColumn(
                    label: Text.verbatim(viewColumnLabel(c)),
                    onSort: (_, ascending) => _change(_view.copyWith(sortKey: c, sortDescending: !ascending)),
                  ),
              ],
              rows: [
                for (final r in shown)
                  DataRow(
                    key: ValueKey('view-row-${r.note.id}'),
                    cells: [
                      for (final c in cols)
                        DataCell(
                          ConstrainedBox(constraints: const BoxConstraints(maxWidth: 260), child: Text.verbatim(_cell(r, c), maxLines: 1, overflow: TextOverflow.ellipsis)),
                          onTap: c == viewTitleKey ? () => widget.onOpenNote(r.note.id) : null,
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// A card dropped on a column of the kanban sets the property of the note to that column's value ('' takes it away).
  Future<void> _drop(ViewRow row, String value) async {
    final key = _view.groupKey;
    if (key == null || kanbanColumnOf(row, key) == value) return;
    final props = widget.repository.properties;
    if (value.isEmpty) {
      await props.remove(row.note.id, key);
    } else {
      final type = row.properties[key]?.type == PropertyType.multiSelect ? PropertyType.multiSelect : (_keys[key] == PropertyType.multiSelect ? PropertyType.multiSelect : PropertyType.select);
      await props.set(row.note.id, key, type, type == PropertyType.multiSelect ? encodePropertyList([value]) : value);
    }
  }

  Widget _kanban() {
    final key = _view.groupKey;
    if (key == null) {
      return Center(child: Padding(padding: const EdgeInsets.all(Paper.gapL), child: Text('Choose a select property to group by (the edit button).')));
    }
    final columns = kanbanColumns(_rows, key, extra: _groupValues);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final finger = fingerFriendly(context);
    Widget card(ViewRow r) {
      final face = Container(
        width: 220,
        padding: const EdgeInsets.all(Paper.gapM),
        decoration: BoxDecoration(color: scheme.surface, border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(Paper.radius)),
        child: Text.verbatim(r.note.shownTitle, maxLines: 2, overflow: TextOverflow.ellipsis),
      );
      final tile = Padding(
        padding: const EdgeInsets.only(bottom: Paper.gapS),
        child: InkWell(key: ValueKey('kanban-open-${r.note.id}'), onTap: () => widget.onOpenNote(r.note.id), child: face),
      );
      final feedback = Material(color: scheme.surface, child: face);
      final ghost = Opacity(opacity: 0.4, child: tile);
      return finger
          ? LongPressDraggable<ViewRow>(key: ValueKey('kanban-card-${r.note.id}'), data: r, feedback: feedback, childWhenDragging: ghost, child: tile)
          : Draggable<ViewRow>(key: ValueKey('kanban-card-${r.note.id}'), data: r, feedback: feedback, childWhenDragging: ghost, child: tile);
    }

    return SingleChildScrollView(
      key: const ValueKey('view-kanban-scroll'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.all(Paper.gapM),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final value in columns)
          DragTarget<ViewRow>(
            key: ValueKey('kanban-column-$value'),
            onWillAcceptWithDetails: (d) => kanbanColumnOf(d.data, key) != value,
            onAcceptWithDetails: (d) => _drop(d.data, value),
            builder: (context, candidate, _) {
              final inColumn = [for (final r in _rows) if (kanbanColumnOf(r, key) == value) r];
              return Container(
                width: 244,
                margin: const EdgeInsetsDirectional.only(end: Paper.gapM),
                padding: const EdgeInsets.all(Paper.gapM),
                decoration: BoxDecoration(
                  border: Border.all(color: candidate.isNotEmpty ? scheme.primary : scheme.outlineVariant),
                  borderRadius: BorderRadius.circular(Paper.radiusPage),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: Paper.gapM),
                    child: Text.verbatim(value.isEmpty ? tr('No value') : '$value  ${inColumn.length}', style: text.titleSmall),
                  ),
                  for (final r in inColumn) card(r),
                  SizedBox(height: inColumn.isEmpty ? 48 : 0),
                ]),
              );
            },
          ),
      ]),
    );
  }

  Future<void> _edit() async {
    final result = await showDialog<NoteViewDef>(
      context: context,
      builder: (_) => _ViewEditor(view: _view, keys: _keys, folders: _folders),
    );
    if (result != null) await _change(result);
  }

  Future<void> _delete() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => PlatformAlertDialog(
        title: Text('Delete this view?'),
        content: Text('The notes stay as they are; only the saved view is removed.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('view-delete-confirm'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (sure != true) return;
    await _views.delete(_view.id);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text.verbatim(_view.name),
        actions: [
          IconButton(
            key: const ValueKey('view-kind'),
            tooltip: tr(_view.kind == ViewKind.table ? 'Show as a kanban' : 'Show as a table'),
            icon: Icon(_view.kind == ViewKind.table ? Symbols.view_kanban : Symbols.table),
            onPressed: () => _change(_view.copyWith(kind: _view.kind == ViewKind.table ? ViewKind.kanban : ViewKind.table)),
          ),
          IconButton(key: const ValueKey('view-edit'), tooltip: tr('Edit this view'), icon: const Icon(Symbols.tune), onPressed: _edit),
          IconButton(key: const ValueKey('view-delete'), tooltip: tr('Delete this view'), icon: const Icon(Symbols.delete_outline), onPressed: _delete),
        ],
      ),
      body: !_loaded
          ? const SizedBox.shrink()
          : _rows.isEmpty && _view.kind == ViewKind.table
              ? Center(child: Text('No note matches this view.'))
              : _view.kind == ViewKind.table
                  ? _table()
                  : _kanban(),
    );
  }
}

/// Edits what a view shows: its name, folder, tags, conditions, columns, sort and (for a kanban) the property it groups by.
class _ViewEditor extends StatefulWidget {
  final NoteViewDef view;
  final Map<String, PropertyType> keys;
  final List<FolderEntry> folders;
  const _ViewEditor({required this.view, required this.keys, required this.folders});

  @override
  State<_ViewEditor> createState() => _ViewEditorState();
}

class _ViewEditorState extends State<_ViewEditor> {
  late final _name = TextEditingController(text: widget.view.name);
  late final _tags = TextEditingController(text: widget.view.tags.join(', '));
  late String? _folder = widget.view.folderId;
  late bool _sub = widget.view.subfolders;
  late final List<ViewCondition> _conditions = [...widget.view.conditions];
  late final Set<String> _columns = {...widget.view.columns};
  late String? _sort = widget.view.sortKey;
  late bool _desc = widget.view.sortDescending;
  late String? _group = widget.view.groupKey;
  final _values = <int, TextEditingController>{};

  List<String> get _allKeys => [viewTitleKey, viewModifiedKey, viewFolderKey, ...widget.keys.keys];

  @override
  void dispose() {
    _name.dispose();
    _tags.dispose();
    for (final c in _values.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _valueOf(int i) => _values.putIfAbsent(i, () => TextEditingController(text: _conditions[i].value));

  @override
  Widget build(BuildContext context) {
    final folderIds = {for (final f in widget.folders) f.id};
    return PlatformAlertDialog(
      title: Text('Edit this view'),
      scrollable: true,
      content: SizedBox(
        width: 460,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(key: const ValueKey('view-name'), controller: _name, decoration: InputDecoration(labelText: tr('Name'))),
          const SizedBox(height: Paper.gapM),
          DropdownButtonFormField<String?>(
            initialValue: folderIds.contains(_folder) ? _folder : null,
            decoration: InputDecoration(labelText: tr('Folder')),
            items: [
              DropdownMenuItem<String?>(value: null, child: Text('All notes')),
              for (final f in widget.folders) DropdownMenuItem<String?>(value: f.id, child: Text.verbatim(f.name)),
            ],
            onChanged: (v) => setState(() => _folder = v),
          ),
          if (_folder != null) SwitchListTile(contentPadding: EdgeInsets.zero, title: Text('With the folders in it'), value: _sub, onChanged: (v) => setState(() => _sub = v)),
          TextField(controller: _tags, decoration: InputDecoration(labelText: tr('Tags'), helperText: tr('Separate the tags with commas'))),
          const SizedBox(height: Paper.gapM),
          Text('Conditions', style: Theme.of(context).textTheme.titleSmall),
          for (final (i, c) in _conditions.indexed)
            Row(key: ValueKey('view-condition-$i'), children: [
              Expanded(
                flex: 3,
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: _allKeys.contains(c.key) ? c.key : null,
                  hint: Text.verbatim(c.key),
                  items: [for (final k in _allKeys) DropdownMenuItem(value: k, child: Text.verbatim(viewColumnLabel(k), overflow: TextOverflow.ellipsis))],
                  onChanged: (k) => setState(() => _conditions[i] = ViewCondition(k ?? c.key, c.op, c.value)),
                ),
              ),
              const SizedBox(width: Paper.gapS),
              Expanded(
                flex: 3,
                child: DropdownButton<ViewOp>(
                  isExpanded: true,
                  value: c.op,
                  items: [for (final o in ViewOp.values) DropdownMenuItem(value: o, child: Text.verbatim(viewOpLabel(o), overflow: TextOverflow.ellipsis))],
                  onChanged: (o) => setState(() => _conditions[i] = ViewCondition(c.key, o ?? c.op, c.value)),
                ),
              ),
              const SizedBox(width: Paper.gapS),
              Expanded(
                flex: 3,
                child: c.op == ViewOp.isSet || c.op == ViewOp.isNotSet
                    ? const SizedBox.shrink()
                    : TextField(controller: _valueOf(i), onChanged: (v) => _conditions[i] = ViewCondition(_conditions[i].key, _conditions[i].op, v)),
              ),
              IconButton(
                tooltip: tr('Remove'),
                icon: const Icon(Symbols.close, size: 18),
                onPressed: () => setState(() {
                  _conditions.removeAt(i);
                  for (final c in _values.values) {
                    c.dispose();
                  }
                  _values.clear();
                }),
              ),
            ]),
          TextButton.icon(
            key: const ValueKey('view-add-condition'),
            icon: const Icon(Symbols.add, size: 16),
            label: Text('Add a condition'),
            onPressed: () => setState(() => _conditions.add(ViewCondition(widget.keys.keys.firstOrNull ?? viewTitleKey, ViewOp.isSet))),
          ),
          const SizedBox(height: Paper.gapM),
          Text('Columns', style: Theme.of(context).textTheme.titleSmall),
          Wrap(spacing: Paper.gapS, children: [
            for (final k in [viewModifiedKey, viewFolderKey, ...widget.keys.keys])
              FilterChip(
                key: ValueKey('view-column-$k'),
                label: Text.verbatim(viewColumnLabel(k)),
                selected: _columns.contains(k),
                onSelected: (on) => setState(() => on ? _columns.add(k) : _columns.remove(k)),
              ),
          ]),
          const SizedBox(height: Paper.gapM),
          DropdownButtonFormField<String?>(
            initialValue: _allKeys.contains(_sort) ? _sort : null,
            decoration: InputDecoration(labelText: tr('Sort by')),
            items: [for (final k in _allKeys) DropdownMenuItem<String?>(value: k, child: Text.verbatim(viewColumnLabel(k)))],
            onChanged: (v) => setState(() => _sort = v),
          ),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: Text('Descending'), value: _desc, onChanged: (v) => setState(() => _desc = v)),
          DropdownButtonFormField<String?>(
            key: const ValueKey('view-group'),
            initialValue: widget.keys.containsKey(_group) ? _group : null,
            decoration: InputDecoration(labelText: tr('Kanban columns from')),
            items: [for (final k in widget.keys.keys) DropdownMenuItem<String?>(value: k, child: Text.verbatim(k))],
            onChanged: (v) => setState(() => _group = v),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const ValueKey('view-save'),
          onPressed: () => Navigator.pop(
            context,
            widget.view.copyWith(
              name: _name.text.trim().isEmpty ? widget.view.name : _name.text.trim(),
              folderId: _folder,
              subfolders: _sub,
              tags: [for (final t in _tags.text.split(',')) if (t.trim().isNotEmpty) t.trim()],
              conditions: _conditions,
              columns: _columns.toList(),
              sortKey: _sort,
              sortDescending: _desc,
              groupKey: _group,
            ),
          ),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
