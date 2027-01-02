import 'dart:convert';

import 'package:notation_content/data/note_data.dart';
import '../tags/tag_names.dart';
import 'package:notation_content/properties/note_property.dart';

/// How a saved view shows its notes.
enum ViewKind { table, kanban }

/// The columns a view can show besides the properties: the note's own title and times, as `@title`, `@modified` and `@folder`.
const viewTitleKey = '@title';
const viewModifiedKey = '@modified';
const viewFolderKey = '@folder';

/// What a condition asks of a property.
enum ViewOp { equals, contains, before, after, isSet, isNotSet }

/// "[key] [op] [value]": a note passes when its property of that key does. A property the note does not have is "not set": it passes only
/// [ViewOp.isNotSet].
class ViewCondition {
  final String key;
  final ViewOp op;
  final String value;
  const ViewCondition(this.key, this.op, [this.value = '']);

  Map<String, Object?> toJson() => {'key': key, 'op': op.name, if (value.isNotEmpty) 'value': value};

  static ViewCondition? fromJson(Object? j) {
    if (j is! Map || j['key'] is! String) return null;
    final op = ViewOp.values.where((o) => o.name == j['op']).firstOrNull;
    if (op == null) return null;
    return ViewCondition(j['key'] as String, op, j['value'] is String ? j['value'] as String : '');
  }

  @override
  bool operator ==(Object other) => other is ViewCondition && other.key == key && other.op == op && other.value == value;

  @override
  int get hashCode => Object.hash(key, op, value);
}

/// A saved view of the notes: which notes (a folder with what is in it, tags, conditions on properties), how they are shown (a table
/// with chosen columns and a sort, or a kanban grouped by a select property).
class NoteViewDef {
  final String id;
  final String name;
  final ViewKind kind;

  /// The folder whose notes are shown (null: all notes); with [subfolders] the folders in it too.
  final String? folderId;
  final bool subfolders;

  /// Only notes with one of these tags (or a tag nested under it); empty: any.
  final List<String> tags;
  final List<ViewCondition> conditions;

  /// Table: the property keys shown as columns, in order (the title is always the first column).
  final List<String> columns;
  final String? sortKey;
  final bool sortDescending;

  /// Kanban: the property whose values make the columns.
  final String? groupKey;

  const NoteViewDef({
    required this.id,
    required this.name,
    this.kind = ViewKind.table,
    this.folderId,
    this.subfolders = true,
    this.tags = const [],
    this.conditions = const [],
    this.columns = const [],
    this.sortKey,
    this.sortDescending = false,
    this.groupKey,
  });

  NoteViewDef copyWith({
    String? name,
    ViewKind? kind,
    Object? folderId = _keep,
    bool? subfolders,
    List<String>? tags,
    List<ViewCondition>? conditions,
    List<String>? columns,
    Object? sortKey = _keep,
    bool? sortDescending,
    Object? groupKey = _keep,
  }) =>
      NoteViewDef(
        id: id,
        name: name ?? this.name,
        kind: kind ?? this.kind,
        folderId: identical(folderId, _keep) ? this.folderId : folderId as String?,
        subfolders: subfolders ?? this.subfolders,
        tags: tags ?? this.tags,
        conditions: conditions ?? this.conditions,
        columns: columns ?? this.columns,
        sortKey: identical(sortKey, _keep) ? this.sortKey : sortKey as String?,
        sortDescending: sortDescending ?? this.sortDescending,
        groupKey: identical(groupKey, _keep) ? this.groupKey : groupKey as String?,
      );

