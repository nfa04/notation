/// Putting two versions of one document together field by field, so that edits made on two devices are both kept.
///
/// The clocks are kept inside the value, as the member `_c`: `b` the version of every field that is not listed, `f` the versions of
/// fields that differ from it (a listed field that is not in the value was removed then), `o` when each list item was added (its place),
/// and `h` a hash of the content they belong to. A version of the app that does not know `_c` carries it along untouched; one that
/// writes the value anew leaves it out, or keeps one whose hash no longer fits: then every field, and every absence, is as of the
/// version of the value as a whole.
///
/// The merge is a join: the order in which versions arrive does not change what comes out, and two devices that hold the same end up
/// with the same bytes and the same version. A value that says the document was removed is not merged: the later one is taken.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Which members of a document hold many things, each of them a field of its own.
class DocumentShape {
  /// Lists of objects that each have an `id`.
  final Set<String> lists;

  /// Lists of texts, each in there or not.
  final Set<String> sets;

  /// Objects whose members are keyed by an id.
  final Set<String> maps;

  /// Numbers that are set once and never changed: a value that has one keeps it, and of two the smaller (the earlier time) stays.
  final Set<String> writeOnce;

  /// The members by which the items of a list are put in order; a list that is not named is in the order its items were added.
  final Map<String, List<String>> order;

  const DocumentShape({this.lists = const {}, this.sets = const {}, this.maps = const {}, this.writeOnce = const {}, this.order = const {}});
}

/// The member of a value that holds its clocks.
const clocksMember = '_c';

/// The most removed fields that stay noted in one value. A removal that was dropped since can be undone by a copy that still has the thing.
const maxRemovals = 200;

/// [value] with its members sorted, and whole numbers written the same way on every platform.
String canonicalJson(Object? value) => jsonEncode(_canonical(value));

Object? _canonical(Object? v) {
  if (v is Map) return {for (final k in v.keys.cast<String>().toList()..sort()) k: _canonical(v[k])};
  if (v is List) return [for (final e in v) _canonical(e)];
  if (v is double && v.isFinite && v == v.truncateToDouble() && v.abs() < 9007199254740992) return v.toInt();
  return v;
}

String _hash(Map<String, Object?> content) => sha1.convert(utf8.encode(canonicalJson(content))).toString().substring(0, 16);

Map<String, Object?>? _object(String raw) {
  try {
    final j = jsonDecode(raw);
    return j is Map ? j.cast<String, Object?>() : null;
  } on FormatException {
    return null;
  }
}

/// Whether [raw] is a document that can be merged: an object that does not say it was removed.
bool _live(Map<String, Object?>? j) => j != null && j['removed'] != true;

/// A value read into its fields: `name` for a plain member, `name/id` for one thing of a collection.
class _Doc {
  final Map<String, Object?> fields = {};

  /// When a field was written (or removed), where that is not [base].
  final Map<String, int> clocks = {};

  /// When an item of a list was added: its place in the list.
  final Map<String, int> born = {};

  int base = 0;

  int clock(String path) => clocks[path] ?? base;
}

/// The members of [content] that are collections of the expected form.
Set<String> _collections(DocumentShape shape, Map<String, Object?> content) {
  bool unique(Iterable<Object?> ids) {
    final seen = <String>{};
    return ids.every((id) => id is String && seen.add(id));
  }

  return {
    for (final k in shape.lists)
      if (content[k] case null) k else if (content[k] case final List l when l.every((e) => e is Map) && unique([for (final e in l) (e as Map)['id']])) k,
    for (final k in shape.sets)
      if (content[k] case null) k else if (content[k] case final List l when unique(l)) k,
    for (final k in shape.maps)
      if (content[k] case null || Map()) k,
  };
}

/// [raw] read into fields, its collections taken apart where they are in [split].
_Doc _read(DocumentShape shape, Map<String, Object?> j, int hlc, Set<String> split) {
  final content = {...j}..remove(clocksMember);
  final doc = _Doc()..base = hlc;
  var clocks = const <String, int>{}, born = const <String, int>{};
  if (j[clocksMember] case {'b': final int b, 'h': final String h, 'f': final Map f, 'o': final Map o} when h == _hash(content)) {
    if (f.values.every((v) => v is int) && o.values.every((v) => v is int)) {
      doc.base = b;
      clocks = f.cast<String, int>();
      born = o.cast<String, int>();
    }
  }
  doc.clocks.addAll(clocks);
  for (final MapEntry(:key, :value) in content.entries) {
    if (!split.contains(key)) {
      doc.fields[key] = value;
    } else if (value is Map) {
      for (final e in value.entries) {
        doc.fields['$key/${e.key}'] = e.value;
      }
    } else if (value is List) {
      for (var i = 0; i < value.length; i++) {
        final item = value[i], path = '$key/${item is Map ? item['id'] : item}';
        doc.fields[path] = item;
        doc.born[path] = born[path] ?? i;
      }
    }
  }
  return doc;
}

