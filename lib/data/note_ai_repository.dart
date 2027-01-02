
import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'cited_places_repository.dart';
import 'locked_study.dart';
import 'package:notation_content/data/note_data.dart';
import '../util/whole_number.dart';

/// What a text kept with the note is stored as (see [NoteAiRepository]): the key is when it was kept.
const keptKind = 'saved';

/// What the AI made of a note (a summary, a presentation, ...), kept with the note (see `NoteAi`).
class NoteAiRepository {
  final Database _db;

  NoteAiRepository(this._db);

  CitedPlacesRepository get _cited => CitedPlacesRepository(_db);

  Future<List<NoteAiRow>> of(String noteId, {String? kind}) async {
    final rows = await _db.query('note_ai',
        where: kind == null ? 'note_id = ?' : 'note_id = ? AND kind = ?', whereArgs: kind == null ? [noteId] : [noteId, kind], orderBy: 'created_at DESC, kind, key');
    // (nothing made: no places to look for)
    final cites = rows.isEmpty ? const <String, List<CitedPlace>>{} : await _cited.ofPrefix(CitedPlacesRepository.ai, '$noteId/');
    return [
      for (final r in rows)
        NoteAiRow(
          noteId: noteId,
          cites: cites[CitedPlacesRepository.aiId(noteId, r['kind'] as String, r['key'] as String)] ?? const [],
          kind: r['kind'] as String,
          key: r['key'] as String,
          content: r['content'] as String,
          sourceHash: wholeNumber( r['source_hash']),
          model: r['model'] as String,
          createdAt: DateTime.fromMillisecondsSinceEpoch(r['created_at'] as int),
        ),
    ];
  }

  /// Everything of one [kind], of every note, the latest first.
  Future<List<NoteAiRow>> ofKind(String kind) async {
    final rows = await _db.query('note_ai', where: 'kind = ?', whereArgs: [kind], orderBy: 'created_at DESC');
    return [
      for (final r in rows)
        NoteAiRow(noteId: r['note_id'] as String, kind: kind, key: r['key'] as String, content: r['content'] as String, sourceHash: wholeNumber(r['source_hash']), model: r['model'] as String, createdAt: DateTime.fromMillisecondsSinceEpoch(r['created_at'] as int)),
    ];
  }

  Future<NoteAiRow?> get(String noteId, String kind, [String key = '']) async =>
      (await of(noteId, kind: kind)).where((r) => r.key == key).firstOrNull;

  /// Keeps [row]. Its places (see [NoteAiRow.cites]) are written with it; a row without any that says what was there before (the same file
  /// read again, or one of an app that knows no places) keeps the ones it had.
  Future<void> put(NoteAiRow row, [DatabaseExecutor? within]) async {
    final to = within ?? _db;
    // (the record of a text's sources holds nothing of a note that is locked and put away)
    if (row.kind == NoteAiRow.originKind) {
      final content = withoutPlacesIn(row.content, await LockedStudy.closedNotes(to));
      if (content != row.content) row = NoteAiRow(noteId: row.noteId, kind: row.kind, key: row.key, content: content, sourceHash: row.sourceHash, model: row.model, createdAt: row.createdAt, cites: row.cites);
    }
    var replace = row.cites.isNotEmpty;
    if (!replace) {
      final was = await to.query('note_ai', columns: ['content'], where: 'note_id = ? AND kind = ? AND key = ?', whereArgs: [row.noteId, row.kind, row.key]);
      replace = was.isNotEmpty && was.single['content'] != row.content;
    }
    await to.insert(
      'note_ai',
      {
        'note_id': row.noteId,
        'kind': row.kind,
        'key': row.key,
        'content': row.content,
        'source_hash': row.sourceHash,
        'model': row.model,
        'created_at': row.createdAt.millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace
    );
    if (replace) await _cited.put(CitedPlacesRepository.ai, CitedPlacesRepository.aiId(row.noteId, row.kind, row.key), row.cites, within: within);
  }

  /// The record [content] of where a text came from without what it says of places in the notes [closed]: their page, strokes and
  /// fingerprint go, and with them the fingerprints of the text's words.
  static String withoutPlacesIn(String content, Set<String> closed) {
    if (closed.isEmpty) return content;
    try {
      final m = jsonDecode(content);
      if (m is! Map || m['src'] is! List) return content;
      var changed = false;
      for (final s in m['src'] as List) {
        if (s is! Map || !closed.contains(s['n'])) continue;
        for (final k in const ['p', 'a', 'q', 'h']) {
          if (s.remove(k) != null) changed = true;
        }
      }
      if (!changed) return content;
      m
        ..remove('w')
        ..remove('th')
        ..remove('ask');
      return jsonEncode(m);
    } on FormatException {
      return content;
    }
  }

  /// Takes what the records of where texts came from say of places in note [noteId], which is being locked, out of them.
  static Future<void> forgetPlacesIn(DatabaseExecutor db, String noteId) async {
    for (final r in await db.query('note_ai', columns: ['note_id', 'key', 'content'], where: 'kind = ? AND instr(content, ?) > 0', whereArgs: [NoteAiRow.originKind, noteId])) {
      final was = r['content'] as String, now = withoutPlacesIn(was, {noteId});
      if (now != was) await db.update('note_ai', {'content': now}, where: 'note_id = ? AND kind = ? AND key = ?', whereArgs: [r['note_id'], NoteAiRow.originKind, r['key']]);
    }
  }

  Future<void> delete(String noteId, String kind, [String key = '']) async {
    await _db.delete('note_ai', where: 'note_id = ? AND kind = ? AND key = ?', whereArgs: [noteId, kind, key]);
    CitedPlacesRepository.announce(_db);
  }
}