  static const _keep = Object();

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.name,
        if (folderId != null) 'folder': folderId,
        'subfolders': subfolders,
        if (tags.isNotEmpty) 'tags': tags,
        if (conditions.isNotEmpty) 'where': [for (final c in conditions) c.toJson()],
        if (columns.isNotEmpty) 'columns': columns,
        if (sortKey != null) 'sort': sortKey,
        if (sortDescending) 'desc': true,
        if (groupKey != null) 'group': groupKey,
      };

  String encode() => jsonEncode(toJson());

  static NoteViewDef? decode(String text) {
    try {
      return fromJson(jsonDecode(text));
    } catch (_) {
      return null;
    }
  }

  static NoteViewDef? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String || j['name'] is! String) return null;
    List<String> strings(Object? v) => [for (final e in v is List ? v : const []) if (e is String) e];
    return NoteViewDef(
      id: j['id'] as String,
      name: j['name'] as String,
      kind: ViewKind.values.where((k) => k.name == j['kind']).firstOrNull ?? ViewKind.table,
      folderId: j['folder'] as String?,
      subfolders: j['subfolders'] != false,
      tags: strings(j['tags']),
      conditions: [for (final c in (j['where'] is List ? j['where'] as List : const [])) ?ViewCondition.fromJson(c)],
      columns: strings(j['columns']),
      sortKey: j['sort'] as String?,
      sortDescending: j['desc'] == true,
      groupKey: j['group'] as String?,
    );
  }
}

/// One note of a view with what the view needs of it.
class ViewRow {
  final NoteSummary note;
  final Map<String, NoteProperty> properties;
  const ViewRow(this.note, this.properties);
}

/// The value a column or sort shows for a row: a property's value, or the note's own title, time or folder name (as text).
String viewCell(ViewRow row, String key, {Map<String, String> folderNames = const {}, Map<String, String> noteTitles = const {}}) {
  switch (key) {
    case viewTitleKey:
      return row.note.shownTitle;
    case viewModifiedKey:
      return formatPropertyDate(row.note.updatedAt);
    case viewFolderKey:
      return folderNames[row.note.folderId] ?? '';
  }
  final p = row.properties[key];
  if (p == null || p.removed) return '';
  return switch (p.type) {
    PropertyType.multiSelect => p.items.join(', '),
    PropertyType.link => noteTitles[p.value] ?? '',
    _ => p.value,
  };
}

/// Whether [row] passes [c]. Texts are compared without regard to case; numbers as numbers, days as days.
bool conditionHolds(ViewRow row, ViewCondition c) {
  final raw = switch (c.key) {
    viewTitleKey => NoteProperty(c.key, PropertyType.text, row.note.shownTitle),
    viewModifiedKey => NoteProperty(c.key, PropertyType.date, formatPropertyDate(row.note.updatedAt)),
    _ => row.properties[c.key],
  };
  final p = raw != null && !raw.removed ? raw : null;
  final set = p != null && (p.type == PropertyType.checkbox || p.value.trim().isNotEmpty);
  switch (c.op) {
    case ViewOp.isSet:
      return set;
    case ViewOp.isNotSet:
      return !set;
    case ViewOp.equals:
      if (p == null) return false;
      return switch (p.type) {
        PropertyType.number => p.number != null && parsePropertyNumber(c.value) != null && p.number == parsePropertyNumber(c.value),
        PropertyType.date => p.date != null && parsePropertyDate(c.value) != null && p.date == parsePropertyDate(c.value),
        PropertyType.checkbox => p.checked == _truthy(c.value),
        PropertyType.multiSelect => p.items.any((i) => i.toLowerCase() == c.value.trim().toLowerCase()),
        _ => p.value.trim().toLowerCase() == c.value.trim().toLowerCase(),
      };
    case ViewOp.contains:
      if (p == null) return false;
      final needle = c.value.trim().toLowerCase();
      return p.type == PropertyType.multiSelect ? p.items.any((i) => i.toLowerCase().contains(needle)) : p.value.toLowerCase().contains(needle);
    case ViewOp.before:
    case ViewOp.after:
      if (p == null) return false;
      final before = c.op == ViewOp.before;
      if (p.type == PropertyType.date) {
        final d = p.date, w = parsePropertyDate(c.value);
        return d != null && w != null && (before ? d.isBefore(w) : d.isAfter(w));
      }
      final n = p.number, w = parsePropertyNumber(c.value);
      return n != null && w != null && (before ? n < w : n > w);
  }
}

