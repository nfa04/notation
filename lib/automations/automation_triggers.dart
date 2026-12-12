import '../util/user_message.dart';
import 'dart:async';

import '../events/event_bus.dart';
import '../events/event_sources.dart';
import '../l10n/language.dart';
import '../models/editor_handles.dart';
import 'automation.dart';
import 'automation_hub.dart';
import 'date_finder.dart';
import 'todo_finder.dart';

/// What reading the dates of a PDF came to.
class ScanReport {
  /// Dates found in the text (including those acted on before).
  final int found;

  /// What the automations did for the new ones.
  final List<String> results;
  final String? error;

  const ScanReport({required this.found, required this.results, this.error});
  const ScanReport.nothing()
      : found = 0,
        results = const [],
        error = null;

  int get acted => results.length;
}

/// What starts the rules: an event announced on the bus, the minute (a calendar event about to start or over), the day (a note not opened
/// for a while), and the scans of a note for dates and for lines that ask for something to be done.
class AutomationTriggers {
  final AutomationHub _hub;
  AutomationTriggers(this._hub);

  List<UpcomingEvent> _soon = const [];
  DateTime? _soonFetched;

  /// Runs the automations of an event announced on the bus.
  Future<void> onEvent(AppEvent e) async {
    if (e.type == tickEvent.id) {
      await checkStale();
      await checkMirrors();
      return;
    }
    if (e.type == minuteEvent.id) {
      await checkEventsStarting();
      return;
    }
    final type = _hub.bus.type(e.type);
    if (type == null) return; // nobody said what this is
    final event = AutomationEvent.of(type);
    unawaited(_hub.extensionActions.react(e));
    await _hub.runner.run(event,
        noteId: e.noteId,
        title: e.title,
        folderId: e.folderId,
        editor: e.editor as NoteEditorHandle?,
        found: e.data['found'] as FoundDate?,
        todo: e.data['todo'] as TodoItem?,
        data: e.data);
    if (event == AutomationEvent.noteClosed && e.noteId != null) await scanTodos(e.noteId!, title: e.title, folderId: e.folderId);
  }

  /// Reads the words and the handwriting (as far as it was read for the search) of note [noteId] for lines that ask for something to
  /// be done, and runs the "to-do line found" automations for each one that is new. Returns what they did, a line for each.
  Future<List<String>> scanTodos(String noteId, {String title = '', String? folderId}) async {
    if (!_hub.rules.any((a) => a.enabled && a.event == AutomationEvent.todoFound)) return const [];
    final lines = <String>[
      ...(await _hub.notes.text.noteText(noteId, limit: 200000)).split('\n'),
      for (final ink in await _hub.notes.text.inkTexts(noteId)) ...ink.text.split('\n'),
    ];
    final results = <String>[];
    for (final todo in findTodos(lines, _hub.now())) {
      results.addAll(await _hub.runner.run(AutomationEvent.todoFound, noteId: noteId, title: title, folderId: folderId, todo: todo));
    }
    return results;
  }

  /// Reads the text of the PDF in [editor] and runs the "date found" automations
  /// for each date in it that has not been acted on before. Says what happened.
  Future<ScanReport> scanForDates(NoteEditorHandle editor, {required String noteId, String? folderId}) async {
    final all = _hub.rules;
    final wanted = all.where((a) => a.enabled && a.event == AutomationEvent.dateFound && (a.folderId == null || a.folderId == folderId));
    if (wanted.isEmpty) return const ScanReport.nothing();
    try {
      await editor.ready;
      final lines = await editor.pdfTextLines();
      final dates = lines.isEmpty ? <FoundDate>[] : findDates(lines, _hub.now());
      final results = <String>[];
      for (final found in dates) {
        results.addAll(await _hub.runner.run(AutomationEvent.dateFound,
            noteId: noteId, title: editor.noteTitle, folderId: folderId, found: found));
      }
      if (results.isEmpty) {
        // say so where the automation is listed: nothing was left to do, and why
        final note = dates.isEmpty
            ? tr('No dates found in "{title}"', {'title': editor.noteTitle})
            : tr(dates.length == 1 ? '1 date found in "{title}", all handled before' : '{n} dates found in "{title}", all handled before',
                {'n': dates.length, 'title': editor.noteTitle});
        for (final a in wanted) {
          final i = _hub.rules.indexWhere((x) => x.id == a.id);
          if (i >= 0) _hub.rules[i] = _hub.rules[i].copyWith(lastRun: _hub.now(), lastResult: note);
        }
        _hub.changed();
        await _hub.save();
      }
      return ScanReport(found: dates.length, results: results);
    } catch (e) {
      return ScanReport(found: 0, results: const [], error: userMessage(e));
    }
  }

