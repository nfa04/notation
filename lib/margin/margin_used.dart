import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show DatabaseExecutor;

import '../ai/note_ai.dart';
import '../data/learning_repository.dart';
import 'package:notation_content/data/note_data.dart' show NoteAiRow;
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'package:notation_content/models/canvas_models.dart' show DrawingStroke;
import '../models/free_transform.dart' show boundsOfPoints;
import '../data/note_ai_repository.dart' show keptKind;
import '../models/spoken.dart' show spokenMark;
import '../models/transcript.dart' show clockText;
import 'margin_marks.dart';

/// Something that was made and cites a place of the open note.
class UsedIn {
  /// 'ai', 'card', 'quiz' or 'course' (see `CitedPlacesRepository`), and the id of the item.
  final String madeKind, madeId;

  /// What it is ("Summary", "Card", ...) and what it says.
  final String what, content;

  /// The note it is kept with (empty: none).
  final String owner, ownerTitle;

  /// Where it cites: the page (null: the note as a whole) and the strokes (empty: the page).
  final int? page;
  final List<String> strokeIds;

  /// The moment of a recording it cites, when it cites something that was said.
  final ({String audioId, int ms})? moment;
  const UsedIn({required this.madeKind, required this.madeId, required this.what, required this.content, this.owner = '', this.ownerTitle = '', this.page, this.strokeIds = const [], this.moment});
}

/// What cites note [noteId], read from the database (when the table changes: the margin itself only looks at this list).
Future<List<UsedIn>> usedInOf(NoteRepository repository, String noteId) async {
  final rows = await repository.cited.citing(noteId);
  if (rows.isEmpty) return const [];
  final db = repository.database;
  final titles = {for (final n in await repository.listNotes()) if (!n.locked) n.id: n.title.trim().isEmpty ? 'Untitled' : n.title.trim()};
  final out = <UsedIn>[];
  for (final row in rows) {
    UsedIn made(String what, String content, {String owner = ''}) =>
        UsedIn(madeKind: row.madeKind, madeId: row.madeId, what: what, content: content, owner: owner, ownerTitle: titles[owner] ?? '', page: row.place.page, strokeIds: row.place.strokeIds, moment: row.place.moment);
    switch (row.madeKind) {
      case 'ai':
        final parts = row.madeId.split('/');
        if (parts.length < 3 || !titles.containsKey(parts[0])) continue;
        final item = await repository.ai.get(parts[0], parts[1], parts.sublist(2).join('/'));
        if (item == null) continue;
        if (item.kind == NoteAiRow.originKind) {
          // (the record of a stretch of text: counted while the text is there; its content is nothing to read)
          if (await _spanStands(db, item.noteId, item.key)) out.add(made('Added to a note', '', owner: item.noteId));
          continue;
        }
        out.add(made(NoteAiKind.byId(item.kind)?.label ?? 'Kept answer', item.content, owner: item.noteId));
      case 'card':
        final card = await db.query('review_cards', columns: ['source', 'front', 'back'], where: 'id = ?', whereArgs: [row.madeId]);
        if (card.isEmpty) continue;
        final source = card.single['source'] as String;
        out.add(made('Card', '${card.single['front']}\n\n${card.single['back']}', owner: titles.containsKey(source) ? source : ''));
      case 'quiz' || 'course':
        final item = await db.query('learning_items', columns: ['grp', 'data'], where: 'id = ? AND removed = 0', whereArgs: [row.madeId]);
        if (item.isEmpty) continue;
        final data = LearningRepository.decodeData(item.single['data']);
        final what = row.madeKind == 'quiz' ? 'Quiz question' : NoteAiKind.byId('${data['kind']}')?.label ?? 'Made';
        final grp = item.single['grp'] as String;
        final owner = grp.startsWith(LearningRepository.noteMadePrefix) ? grp.substring(LearningRepository.noteMadePrefix.length) : '';
        out.add(made(data['kind'] == keptKind ? 'Kept answer' : what, '${row.madeKind == 'quiz' ? data['prompt'] ?? '' : data['content'] ?? ''}', owner: titles.containsKey(owner) ? owner : ''));
    }
  }
  return out;
}

