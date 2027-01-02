import 'package:flutter/painting.dart' show Color, Offset, Size;

import '../citations/source.dart';
import '../l10n/language.dart';
import '../data/note_activity.dart';
import 'package:notation_content/models/canvas_models.dart';
import '../models/editor_handles.dart';
import 'automation.dart';
import 'automation_hub.dart';

/// The actions that write into a note or make one: a text box under the rest, the daily note, a note from a template, the title, the
/// source of a captured page.
class NoteActions {
  final AutomationHub _hub;
  NoteActions(this._hub);

  int _boxes = 0;

  /// The words of note [noteId] without its title, at most [limit] characters; null when there are too few to do anything with.
  Future<String?> bodyOf(String noteId, int limit) async {
    final info = await _hub.notes.noteInfo(noteId);
    var text = await _hub.notes.text.noteText(noteId, limit: limit + (info?.title.length ?? 0));
    if (info != null && text.startsWith(info.title)) text = text.substring(info.title.length);
    text = text.trim();
    return text.length < 40 ? null : text;
  }

  /// Puts a text box with [text] under the rest of the last page of note [noteId]. A box with the same [id] is replaced (a summary
  /// that is made again), and so is any box of the page whose id starts with [replacePrefix]. The note is written to the database
  /// directly, which an editor that has it open would write over: so this waits (a few seconds) for the editor to let go.
  Future<String> writeBox(String noteId, String id, String text, {String? replacePrefix}) async {
    const step = Duration(milliseconds: 50);
    for (var waited = Duration.zero; waited < _hub.editorWait && _hub.openEditor?.call(noteId) != null; waited += step) {
      await Future<void>.delayed(step);
    }
    if (_hub.openEditor?.call(noteId) != null) return tr('The note stayed open, so nothing was written into it');
    final note = await _hub.notes.loadNote(noteId);
    if (note == null) return tr('The note is gone');
    final page = NoteHeld.of(note).pages - 1;
    var bottom = note.pdfPath == null ? 0.0 : 24.0;
    for (final b in note.textBoxes[page] ?? const <TextBoxWidgetModel>[]) {
      if (b.id == id || (replacePrefix != null && b.id.startsWith(replacePrefix))) continue;
      final h = b.size.height > 0 ? b.size.height : 24.0;
      if (b.position.dy + h > bottom) bottom = b.position.dy + h;
    }
    for (final s in note.strokes[page] ?? const <DrawingStroke>[]) {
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
      style: const TextBoxStyle(background: Color(0xFFE3F2FD), opacity: 0.9, borderWidth: 0, radius: 6),
      author: _hub.authorship.current,
    );
    await _hub.notes.putTextBox(noteId, page, box, replacePrefix: replacePrefix ?? id);
    _hub.log.willUndo('box', {'noteId': noteId, 'page': page, 'id': id});
    return tr('Added a text box to page {n}', {'n': page + 1});
  }

  /// The note called [title] (made, in [folderId], if there is none yet).
  Future<String> _dailyNote(String title, String? folderId) async {
    final existing = (await _hub.notes.listNotes()).where((n) => n.title == title && n.lockMode == 0).firstOrNull;
    if (existing != null) return existing.id;
    final made = await _hub.notes.createNote(title: title, folderId: folderId == null || folderId.isEmpty ? null : folderId);
    _hub.log.willUndo('note', {'noteId': made});
    return made;
  }

  Future<String> appendText(Automation a, String? noteId, String text, String title, Map<String, Object?> data) async {
    final daily = a.params['where'] == 'daily';
    final target = daily
        ? await _dailyNote(
            fillTemplate(a.params['title'] ?? 'Daily {date}', title: title, now: _hub.now(), vars: varsOf(data)).trim(), a.params['folder'])
        : noteId;
    if (target == null) return tr('No note to add to');
    return writeBox(target, 'auto-add-${_hub.now().microsecondsSinceEpoch}-${_boxes++}', text);
  }

