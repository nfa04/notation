import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../core/setting_registry.dart';

/// The pictures of `card_pictures` and what holds on to them. A picture is kept while one of these names it: the card of a part of a
/// page (its `picture`), the card made from an answer written by hand (its [inkMediaKey]), an answer of a quiz attempt (its `pic`), and a
/// practice exam (the questions it keeps, and the pictures of its written answers). What names no picture any more may be pruned.

/// The key of a card's media that names the picture of what the person wrote when they got it wrong.
const inkMediaKey = 'ink';

Map? _json(Object? text) {
  if (text is Map) return text;
  if (text is! String || text.isEmpty) return null;
  try {
    final v = jsonDecode(text);
    return v is Map ? v : null;
  } on FormatException {
    return null; // (a broken line holds nothing)
  }
}

/// The pictures the media of a card (a map, or it as JSON) names.
Iterable<String> mediaPictures(Object? media) {
  final m = _json(media);
  return [if (m?['picture'] case final String id) id, if (m?[inkMediaKey] case final String id) id];
}

/// The pictures the answers of the learning row [data] (an attempt of a quiz; a map, or it as JSON) name.
Iterable<String> answerPictures(Object? data) {
  final answers = _json(data)?['answers'];
  return [
    if (answers is List)
      for (final a in answers)
        if (a is Map && a['pic'] is String) a['pic'] as String,
  ];
}

/// The pictures the practice exam kept as [value] names.
Iterable<String> examPictures(Object? value) {
  final exam = _json(value);
  final questions = exam?['q'], written = exam?['pics'];
  return [
    if (questions is Map)
      for (final q in questions.values)
        if (q is Map) ...mediaPictures(q['m']),
    if (written is Map)
      for (final p in written.values)
        if (p is String) p,
  ];
}

/// The pictures a document of the kind [k] names.
Iterable<String> _documentPictures(DocumentKind k, Object? value) => switch (k.holds) {
      Embeds(what: Embedded.exam) => examPictures(value),
      _ => throw StateError('no way to read the pictures of ${k.prefix}'),
    };

/// Every picture something in [db] names.
Future<Set<String>> referencedPictures(DatabaseExecutor db) async => {
      for (final r in await db.query('review_cards', columns: ['media'], where: 'media IS NOT NULL')) ...mediaPictures(r['media']),
      for (final r in await db.query('learning_items', columns: ['data'], where: "kind = 'attempt' AND removed = 0")) ...answerPictures(r['data']),
      for (final k in documentKinds)
        if (k.namesPictures)
          for (final r in await db.query('settings', columns: ['value'], where: 'substr(key, 1, ?) = ?', whereArgs: [k.prefix.length, k.prefix])) ..._documentPictures(k, r['value']),
    };
