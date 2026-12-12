import '../util/user_message.dart';
import 'dart:async';
import 'dart:convert';

import '../l10n/language.dart';
import '../models/editor_handles.dart';
import '../reminders/reminder.dart';
import 'automation.dart';
import 'automation_hub.dart';
import 'note_sorter.dart';
import 'run_log.dart';

/// What the person can answer.
enum AskAnswer {
  /// Still wanted: counts as opened, so that it is not asked about again for as long as it went stale before.
  keep,

  /// Into the folder "Archive" (made if it is not there).
  archive,

  /// A reminder in a week.
  remind,

  /// The assistant makes flashcards of it.
  cards,

  /// Not now: the question goes, nothing else changes.
  later,
}

/// A note that a rule asks the person about ("Ask me what to do about the note"), waiting on the dashboard.
class AskItem {
  final String noteId;

  /// What made the rule ask (the event's label).
  final String reason;
  final DateTime since;

  const AskItem(this.noteId, this.reason, this.since);
}

/// The actions that file a note: a tag, a star, a folder (by name or by what it resembles), and asking the person what to do about it.
class OrganiseActions {
  final AutomationHub _hub;
  OrganiseActions(this._hub);

  static const _askKey = 'automations_ask';
  List<AskItem> _ask = [];

  /// The notes a rule asked about, the one asked first first.
  List<AskItem> get asking => List.unmodifiable(_ask);

  /// What happened to the last answer that took a while (flashcards), for the dashboard to say.
  String? askNotice;

  /// Reads the questions kept in the settings.
  Future<void> load() async {
    try {
      _ask = [
        for (final j in jsonDecode(await _hub.notes.settings.get(_askKey) ?? '[]') as List)
          AskItem((j as Map)['n'] as String, j['r'] as String, DateTime.fromMillisecondsSinceEpoch(j['t'] as int)),
      ];
    } catch (_) {
      _ask = [];
    }
  }

  Future<String> addTag(String? noteId, String tag) async {
    if (noteId == null || tag.isEmpty) return tr('No note or tag');
    final tags = _hub.tags;
    if (tags == null) return tr('Tags are not available here');
    final had = (await tags.tagsOf(noteId)).contains(tag);
    await tags.add([noteId], tag);
    if (!had) _hub.log.willUndo('tag', {'noteId': noteId, 'tag': tag});
    return tr('Tagged the note "{tag}"', {'tag': tag});
  }

  Future<String> starNote(String? noteId) async {
    if (noteId == null) return tr('No note to star');
    final starred = await _hub.notes.isFavorite(noteId);
    await _hub.notes.setFavorite(noteId, true);
    if (!starred) _hub.log.willUndo('star', {'noteId': noteId});
    return tr('Starred the note');
  }

  Future<String> moveToFolder(String? noteId, String? folder) async {
    if (noteId == null || folder == null) return tr('No note or folder to move to');
    _hub.log.willUndo('move', {'noteId': noteId, 'from': (await _hub.notes.noteInfo(noteId))?.folderId});
    await _hub.notes.moveNote(noteId, folder);
    return tr('Moved the note to its folder');
  }

  SortStrictness _strictness(Automation a) => SortStrictness.values.where((s) => s.name == a.params['strictness']).firstOrNull ?? SortStrictness.normal;

  /// Files the note under the folder it resembles: in the background (reading the notes of the folders takes a while the first time),
  /// or on the spot when a chain runs.
  Future<String> sortIntoFolder(Automation a, String? noteId, String title, NoteEditorHandle? editor, AutomationEvent? event) async {
    final sorter = _hub.sorter;
    if (noteId == null) return tr('No note to file');
    if (sorter == null || !sorter.ready()) return tr('The sentence model is not installed (see Settings)');
    final pdfText = editor == null ? '' : (await editor.pdfTextLines()).join('\n');
    if (_hub.log.inline) {
      final from = (await _hub.notes.noteInfo(noteId))?.folderId;
      final said = await sorter.sort(
        noteId,
        within: a.params['within'],
        unfiledOnly: a.params['unfiledOnly'] != '0',
        strictness: _strictness(a),
        pdfText: pdfText,
      );
      if ((await _hub.notes.noteInfo(noteId))?.folderId != from) _hub.log.willUndo('move', {'noteId': noteId, 'from': from});
      return said;
    }
    _hub.log.deferred();
    _hub.work.sorting = _hub.work.sorting.then((_) => _sortInBackground(a, noteId, title, pdfText, event)).catchError((Object _) {});
    return tr('Reading the note to find its folder in the background...');
  }

