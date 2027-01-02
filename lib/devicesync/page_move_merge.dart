import 'dart:math' as math;

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:notation_content/collab/replica.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/page_move_repository.dart';

/// Keeps the page moves of a note in step with its pages when a sync took in another device's version over what was changed here.
///
/// The two are merged element by element, or the other's replaces the note whole (see `NoteMerge` and `SyncLibrary.applyNote`), so
/// the pages moved here may be gone: the moves that said so are then voided, or what is studied from the pages (cards, evidence)
/// would be shifted although the pages are not. [here] is the note as it was, [now] as it is with the version [version] in. The
/// other device's own moves are not looked at: they come with their rows (see `PageMoveSync`).
Future<void> keepMovesInStep(Database db, String noteId, int version, NoteData here, NoteData now) async {
  final store = PageMoveStore(db);
  await store.settled;
  final moves = await store.of(noteId);
  if (moves.isEmpty) return;
  final lost = moves.lost(here: _pages(here), now: _pages(now), hereCount: _count(here), nowCount: _count(now));
  await store.voidMoves(noteId, lost, version);
}

/// The page each thing on the pages of [note] is on.
Map<String, int> _pages(NoteData note) => {for (final e in Replica.elementsOf(note).entries) if (e.value.data['p'] case final int p) e.key: p};

int _count(NoteData note) => note.pdfPageCount ?? [..._pages(note).values, ...note.nativePages].fold<int>(0, (n, p) => math.max(n, p + 1));