/// The value of [doc], the same text for the same fields.
String _write(DocumentShape shape, _Doc doc, Set<String> split) {
  final content = <String, Object?>{};
  final items = <String, List<String>>{};
  for (final path in doc.fields.keys.toList()..sort()) {
    final slash = path.indexOf('/');
    final name = slash < 0 ? path : path.substring(0, slash);
    if (slash < 0 || !split.contains(name)) {
      content[path] = doc.fields[path];
    } else if (shape.maps.contains(name)) {
      ((content[name] ??= <String, Object?>{}) as Map)[path.substring(slash + 1)] = doc.fields[path];
    } else {
      (items[name] ??= []).add(path);
    }
  }
  for (final MapEntry(key: name, value: paths) in items.entries) {
    final by = shape.order[name] ?? const <String>[];
    paths.sort((a, b) {
      for (final member in by) {
        final x = (doc.fields[a] as Map)[member], y = (doc.fields[b] as Map)[member];
        final c = x is num && y is num ? x.compareTo(y) : '$x'.compareTo('$y');
        if (c != 0) return c;
      }
      final c = by.isEmpty ? (doc.born[a] ?? 0).compareTo(doc.born[b] ?? 0) : 0;
      return c != 0 ? c : a.compareTo(b);
    });
    content[name] = [for (final p in paths) doc.fields[p]];
  }
  final removed = [for (final e in doc.clocks.entries) if (!doc.fields.containsKey(e.key) && e.value > doc.base) e]
    ..sort((a, b) => a.value != b.value ? b.value.compareTo(a.value) : a.key.compareTo(b.key));
  final clocks = {
    for (final e in removed.take(maxRemovals)) e.key: e.value,
    for (final e in doc.clocks.entries)
      if (doc.fields.containsKey(e.key) && e.value != doc.base) e.key: e.value,
  };
  final born = {for (final e in doc.born.entries) if (doc.fields.containsKey(e.key)) e.key: e.value};
  return canonicalJson({...content, clocksMember: {'b': doc.base, 'f': clocks, 'o': born, 'h': _hash(content)}});
}

/// The number that stays of two a [DocumentShape.writeOnce] field was given.
bool _smaller(Object? a, Object? b) => a is num && b is num && a < b;

/// [next], which was written over [previous] (of version [previousHlc]), with the clocks saying what changed: at version [hlc].
///
/// [basis] is what the writer had in front of it when that is older than [previous] (a screen that stays open while the document is
/// merged): then only what differs from [basis] is the writer's edit, and everything else stays as [previous] has it.
String stampDocument(DocumentShape shape, String previous, int previousHlc, String next, int hlc, {String? basis}) {
  final a = _object(previous), b = _object(next), c = basis == null ? null : _object(basis);
  if (!_live(a) || !_live(b)) return next;
  var split = _collections(shape, {...a!}..remove(clocksMember)).intersection(_collections(shape, {...b!}..remove(clocksMember)));
  if (c != null) split = split.intersection(_collections(shape, {...c}..remove(clocksMember)));
  final was = _read(shape, a, previousHlc, split), now = _read(shape, {...b}..remove(clocksMember), hlc, split);
  final seen = c == null ? was : _read(shape, {...c}..remove(clocksMember), previousHlc, split);
  final out = _Doc()..base = was.base;
  for (final path in {...was.fields.keys, ...now.fields.keys, ...was.clocks.keys}) {
    final inSeen = seen.fields.containsKey(path), inNow = now.fields.containsKey(path);
    var edited = inSeen != inNow || canonicalJson(seen.fields[path]) != canonicalJson(now.fields[path]);
    if (edited && shape.writeOnce.contains(path) && was.fields.containsKey(path)) edited = inNow && _smaller(now.fields[path], was.fields[path]);
    final from = edited ? now : was;
    if (from.fields.containsKey(path)) out.fields[path] = from.fields[path];
    final changed = from.fields.containsKey(path) != was.fields.containsKey(path) || canonicalJson(from.fields[path]) != canonicalJson(was.fields[path]);
    out.clocks[path] = changed ? hlc : was.clock(path);
    if (out.fields.containsKey(path) && (was.born.containsKey(path) || now.born.containsKey(path))) out.born[path] = was.born[path] ?? hlc;
  }
  return _write(shape, out, split);
}

/// Whether [raw] carries clocks that fit it.
bool hasClocks(String raw) {
  final j = _object(raw);
  return j != null && _read(const DocumentShape(), j, -1, const {}).base != -1;
}

