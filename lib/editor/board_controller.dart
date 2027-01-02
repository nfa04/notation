import 'dart:async';

import 'package:flutter/material.dart';

import 'package:notation_content/data/note_data.dart';
import '../editor/text_box_editing.dart';
import '../models/note_card.dart';
import '../data/note_repository.dart';

/// What a card on a board shows of its note, as the note is now.
class BoardCardInfo {
  /// False: the note is gone (deleted or in the trash).
  final bool exists;
  final String title;

  /// A few words from the start of the note; empty for a locked note, a PDF without text or a note without any.
  final String preview;

  /// The name of the folder the note is in; null: no folder.
  final String? folder;

  /// The colour of the folder (made from its id, so it is the same on every device).
  final Color colour;
  final bool locked;
  final bool isPdf;

  const BoardCardInfo({required this.exists, required this.title, this.preview = '', this.folder, this.colour = const Color(0xFF9E9E9E), this.locked = false, this.isPdf = false});

  static const gone = BoardCardInfo(exists: false, title: '');

  @override
  bool operator ==(Object other) =>
      other is BoardCardInfo && other.exists == exists && other.title == title && other.preview == preview && other.folder == folder && other.colour == colour && other.locked == locked && other.isPdf == isPdf;

  @override
  int get hashCode => Object.hash(exists, title, preview, folder, colour, locked, isPdf);
}

/// The colour of a folder: a hue taken from its id. (Not [Object.hash]: that changes with every launch.)
Color folderColour(String? folderId) {
  if (folderId == null) return const Color(0xFF9E9E9E);
  var h = 0;
  for (final c in folderId.codeUnits) {
    h = (h * 31 + c) & 0xFFFFFF;
  }
  return HSLColor.fromAHSL(1, (h % 360).toDouble(), 0.55, 0.5).toColor();
}

/// Reads what the cards of a board show from the notes they point at, and reads it again when a note changes (it is the notes that
/// are the truth, not the title written into the card). Asking for a card that is not known yet starts reading it and answers null.
class BoardController extends ChangeNotifier {
  final NoteRepository repository;

  BoardController(this.repository) {
    _sub = repository.changes.listen(_changed);
  }

  StreamSubscription<String>? _sub;
  final Map<String, BoardCardInfo> _info = {};
  final Set<String> _pending = {};
  Future<void>? _running;
  bool _closed = false;

  /// What card [id] shows, or null while it is being read.
  BoardCardInfo? infoOf(String id) {
    final known = _info[id];
    if (known == null) unawaited(_read({id}));
    return known;
  }

  /// Reads the cards [ids] that are not known yet and answers when they are.
  Future<void> ensure(Iterable<String> ids) async {
    final missing = {for (final id in ids) if (!_info.containsKey(id)) id};
    if (missing.isNotEmpty) await _read(missing);
  }

  /// The title of card [id] as it is now, or null if the note is gone (or not read yet: see [ensure]).
  String? titleOf(String id) {
    final i = _info[id];
    return i == null || !i.exists ? null : i.title;
  }

  String? _lastTapped;
  Duration? _lastTapAt;

  /// A touch of card [boxId] at [at], the time stamp of the pointer event (when the finger came down, not when the app got round to
  /// it: a device that is busy after the first tap still sees a quick second one as a double tap): true when it is the second one in
  /// a row on that card (a double tap or double click).
  bool tapped(String boxId, Duration at) {
    final last = _lastTapAt;
    final second = _lastTapped == boxId && last != null && at - last < const Duration(milliseconds: 400) && at >= last;
    _lastTapped = second ? null : boxId;
    _lastTapAt = at;
    return second;
  }

  void _changed(String id) {
    if (_info.containsKey(id)) unawaited(_read({id}));
  }

  Future<void> _read(Set<String> ids) {
    _pending.addAll(ids);
    return _running ??= Future(() async {
      try {
        while (_pending.isNotEmpty && !_closed) {
          final batch = {..._pending};
          _pending.clear();
          await _load(batch);
        }
      } finally {
        _running = null;
      }
    });
  }

  Future<void> _load(Set<String> ids) async {
    final notes = {for (final n in await repository.listNotes()) n.id: n};
    final folders = {for (final f in await repository.listFolders()) f.id: f.name};
    var changed = false;
    for (final id in ids) {
      final n = notes[id];
      final info = n == null ? BoardCardInfo.gone : await _infoOf(n, folders);
      if (_info[id] != info) {
        _info[id] = info;
        changed = true;
      }
    }
    if (changed && !_closed) notifyListeners();
  }

  Future<BoardCardInfo> _infoOf(NoteSummary n, Map<String, String> folders) async {
    var preview = '';
    if (!n.locked) {
      try {
        preview = _previewOf(await repository.text.noteText(n.id, limit: 600), n.title);
      } catch (_) {}
    }
    return BoardCardInfo(
      exists: true,
      title: n.shownTitle,
      preview: preview,
      folder: n.folderId == null ? null : folders[n.folderId],
      colour: folderColour(n.folderId),
      locked: n.locked,
      isPdf: n.isPdf,
    );
  }

  /// The start of [text] (a note's words, which begin with its title) as one line of at most [limit] characters.
  static String _previewOf(String text, String title, {int limit = 140}) {
    var t = text.startsWith(title) ? text.substring(title.length) : text;
    t = t.replaceAllMapped(RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m.group(1)!).replaceAll(RegExp(r'[#*_`>|]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length <= limit ? t : '${t.substring(0, limit).trimRight()}…';
  }

  @override
  void dispose() {
    _closed = true;
    _sub?.cancel();
    super.dispose();
  }
}

/// The title now of the note of each card of [note] (null: the note is gone), for the Markdown export; empty unless [note] is a board.
Future<Map<String, String?>> cardTitlesOf(NoteData note, NoteRepository repository) async {
  if (!note.pageFormat.isBoard) return const {};
  final ids = {for (final boxes in note.textBoxes.values) for (final b in boxes) ?noteCardId(b.controller.text)};
  if (ids.isEmpty) return const {};
  final notes = {for (final n in await repository.listNotes()) n.id: n.shownTitle};
  return {for (final id in ids) id: notes[id]};
}
