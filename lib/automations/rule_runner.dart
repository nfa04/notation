import 'dart:async';

import 'package:flutter/foundation.dart';

import '../l10n/language.dart';
import '../models/editor_handles.dart';
import 'automation.dart';
import 'automation_hub.dart';
import 'date_finder.dart';
import 'run_log.dart';
import 'todo_finder.dart';

/// Runs the rules of an event, and what each rule does: the choice of the rules that are for this note, the steps of a chain, and
/// the table that hands an action to the group that does it.
class RuleRunner {
  final AutomationHub _hub;
  RuleRunner(this._hub);

  /// Runs the enabled automations for [event] one after the other and notes
  /// how each went. Returns what happened, one line per automation.
  Future<List<String>> run(
    AutomationEvent event, {
    String? noteId,
    String title = '',
    String? folderId,
    NoteEditorHandle? editor,
    FoundDate? found,
    TodoItem? todo,
    Map<String, Object?> data = const {},
  }) async {
    final notes = _hub.notes;
    final results = <String>[];
    var firedNew = false;
    ({String title, String? folderId, String? pdfName})? info;
    for (final a in _hub.rules.where((a) => a.enabled && a.event == event)) {
      if (a.folderId != null && a.folderId != folderId) continue; // not for this note
      if (event == AutomationEvent.triggerPressed && (a.params['trigger'] ?? '1') != '${data['trigger'] ?? 1}') continue; // another trigger
      if (a.contains != null && a.contains!.trim().isNotEmpty) {
        if (noteId != null) info ??= await notes.noteInfo(noteId);
        if (!nameMatches(a.contains, [title, info?.title, info?.pdfName])) continue;
      }
      if (noteId != null && onlyWhenChanged(event) && a.action != AutomationAction.prepareInk) {
        final edited = await notes.noteEditedAt(noteId);
        if (edited != null && _hub.seen['${a.id}|$noteId|${event.name}'] == edited.millisecondsSinceEpoch) continue; // unchanged since it ran
      }
      if (found != null) {
        final key = '${a.id}|$noteId|${found.key}';
        if (!_hub.fired.add(key)) continue; // done for this date already
        firedNew = true;
      }
      if (todo != null) {
        final key = '${a.id}|$noteId|${todo.key}';
        if (!_hub.fired.add(key)) continue; // done for this line already
        firedNew = true;
      }
      // (a rule that throws is a rule that failed, in the log and on its card: the bus would only print it, and the rule would look as if
      // it had never been asked to run)
      var (result, steps, later) = ('', const <UndoStep>[], false);
      try {
        (result, steps, later) = await _hub.log.recorded(() => performRule(a, noteId: noteId, title: title, editor: editor, found: found, todo: todo, event: event, data: data));
      } catch (e, stack) {
        debugPrint('automation ${a.id} (${a.action.name}) failed for ${event.name}: $e\n$stack');
        result = tr('Failed: {error}', {'error': '$e'.replaceFirst('Bad state: ', '')});
      }
      if (!later) _hub.log.record(a, result, noteId: noteId, title: title, steps: steps);
      if (noteId != null && onlyWhenChanged(event) && a.action != AutomationAction.prepareInk) await _hub.remember(a.id, noteId, event);
      results.add(result);
      final i = _hub.rules.indexWhere((x) => x.id == a.id);
      if (i >= 0) {
        _hub.rules[i] = _hub.rules[i].copyWith(lastRun: _hub.now(), lastResult: result);
        _hub.changed();
      }
    }
    if (results.isNotEmpty) await _hub.save();
    if (firedNew) await _hub.saveFired();
    return results;
  }

  /// What a step says when it could not do its work: it ends the chain.
  static bool _stops(String said) {
    final s = said.toLowerCase();
    return const ['failed', 'not ready', 'stayed open', 'too little', 'is gone', 'not available', 'not there', 'could not', 'did not make', 'wrote no', 'no note', 'not installed', 'is not known']
        .any(s.contains);
  }

  /// Runs [a], and its later steps ([Automation.then]) one after the other in the background, when it has any; each step gets what the one
  /// before said as `{result}`. Says at once what is going on.
  Future<String> performRule(Automation a,
      {String? noteId, required String title, NoteEditorHandle? editor, FoundDate? found, TodoItem? todo, AutomationEvent? event, Map<String, Object?> data = const {}}) async {
    if (a.then.isEmpty) return _perform(a, noteId: noteId, title: title, editor: editor, found: found, todo: todo, event: event, data: data);
    final log = _hub.log;
    log.deferred();
    _hub.work.assistant = _hub.work.assistant.then((_) async {
      final (said, steps, _) = await log.recorded(() => log.runInline(() async {
            final all = [ChainStep(a.action, a.params), ...a.then];
            final lines = <String>[];
            var last = '';
            for (var i = 0; i < all.length; i++) {
              final step = a.copyWith(action: all[i].action, params: all[i].params, then: const []);
              String r;
              try {
                r = await _perform(step,
                    noteId: noteId,
                    title: title,
                    found: found,
                    todo: todo,
                    event: event,
                    data: {...data, 'vars': {...varsOf(data), 'result': last}});
              } catch (e) {
                r = tr('Failed: {error}', {'error': '$e'.replaceFirst('Bad state: ', '')});
              }
              lines.add('${i + 1}. $r');
              last = r;
              if (_stops(r)) {
                lines.add(tr('The chain stops here.'));
                break;
              }
            }
            return lines.join(' ');
          }));
      log.record(a, said, noteId: noteId, title: title, steps: steps);
      await _hub.markRan(a.id, title.isEmpty ? said : '"$title": $said');
    }).catchError((Object _) {});
    return trCount(1 + a.then.length, 'Doing 1 step in the background...', 'Doing {n} steps in the background...');
  }