/// The fields that [raw] says were removed.
Set<String> removedFields(DocumentShape shape, String raw) {
  final j = _object(raw);
  if (!_live(j)) return const {};
  final doc = _read(shape, j!, 0, _collections(shape, {...j}..remove(clocksMember)));
  return {for (final path in doc.clocks.keys) if (!doc.fields.containsKey(path)) path};
}

/// [content], which is [previous] with things left out or brought back without either being an edit (a lock does that): the clocks of
/// what is left stay, what is left out is not noted as removed, and what came back has the clock it has in [from].
String rewriteDocument(DocumentShape shape, String previous, int previousHlc, Map<String, Object?> content, {String? from}) {
  final a = _object(previous);
  if (!_live(a) || !_live(content)) return jsonEncode(content);
  final split = _collections(shape, {...a!}..remove(clocksMember)).intersection(_collections(shape, {...content}..remove(clocksMember)));
  final was = _read(shape, a, previousHlc, split), now = _read(shape, {...content}..remove(clocksMember), previousHlc, split);
  final other = from == null ? null : _object(from);
  final source = other == null ? null : _read(shape, other, was.base, split);
  final out = _Doc()..base = was.base;
  out.fields.addAll(now.fields);
  for (final path in {...was.clocks.keys, ...now.fields.keys}) {
    if (was.fields.containsKey(path) && !now.fields.containsKey(path)) continue;
    final came = !was.fields.containsKey(path) && now.fields.containsKey(path);
    out.clocks[path] = came && source != null && source.fields.containsKey(path) ? source.clock(path) : was.clock(path);
  }
  for (final path in now.born.keys) {
    out.born[path] = was.born[path] ?? source?.born[path] ?? now.born[path]!;
  }
  return _write(shape, out, split);
}

/// A document of this device put together with one that came: the value to keep and its version. Null when the two are not merged (one
/// says it was removed, or is no object): then the later one is taken as a whole.
///
/// Both devices that merge the same two come to the same. A side that already is the result keeps its text; a text or a version that is
/// new gets the next version after both, so that a device that only takes the later one takes it too.
({String value, int hlc})? mergeDocuments(DocumentShape shape, String local, int localHlc, String incoming, int incomingHlc) {
  final a = _object(local), b = _object(incoming);
  if (!_live(a) || !_live(b)) return null;
  final latest = localHlc > incomingHlc ? localHlc : incomingHlc;
  if (local == incoming) return (value: local, hlc: latest);
  final split = _collections(shape, {...a!}..remove(clocksMember)).intersection(_collections(shape, {...b!}..remove(clocksMember)));
  final x = _read(shape, a, localHlc, split), y = _read(shape, b, incomingHlc, split);
  final out = _Doc()..base = x.base > y.base ? x.base : y.base;
  for (final path in {...x.fields.keys, ...y.fields.keys, ...x.clocks.keys, ...y.clocks.keys}) {
    final inX = x.fields.containsKey(path), inY = y.fields.containsKey(path);
    final cx = x.clock(path), cy = y.clock(path);
    final _Doc win;
    if (shape.writeOnce.contains(path) && inX && inY) {
      final p = x.fields[path], q = y.fields[path];
      win = p is num && q is num && p != q ? (p < q ? x : y) : (canonicalJson(p).compareTo(canonicalJson(q)) >= 0 ? x : y);
    } else if (shape.writeOnce.contains(path) && inX != inY) {
      win = inX ? x : y;
    } else if (cx != cy) {
      win = cx > cy ? x : y;
    } else if (inX != inY) {
      win = inX ? x : y; // (at the same time, what is there stays)
    } else {
      win = canonicalJson(x.fields[path]).compareTo(canonicalJson(y.fields[path])) >= 0 ? x : y;
    }
    if (win.fields.containsKey(path)) out.fields[path] = win.fields[path];
    out.clocks[path] = shape.writeOnce.contains(path) && cx != cy ? (cx > cy ? cx : cy) : win.clock(path);
    final born = [?x.born[path], ?y.born[path]];
    if (born.isNotEmpty) out.born[path] = born.reduce((p, q) => p < q ? p : q);
  }
  final merged = _write(shape, out, split);
  final already = [
    if (_write(shape, x, split) == merged) (value: local, hlc: localHlc),
    if (_write(shape, y, split) == merged) (value: incoming, hlc: incomingHlc),
  ]..sort((p, q) => q.value.compareTo(p.value));
  if (already.isEmpty) return (value: merged, hlc: latest + 1);
  final kept = already.first, other = kept.value == local ? incomingHlc : localHlc;
  return (value: kept.value, hlc: kept.hlc > other ? kept.hlc : latest + 1);
}