/// Whether the written document or a text box of note [noteId] still has text under the record [id].
Future<bool> _spanStands(DatabaseExecutor db, String noteId, String id) async => (await db.rawQuery(
        'SELECT 1 FROM notes WHERE id = ? AND instr(document_spans, ?) > 0 UNION ALL SELECT 1 FROM text_boxes WHERE note_id = ? AND instr(spans, ?) > 0 LIMIT 1',
        [noteId, id, noteId, id]))
    .isNotEmpty;

/// A block of handwriting as the reader has it: its key in this run, where it lies and its strokes.
typedef UsedBlock = ({String key, int page, Rect bounds, Set<String> ids});

/// The "Used in" marks: beside what was cited, how many things were made from it; the popover lists them and opens one.
class UsedMarks extends MarginProvider {
  final List<UsedIn> Function() entries;
  final List<UsedBlock> Function() blocks;
  final Iterable<DrawingStroke> Function(int page) strokes;
  final int Function() pageCount;
  final void Function(UsedIn item) open;

  /// What was written around a moment of a recording (null: nothing was, or the recording is gone).
  final ({int page, List<String> ids})? Function(String audioId, int ms)? writtenAt;

  UsedMarks({required this.entries, required this.blocks, required this.strokes, required this.pageCount, required this.open, this.writtenAt});

  @override
  String get kind => 'used';

  @override
  List<MarginMark> marks() {
    final all = entries();
    if (all.isEmpty) return const [];
    final known = blocks();
    final at = <(int, String?), ({Rect? bounds, List<UsedIn> items})>{};
    for (final u in all) {
      // (what rests on something said stands beside what was written then, if anything was)
      final then = u.moment == null ? null : writtenAt?.call(u.moment!.audioId, u.moment!.ms);
      final ids = then?.ids ?? u.strokeIds;
      final page = then?.page ?? u.page ?? 0;
      if (page >= pageCount()) continue;
      String? block;
      Rect? bounds;
      if (ids.isNotEmpty) {
        // (the block that holds the first of the strokes: the mark stands in the row of its other marks)
        final wanted = ids.toSet();
        final found = known.where((b) => b.page == page && b.ids.any(wanted.contains)).firstOrNull;
        if (found != null) {
          block = found.key;
          bounds = found.bounds;
        } else {
          final here = [for (final s in strokes(page)) if (wanted.contains(s.id) && s.points.isNotEmpty) boundsOfPoints(s.points)];
          if (here.isNotEmpty) {
            block = 'used:${ids.first}';
            bounds = here.reduce((a, b) => a.expandToInclude(b));
          }
        }
      }
      // (one item cites a place once, whatever it cites in it)
      final items = at.putIfAbsent((page, block), () => (bounds: bounds, items: <UsedIn>[])).items;
      if (!items.any((i) => i.madeKind == u.madeKind && i.madeId == u.madeId)) items.add(u);
    }
    return [
      for (final MapEntry(key: (page, block), value: v) in at.entries)
        MarginMark(
          kind: kind,
          id: 'used:$page:${block ?? ''}',
          page: page,
          block: block,
          bounds: v.bounds,
          icon: Symbols.link,
          count: v.items.length > 1 ? v.items.length : 0,
          label: tr('Used in'),
          body: (context, close) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(padding: const EdgeInsets.fromLTRB(8, 4, 8, 4), child: Text('Used in', style: Theme.of(context).textTheme.titleSmall)),
            for (var i = 0; i < v.items.length; i++)
              TextButton(
                key: ValueKey('margin-used-$i'),
                style: TextButton.styleFrom(alignment: AlignmentDirectional.centerStart, minimumSize: const Size(44, 44)),
                onPressed: () {
                  close();
                  open(v.items[i]);
                },
                child: Text.verbatim(
                    [tr(v.items[i].what), if (v.items[i].moment case final m?) '$spokenMark${clockText(m.ms / 1000)}', _line(v.items[i]), v.items[i].ownerTitle].where((s) => s.isNotEmpty).join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis),
              ),
          ]),
        ),
    ];
  }

  static String _line(UsedIn u) {
    final line = u.content.split('\n').map((l) => l.replaceAll(RegExp(r'[#>*_`]'), '').trim()).firstWhere((l) => l.isNotEmpty, orElse: () => '');
    return line.length > 40 ? '${line.substring(0, 40)}...' : line;
  }
}