  Future<String> fromTemplate(Automation a, String title, Map<String, Object?> data) async {
    final svc = _hub.templates;
    if (svc == null) return tr('Templates are not available here');
    final choice = a.params['template'] ?? '';
    final folder = (a.params['folder'] ?? '').isEmpty ? null : a.params['folder'];
    String? id;
    if (choice.startsWith('saved:')) {
      id = await svc.createFromSaved(choice.substring(6), folderId: folder);
    } else {
      final built = svc.builtIn.where((t) => t.id == choice).firstOrNull;
      if (built != null) id = await svc.createFrom(built, folderId: folder);
    }
    if (id == null) return tr('The template is not there any more');
    _hub.log.willUndo('note', {'noteId': id});
    final name = fillTemplate(a.params['title'] ?? '{title}', title: title, now: _hub.now(), vars: varsOf(data)).trim();
    if (name.isNotEmpty) await _hub.notes.renameNote(id, name);
    return tr('Made the note "{title}"', {'title': name.isEmpty ? tr('Untitled') : name});
  }

  static bool _untitled(String title) {
    final t = title.trim().toLowerCase();
    return t.isEmpty || t == 'untitled' || t == 'untitled note';
  }

  /// A title for a note from its first line when that is short enough to be one: at most 60 characters, cut at a word.
  static String? firstLineTitle(String text) {
    final line = text.split('\n').map((l) => l.replaceFirst(RegExp(r'^[\s#>*\-•☐\[\]]+'), '').trim()).where((l) => l.length >= 3).firstOrNull;
    if (line == null) return null;
    if (line.length <= 60) return line.replaceFirst(RegExp(r'[.:,;]+$'), '');
    final cut = line.lastIndexOf(' ', 60);
    return cut < 25 ? null : '${line.substring(0, cut).replaceFirst(RegExp(r'[.:,;]+$'), '')}…';
  }

  Future<String> titleOf(String noteId, NoteEditorHandle? editor) async {
    final notes = _hub.notes;
    final info = await notes.noteInfo(noteId);
    if (info == null) return tr('The note is gone');
    final open = editor ?? _hub.openEditor?.call(noteId);
    final current = open?.noteTitle ?? info.title;
    if (!_untitled(current)) return tr('Has a title already');
    var text = await notes.text.noteText(noteId, limit: 1500);
    if (text.startsWith(info.title)) text = text.substring(info.title.length);
    text = text.trim();
    if (text.length < 20) return tr('Too little text to name the note');
    final title = (await _hub.smartTitle?.call(text) ?? firstLineTitle(text))?.trim();
    if (title == null || title.isEmpty) return tr('Found no title for the note');
    if (open is TitleSetter) {
      (open as TitleSetter).setNoteTitle(title);
    } else if (open == null) {
      await notes.renameNote(noteId, title);
    } else {
      return tr('The note is open and cannot be named from here');
    }
    _hub.log.willUndo('title', {'noteId': noteId, 'was': current});
    return tr('Named it "{title}"', {'title': title});
  }

  /// The page the note was made from, as a source of the library.
  Future<String> citeCaptured(String title, Map<String, Object?> data) async {
    final svc = _hub.citations;
    if (svc == null) return tr('Citations are not available here');
    final vars = varsOf(data);
    final url = vars['url'] ?? '';
    if (url.isEmpty) return tr('There is no address to cite');
    if (svc.sources.any((s) => s.url == url)) return tr('That page is a source already');
    final now = _hub.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final site = vars['site'] ?? '';
    final stored = await svc.add(CitationSource(
      id: '',
      type: SourceType.webpage,
      title: title,
      container: site,
      url: url,
      accessed: '${now.year}-${two(now.month)}-${two(now.day)}',
    ));
    return tr('Added to the sources, cited as [@{key}]', {'key': stored.id});
  }
}