  /// Runs the "calendar event about to start" automations for the events that start within their lead time (`minutes`, 10 by default),
  /// once for each event. The calendars are asked for the next day at most every ten minutes. Returns how many events were acted on.
  Future<int> checkEventsStarting() async {
    final rules = _hub.rules.where((a) => a.enabled && a.event == AutomationEvent.calendarEventStarting).toList();
    final ended = _hub.rules.where((a) => a.enabled && a.event == AutomationEvent.calendarEventEnded).toList();
    final source = _hub.upcoming;
    if ((rules.isEmpty && ended.isEmpty) || source == null) return 0;
    final now = _hub.now();
    if (_soonFetched == null || now.difference(_soonFetched!) >= const Duration(minutes: 10) || now.isBefore(_soonFetched!)) {
      try {
        _soon = await source(now.subtract(const Duration(hours: 3)), now.add(const Duration(days: 1)));
        _soonFetched = now;
      } catch (_) {
        return 0; // the calendars cannot be read now: the next minute tries again
      }
    }
    final log = _hub.log;
    var acted = 0, changed = false;
    for (final a in rules) {
      final lead = Duration(minutes: (int.tryParse(a.params['minutes'] ?? '') ?? 10).clamp(1, 720));
      for (final e in _soon) {
        if (e.allDay || !e.start.isAfter(now.subtract(const Duration(minutes: 1))) || e.start.isAfter(now.add(lead))) continue;
        if (!_hub.fired.add('${a.id}|event|${e.uid}|${e.start.millisecondsSinceEpoch}')) continue;
        changed = true;
        String two(int n) => n.toString().padLeft(2, '0');
        final (result, steps, later) = await log.recorded(() => _hub.runner.performRule(a,
            title: e.title,
            event: AutomationEvent.calendarEventStarting,
            data: {
              ...eventVars({
                'start': '${two(e.start.hour)}:${two(e.start.minute)}',
                'day': '${e.start.year}-${two(e.start.month)}-${two(e.start.day)}',
              }),
              'meeting': '${e.uid}|${e.start.millisecondsSinceEpoch}',
            }));
        if (!later) log.record(a, result, title: e.title, steps: steps);
        acted++;
        final i = _hub.rules.indexWhere((x) => x.id == a.id);
        if (i >= 0) _hub.rules[i] = _hub.rules[i].copyWith(lastRun: _hub.now(), lastResult: '"${e.title}": $result');
      }
    }
    for (final a in ended) {
      for (final e in _soon) {
        final end = e.end;
        if (e.allDay || end == null || end.isAfter(now) || now.difference(end) > const Duration(minutes: 30)) continue;
        if (!nameMatches(a.contains, [e.title])) continue;
        final key = '${e.uid}|${e.start.millisecondsSinceEpoch}';
        final noteId = (await _hub.calendarActions.meetingNotes())[key];
        if (noteId == null) continue; // no note was made for this meeting
        final info = await _hub.notes.noteInfo(noteId);
        if (info == null || (a.folderId != null && a.folderId != info.folderId)) continue;
        if (!_hub.fired.add('${a.id}|ended|$key')) continue;
        changed = true;
        String two(int n) => n.toString().padLeft(2, '0');
        final (result, steps, later) = await log.recorded(() => _hub.runner.performRule(a,
            noteId: noteId,
            title: e.title,
            event: AutomationEvent.calendarEventEnded,
            data: eventVars({
              'start': '${two(e.start.hour)}:${two(e.start.minute)}',
              'day': '${e.start.year}-${two(e.start.month)}-${two(e.start.day)}',
            })));
        if (!later) log.record(a, result, noteId: noteId, title: e.title, steps: steps);
        acted++;
        final i = _hub.rules.indexWhere((x) => x.id == a.id);
        if (i >= 0) _hub.rules[i] = _hub.rules[i].copyWith(lastRun: _hub.now(), lastResult: '"${e.title}": $result');
      }
    }
    if (acted > 0) {
      _hub.changed();
      await _hub.save();
    }
    if (changed) await _hub.saveFired();
    return acted;
  }

  /// Runs the "not opened for a while" automations on the notes that are due,
  /// once for each time a note went stale. Returns how many notes were acted on.
  /// Every few hours the Markdown copies are checked against the notes again (a note's handwriting may have been read since it was
  /// closed, which is no edit of the note).
  Future<void> checkMirrors() async {
    for (final a in _hub.rules.where((a) => a.enabled && a.action == AutomationAction.mirrorMarkdown).toList()) {
      final (said, steps, later) = await _hub.log.recorded(() => _hub.runner.performRule(a, title: '', data: const {'verify': true}));
      if (!later) _hub.log.record(a, said, steps: steps);
    }
  }

  Future<int> checkStale() async {
    var total = 0;
    var changed = false;
    for (final a in _hub.rules.where((a) => a.enabled && a.event == AutomationEvent.noteStale).toList()) {
      final weeks = (int.tryParse(a.params['weeks'] ?? '') ?? 4).clamp(1, 520);
      final notes = await _hub.notes.staleNotes(_hub.now().subtract(Duration(days: 7 * weeks)));
      var acted = 0;
      String? last;
      for (final n in notes) {
        if (a.folderId != null && a.folderId != n.folderId) continue;
        if (!nameMatches(a.contains, [n.title, n.pdfName])) continue;
        // a note that was opened since is new again; one that stays untouched is acted on once
        if (!_hub.fired.add('${a.id}|${n.id}|stale|${n.lastOpened.millisecondsSinceEpoch}')) continue;
        changed = true;
        final (said, steps, later) = await _hub.log.recorded(() => _hub.runner.performRule(a, noteId: n.id, title: n.title, event: AutomationEvent.noteStale));
        last = said;
        if (!later) _hub.log.record(a, said, noteId: n.id, title: n.title, steps: steps);
        acted++;
      }
      total += acted;
      final i = _hub.rules.indexWhere((x) => x.id == a.id);
      if (i >= 0) {
        _hub.rules[i] = _hub.rules[i].copyWith(
          lastRun: _hub.now(),
          lastResult: acted == 0
              ? tr('Checked: no new note has been unopened for {weeks}', {'weeks': trCount(weeks, '{n} week', '{n} weeks')})
              : tr('{notes} unopened for {weeks}; last: {last}', {
                  'notes': trCount(acted, '{n} note', '{n} notes'),
                  'weeks': trCount(weeks, '{n} week', '{n} weeks'),
                  'last': last,
                }),
        );
      }
    }
    _hub.changed();
    await _hub.save();
    if (changed) await _hub.saveFired();
    return total;
  }
}
