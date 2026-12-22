
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'cited_places_repository.dart';
import 'note_data.dart';
import '../util/whole_number.dart';

/// What the AI made of a note (a summary, a presentation, ...), kept with the note (see `NoteAi`).
class NoteAiRepository {
  final Database _db;

  NoteAiRepository(this._db);

  CitedPlacesRepository get _cited => CitedPlacesRepository(_db);

  Future<List<NoteAiRow>> of(String noteId, {String? kind}) async {
    final rows = await _db.query('note_ai',
        where: kind == null ? 'note_id = ?' : 'note_id = ? AND kind = ?', whereArgs: kind == null ? [noteId] : [noteId, kind], orderBy: 'created_at DESC');
    final cites = await _cited.ofPrefix(CitedPlacesRepository.ai, '$noteId/');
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

  Future<void> delete(String noteId, String kind, [String key = '']) async {
    await _db.delete('note_ai', where: 'note_id = ? AND kind = ? AND key = ?', whereArgs: [noteId, kind, key]);
    CitedPlacesRepository.announce(_db);
  }
}