  Future<String> _perform(Automation a,
      {String? noteId, required String title, NoteEditorHandle? editor, FoundDate? found, TodoItem? todo, AutomationEvent? event, Map<String, Object?> data = const {}}) async {
    final work = _hub.work;
    switch (a.action) {
      case AutomationAction.exportPdf:
        return _hub.exportActions.exportPdf(a, editor, noteId, title, event);
      case AutomationAction.addTask:
        return _hub.calendarActions.addTask(a, title, found, todo, data);
      case AutomationAction.convertHandwriting:
        return _hub.inkActions.convertHandwriting(a, noteId, event);
      case AutomationAction.indexInk:
        return _hub.inkActions.indexInk(a);
      case AutomationAction.prepareInk:
        return _hub.inkActions.prepareInk(a, editor);
      case AutomationAction.appendToNote:
        final text = fillTemplate(a.params['text'] ?? '{title}', title: title, now: _hub.now(), found: found, todo: todo, vars: varsOf(data)).trim();
        if (text.isEmpty) return tr('Nothing to add');
        if (a.params['where'] != 'daily' && noteId == null) return tr('No note to add to');
        return work.background(a, noteId ?? '', event, () => _hub.noteActions.appendText(a, noteId, text, title, data), tr('Adding it in the background...'), title: title);
      case AutomationAction.addTag:
        final tag = fillTemplate(a.params['tag'] ?? '', title: title, now: _hub.now(), found: found, todo: todo, vars: varsOf(data)).trim().replaceAll(RegExp(r'\s+'), '-');
        return _hub.organise.addTag(noteId, tag);
      case AutomationAction.starNote:
        return _hub.organise.starNote(noteId);
      case AutomationAction.summarizeToBox:
        if (noteId == null) return tr('No note to summarize');
        if (!_hub.assistantReady) return tr('The assistant is not ready (see Settings)');
        return work.background(a, noteId, event, () => _hub.aiActions.summarize(noteId), tr('Writing the summary in the background...'), title: title);
      case AutomationAction.outlineToBox:
        if (noteId == null) return tr('No note to outline');
        if (!_hub.assistantReady) return tr('The assistant is not ready (see Settings)');
        return work.background(a, noteId, event, () => _hub.aiActions.outline(noteId), tr('Writing the outline in the background...'), title: title);
      case AutomationAction.translateToBox:
        if (noteId == null) return tr('No note to translate');
        if (!_hub.assistantReady) return tr('The assistant is not ready (see Settings)');
        return work.background(a, noteId, event, () => _hub.aiActions.translate(noteId, a.params['language'] ?? 'en'), tr('Translating in the background...'), title: title);
      case AutomationAction.createNoteFromTemplate:
        return _hub.noteActions.fromTemplate(a, title, data);
      case AutomationAction.meetingNote:
        return _hub.calendarActions.meetingNote(a, title, data);
      case AutomationAction.setReminder:
        return _hub.calendarActions.remind(a, noteId, title, data);
      case AutomationAction.exportImages:
        return _hub.exportActions.exportImages(a, editor, noteId);
      case AutomationAction.addCitation:
        return _hub.noteActions.citeCaptured(title, data);
      case AutomationAction.askAboutNote:
        if (noteId == null) return tr('No note to ask about');
        return _hub.organise.askAbout(noteId, event);
      case AutomationAction.titleNote:
        if (noteId == null) return tr('No note to name');
        // (the language model takes a while: in the background, and the editor, which may be gone by then, is looked up again)
        return work.background(a, noteId, event, () => _hub.noteActions.titleOf(noteId, null), tr('Naming the note in the background...'), title: title);
      case AutomationAction.makeFlashcards:
        if (noteId == null) return tr('No note to make flashcards from');
        if (_hub.cards == null) return tr('Flashcards are not available here');
        if (!_hub.assistantReady) return tr('The assistant is not ready (see Settings)');
        final count = (int.tryParse(a.params['count'] ?? '') ?? 6).clamp(1, 30);
        return work.background(a, noteId, event, () => _hub.aiActions.flashcardsOf(noteId, count), tr('Writing flashcards in the background...'), title: title);
      case AutomationAction.reviewCardsTask:
        return _hub.calendarActions.cardsDueTask(a);
      case AutomationAction.backupLibrary:
        return _hub.fileActions.backupLibrary(a);
      case AutomationAction.mirrorMarkdown:
        return _hub.fileActions.mirrorMarkdown(a, verify: data['verify'] == true);
      case AutomationAction.extensionAction:
        return _hub.extensionActions.runAction(a, noteId, title, event, data);
      case AutomationAction.saveNoteFile:
        return _hub.fileActions.saveNoteFile(a, noteId, title, event);
      case AutomationAction.sortIntoFolder:
        return _hub.organise.sortIntoFolder(a, noteId, title, editor, event);
      case AutomationAction.moveToFolder:
        return _hub.organise.moveToFolder(noteId, a.params['folder']);
    }
  }
}
