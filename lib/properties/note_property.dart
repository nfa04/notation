import 'dart:convert';

/// The kinds of value a note property holds.
enum PropertyType {
  text,
  number,
  date,
  checkbox,
  select,
  multiSelect,
  link;

  static PropertyType? byName(String? name) {
    for (final t in values) {
      if (t.name == name) return t;
    }
    return null;
  }
}

/// One typed property of a note (`key: value`, like the frontmatter of a text note). The [value] is always text: a number is kept as the
/// digits a person wrote (so no size of integer matters in a browser), a date as `YYYY-MM-DD`, a checkbox as `true`/`false`, a
/// multi-select as a JSON list, a link as the id of the note it points to.
///
/// [hlc] is the sync's version of this one property (see `Hlc`); [removed] marks a property that was taken away, kept so that the removal
/// travels to the other devices.
class NoteProperty {
  final String key;
  final PropertyType type;
  final String value;
  final int hlc;
  final bool removed;

  const NoteProperty(this.key, this.type, this.value, {this.hlc = 0, this.removed = false});

  NoteProperty copyWith({PropertyType? type, String? value, int? hlc, bool? removed}) =>
      NoteProperty(key, type ?? this.type, value ?? this.value, hlc: hlc ?? this.hlc, removed: removed ?? this.removed);

  Map<String, Object?> toJson() => {'key': key, 'type': type.name, 'value': value, 'hlc': hlc, if (removed) 'removed': true};

  static NoteProperty? fromJson(Object? j) {
    if (j is! Map) return null;
    final key = normalizePropertyKey(j['key'] is String ? j['key'] as String : '');
    final type = PropertyType.byName(j['type'] as String?);
    if (key == null || type == null) return null;
    final hlc = j['hlc'];
    var value = j['value'] is String ? j['value'] as String : '';
    if (value.length > maxPropertyValueLength) value = value.substring(0, maxPropertyValueLength);
    return NoteProperty(key, type, value, hlc: hlc is num ? hlc.toInt() : 0, removed: j['removed'] == true);
  }

  @override
  bool operator ==(Object other) =>
      other is NoteProperty && other.key == key && other.type == type && other.value == value && other.hlc == hlc && other.removed == removed;

  @override
  int get hashCode => Object.hash(key, type, value, hlc, removed);

  @override
  String toString() => 'NoteProperty($key, ${type.name}, $value, $hlc${removed ? ', removed' : ''})';

  /// The words of this property: the list of a multi-select, the one word of the others (none when empty).
  List<String> get items => switch (type) {
        PropertyType.multiSelect => decodePropertyList(value),
        _ => value.trim().isEmpty ? const [] : [value.trim()],
      };

  /// The value as a number, or null when it is none.
  double? get number => type == PropertyType.number ? parsePropertyNumber(value) : null;

  /// The value as a date, or null when it is none.
  DateTime? get date => type == PropertyType.date ? parsePropertyDate(value) : null;

  bool get checked => value == 'true';
}

/// How many properties one note holds at most, and how long a key and a value may be (what a file brings is cut to these).
const maxPropertiesPerNote = 200;
const maxPropertyKeyLength = 64;
const maxPropertyValueLength = 4000;

/// A key as it is kept: trimmed and on one line, the case is the person's ("Status" stays "Status"). Null when nothing is left.
String? normalizePropertyKey(String key) {
  final k = key.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (k.isEmpty) return null;
  return k.length > maxPropertyKeyLength ? k.substring(0, maxPropertyKeyLength) : k;
}

/// [text] as a plain number (digits, a sign, a decimal point or comma, an exponent); null when it is not one.
double? parsePropertyNumber(String text) {
  final t = text.trim().replaceAll(',', '.');
  if (t.isEmpty) return null;
  final v = double.tryParse(t);
  return v != null && v.isFinite ? v : null;
}

/// [text] as a day (`YYYY-MM-DD`, with or without a time after it); null when it is not one.
DateTime? parsePropertyDate(String text) {
  final m = RegExp(r'^\s*(\d{4})-(\d{1,2})-(\d{1,2})').firstMatch(text);
  if (m == null) return null;
  final y = int.parse(m.group(1)!), mo = int.parse(m.group(2)!), d = int.parse(m.group(3)!);
  if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  final day = DateTime(y, mo, d);
  return day.month == mo ? day : null;
}

String formatPropertyDate(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

List<String> decodePropertyList(String value) {
  try {
    final j = jsonDecode(value);
    if (j is List) return [for (final e in j) if (e is String && e.trim().isNotEmpty) e.trim()];
  } catch (_) {}
  return [for (final p in value.split(',')) if (p.trim().isNotEmpty) p.trim()];
}

String encodePropertyList(Iterable<String> items) {
  final seen = <String>{};
  return jsonEncode([for (final i in items) if (i.trim().isNotEmpty && seen.add(i.trim())) i.trim()]);
}

/// [value] cleaned for [type]; null when it cannot be one (a number that is none, a date that is none).
String? cleanPropertyValue(PropertyType type, String value) {
  final v = value.length > maxPropertyValueLength ? value.substring(0, maxPropertyValueLength) : value;
  switch (type) {
    case PropertyType.text:
    case PropertyType.select:
    case PropertyType.link:
      return v.trim();
    case PropertyType.number:
      final t = v.trim();
      return t.isEmpty || parsePropertyNumber(t) != null ? t : null;
    case PropertyType.date:
      final t = v.trim();
      if (t.isEmpty) return '';
      final d = parsePropertyDate(t);
      return d == null ? null : formatPropertyDate(d);
    case PropertyType.checkbox:
      final t = v.trim().toLowerCase();
      return const {'true', 'yes', 'x', '1'}.contains(t) ? 'true' : 'false';
    case PropertyType.multiSelect:
      return encodePropertyList(decodePropertyList(v));
  }
}

/// The type a loose value is taken to have (what a text note's frontmatter or an imported database says without saying a type).
PropertyType guessPropertyType(String value, {bool isList = false}) {
  if (isList) return PropertyType.multiSelect;
  final t = value.trim();
  final l = t.toLowerCase();
  if (l == 'true' || l == 'false') return PropertyType.checkbox;
  if (RegExp(r'^\d{4}-\d{1,2}-\d{1,2}([T ]\d.*)?$').hasMatch(t) && parsePropertyDate(t) != null) return PropertyType.date;
  if (RegExp(r'^-?\d+([.,]\d+)?$').hasMatch(t)) return PropertyType.number;
  return PropertyType.text;
}

/// Merges two sets of properties of one note, key by key: the newer version wins (a tie keeps [mine]). Keys are compared without regard to case.
List<NoteProperty> mergeProperties(Iterable<NoteProperty> mine, Iterable<NoteProperty> theirs) {
  final out = <String, NoteProperty>{for (final p in mine) p.key.toLowerCase(): p};
  for (final p in theirs) {
    final k = p.key.toLowerCase();
    final m = out[k];
    if (m == null || p.hlc > m.hlc) out[k] = p;
  }
  final list = out.values.toList()..sort((a, b) => a.key.compareTo(b.key));
  return list.length > maxPropertiesPerNote ? list.sublist(0, maxPropertiesPerNote) : list;
}
