import '../models/brush.dart';
import '../util/user_message.dart';
import 'dart:async';

import 'package:flutter/painting.dart' show Color, Offset, Size;

import '../l10n/language.dart';
import 'package:notation_content/models/canvas_models.dart';
import '../models/editor_handles.dart';
import '../search/ink_indexer.dart';
import 'automation.dart';
import 'automation_hub.dart';

/// A short fingerprint of some strokes (their colours and points), the same on
/// every run.
String inkFingerprint(List<DrawingStroke> strokes) {
  var h = 5381;
  void add(int v) => h = ((h * 33) ^ v) & 0x7fffffff;
  for (final s in strokes) {
    add(s.color.toARGB32());
    for (final p in s.points) {
      add((p.dx * 10).round());
      add((p.dy * 10).round());
    }
    add(-1);
  }
  return h.toRadixString(16);
}

/// The actions about handwriting: reading it into a box under the ink, reading all of it for the search, getting it ready in an open note.
class InkActions {
  final AutomationHub _hub;
  InkActions(this._hub);

  bool get _canRead => _hub.readInk != null && (_hub.inkReady?.call() ?? false);

  /// Reads the handwriting of the note in the background, one note at a time.
  String convertHandwriting(Automation a, String? noteId, AutomationEvent? event) {
    if (noteId == null) return tr('No note to read');
    if (!_canRead) return tr('The handwriting model is not installed (see Settings)');
    // reading takes a while (a line takes seconds on a tablet): go on in the
    // background, one note at a time, and say how it went when it is done
    _hub.log.deferred();
    _hub.work.ink = _hub.work.ink.then((_) => _convertInBackground(a.id, noteId, event)).catchError((Object _) {});
    return tr('Reading the handwriting in the background...');
  }

  /// Reads the handwriting of all the notes for the search, in the background.
  String indexInk(Automation a) {
    if (!_canRead) return tr('The handwriting model is not installed (see Settings)');
    _hub.work.ink = _hub.work.ink.then((_) => _indexInBackground(a.id)).catchError((Object _) {});
    return tr('Reading the handwriting in the background...');
  }

  Future<String> prepareInk(Automation a, NoteEditorHandle? editor) {
    if (editor is! InkPreparer) return Future.value(tr('The note was not open'));
    final what = a.params['what'];
    return (editor as InkPreparer).prepareInk(text: what != 'formulas', math: what != 'text');
  }

  Future<void> _convertInBackground(String automationId, String noteId, AutomationEvent? event) async {
    String result;
    try {
      result = await _convertHandwriting(noteId);
    } catch (e) {
      result = tr('Could not read the handwriting: {error}', {'error': userMessage(e)});
    }
    // the boxes it wrote are part of the note now, not a change to run for again
    if (event != null && onlyWhenChanged(event)) await _hub.remember(automationId, noteId, event);
    final i = _hub.rules.indexWhere((x) => x.id == automationId);
    if (i >= 0) _hub.log.record(_hub.rules[i], result, noteId: noteId);
    await _hub.markRan(automationId, result);
  }

  /// Reads the handwriting of all the notes for the search (see `InkIndexer`), one note at a time, behind the conversions.
  Future<void> _indexInBackground(String automationId) async {
    String result;
    try {
      final blocks = await InkIndexer(_hub.notes, _hub.readInk!).run();
      result = blocks == 0 ? tr('No new handwriting to read') : trCount(blocks, 'Read 1 piece of handwriting', 'Read {n} pieces of handwriting');
    } catch (e) {
      result = tr('Could not read the handwriting: {error}', {'error': userMessage(e)});
    }
    await _hub.markRan(automationId, result);
  }

  /// Reads the pen strokes of each page of the note and puts the text in a box
  /// under them. The box's id carries a fingerprint of the ink, so a page is
  /// read again only when its ink has changed, and then the old box is replaced.
  /// It writes the box alone, not the whole note, which may be open somewhere.
  Future<String> _convertHandwriting(String noteId) async {
    final read = _hub.readInk!;
    final note = await _hub.notes.loadNote(noteId);
    if (note == null) return 'The note is gone';
    var pages = 0;
    for (final entry in note.strokes.entries) {
      final ink = [for (final s in entry.value) if (s.color.a > 0.9 && Brushes.writes(s.brush) && s.points.length >= 2) s]; // not the highlighter
      if (ink.isEmpty) continue;
      final id = 'hw-${entry.key}-${inkFingerprint(ink)}';
      if ((note.textBoxes[entry.key] ?? const []).any((b) => b.id == id)) continue; // read already
      final text = (await read(ink)).trim();
      if (text.isEmpty) continue;
      var bottom = 0.0;
      for (final s in ink) {
        for (final p in s.points) {
          if (p.dy > bottom) bottom = p.dy;
        }
      }
      final box = TextBoxWidgetModel(
        id: id,
        position: Offset(40, bottom + 16 > 1050 ? 1050 : bottom + 16),
        size: const Size(720, 0),
        initialText: text,
        fontSize: 14,
        style: const TextBoxStyle(background: Color(0xFFFFF8E1), opacity: 0.9, borderWidth: 0, radius: 6),
        author: _hub.authorship.current,
      );
      await _hub.notes.putTextBox(noteId, entry.key, box, replacePrefix: 'hw-${entry.key}-');
      pages++;
    }
    return pages == 0 ? tr('No new handwriting to read') : trCount(pages, 'Read the handwriting of 1 page', 'Read the handwriting of {n} pages');
  }
}