bool _truthy(String v) => const {'true', 'yes', 'x', '1'}.contains(v.trim().toLowerCase());

/// The rows of [view] out of every note: filtered by folder, tag and conditions, then sorted.
/// [folderParents] (folder id -> parent id) lets a view of a folder take in the folders under it; [tagsOf] is note id -> tags.
List<ViewRow> runView(
  NoteViewDef view,
  Iterable<NoteSummary> notes,
  Map<String, Map<String, NoteProperty>> properties, {
  Map<String, String?> folderParents = const {},
  Map<String, Set<String>> tagsOf = const {},
  Map<String, String> folderNames = const {},
  Map<String, String> noteTitles = const {},
}) {
  final inFolders = <String>{};
  if (view.folderId != null) {
    inFolders.add(view.folderId!);
    if (view.subfolders) {
      var grew = true;
      while (grew) {
        grew = false;
        for (final e in folderParents.entries) {
          if (e.value != null && inFolders.contains(e.value) && inFolders.add(e.key)) grew = true;
        }
      }
    }
  }
  final rows = <ViewRow>[];
  for (final n in notes) {
    if (n.locked) continue; // (a locked note shows nothing of itself)
    if (view.folderId != null && !(n.folderId != null && inFolders.contains(n.folderId))) continue;
    if (view.tags.isNotEmpty) {
      final mine = tagsOf[n.id] ?? const <String>{};
      if (!mine.any((t) => view.tags.any((w) => tagIsUnder(t, w)))) continue;
    }
    final row = ViewRow(n, properties[n.id] ?? const {});
    if (view.conditions.every((c) => conditionHolds(row, c))) rows.add(row);
  }
  final key = view.sortKey ?? viewTitleKey;
  int compare(ViewRow a, ViewRow b) {
    final pa = a.properties[key], pb = b.properties[key];
    int c;
    if (key == viewModifiedKey) {
      c = a.note.updatedAt.compareTo(b.note.updatedAt);
    } else if ((pa?.type == PropertyType.number || pa == null) && (pb?.type == PropertyType.number || pb == null) && (pa?.number != null || pb?.number != null)) {
      // numbers by value, the notes without one last
      final x = pa?.number, y = pb?.number;
      if (x == null || y == null) return x == null && y == null ? 0 : (x == null ? 1 : -1);
      c = x.compareTo(y);
    } else {
      final x = viewCell(a, key, folderNames: folderNames, noteTitles: noteTitles), y = viewCell(b, key, folderNames: folderNames, noteTitles: noteTitles);
      if (x.isEmpty != y.isEmpty) return x.isEmpty ? 1 : -1; // (empty last, whichever way it is sorted)
      c = x.toLowerCase().compareTo(y.toLowerCase());
    }
    return view.sortDescending ? -c : c;
  }

  rows.sort((a, b) {
    final c = compare(a, b);
    return c != 0 ? c : a.note.shownTitle.toLowerCase().compareTo(b.note.shownTitle.toLowerCase());
  });
  return rows;
}

/// The columns of a kanban: the values the [groupKey] has among [rows] (and [extra], values the person has used elsewhere) in order, then
/// "no value" as the empty string.
List<String> kanbanColumns(Iterable<ViewRow> rows, String groupKey, {Iterable<String> extra = const []}) {
  final seen = <String>[];
  for (final v in [for (final r in rows) ...?r.properties[groupKey]?.items, ...extra]) {
    if (v.trim().isNotEmpty && !seen.contains(v)) seen.add(v);
  }
  return [...seen, ''];
}

/// The kanban column of [row] ('' when it has no value for [groupKey]).
String kanbanColumnOf(ViewRow row, String groupKey) => row.properties[groupKey]?.items.firstOrNull ?? '';