  Future<void> _sortInBackground(Automation a, String noteId, String title, String pdfText, AutomationEvent? event) async {
    final from = (await _hub.notes.noteInfo(noteId))?.folderId;
    String result;
    try {
      result = await _hub.sorter!.sort(
        noteId,
        within: a.params['within'],
        unfiledOnly: a.params['unfiledOnly'] != '0',
        strictness: _strictness(a),
        pdfText: pdfText,
      );
    } catch (e) {
      result = tr('Could not sort the note: {error}', {'error': userMessage(e)});
    }
    if (event != null && onlyWhenChanged(event)) await _hub.remember(a.id, noteId, event);
    final to = (await _hub.notes.noteInfo(noteId))?.folderId;
    _hub.log.record(a, result, noteId: noteId, title: title, steps: to == from ? const [] : [UndoStep('move', {'noteId': noteId, 'from': from})]);
    await _hub.markRan(a.id, '"$title": $result');
  }

  Future<void> _saveAsk() => _hub.notes.settings
      .set(_askKey, jsonEncode([for (final a in _ask) {'n': a.noteId, 'r': a.reason, 't': a.since.millisecondsSinceEpoch}]));

  /// Puts [noteId] on the list of notes the person is asked about (once).
  Future<String> askAbout(String noteId, AutomationEvent? event) async {
    if (_ask.any((a) => a.noteId == noteId)) return tr('It is on the dashboard already');
    _ask = [..._ask, AskItem(noteId, event?.label ?? '', _hub.now())];
    _hub.changed();
    await _saveAsk();
    return tr('Waiting for your answer on the dashboard');
  }

  /// Whether "make flashcards" can be offered as an answer.
  bool get canAskForCards => _hub.cards != null && _hub.assistantReady;

  /// Does what the person answered about [noteId] and takes the question away. Says what it did.
  Future<String> answer(String noteId, AskAnswer what) async {
    final notes = _hub.notes;
    _ask = [for (final a in _ask) if (a.noteId != noteId) a];
    _hub.changed();
    await _saveAsk();
    switch (what) {
      case AskAnswer.later:
        return tr('Left as it is');
      case AskAnswer.keep:
        await notes.markOpened(noteId, at: _hub.now());
        return tr('Kept');
      case AskAnswer.archive:
        final folders = await notes.listFolders();
        final archive = folders.where((f) => f.parentId == null && f.name.toLowerCase() == 'archive').firstOrNull;
        await notes.moveNote(noteId, archive?.id ?? await notes.createFolder('Archive'));
        return tr('Moved to the folder Archive');
      case AskAnswer.remind:
        final svc = _hub.reminders;
        if (svc == null) return tr('Reminders are not available here');
        final info = await notes.noteInfo(noteId);
        final now = _hub.now();
        await svc.ensurePermission();
        await svc.reminders.add(
            kind: ReminderKind.note, refId: noteId, title: info?.title.isEmpty ?? true ? tr('Untitled') : info!.title, at: DateTime(now.year, now.month, now.day + 7, 9));
        await notes.markOpened(noteId, at: now);
        return tr('You will be reminded in a week');
      case AskAnswer.cards:
        if (!canAskForCards) return tr('The assistant is not ready (see Settings)');
        await notes.markOpened(noteId, at: _hub.now());
        _hub.work.assistant = _hub.work.assistant.then((_) async {
          try {
            askNotice = await _hub.aiActions.flashcardsOf(noteId, 6);
          } catch (e) {
            askNotice = tr('Failed: {error}', {'error': userMessage(e)});
          }
          _hub.changed();
        }).catchError((Object _) {});
        return tr('Writing flashcards in the background...');
    }
  }
}
