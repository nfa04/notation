import 'dart:convert';

import '../l10n/language.dart';
import '../reminders/reminder.dart';
import 'automation.dart';
import 'automation_hub.dart';
import 'date_finder.dart';
import 'meeting.dart';
import 'todo_finder.dart';

/// The actions about tasks, reminders and meetings: a task (for a found date or line, or "review the flashcards"), a reminder, the note
/// made for a meeting.
class CalendarActions {
  final AutomationHub _hub;
  CalendarActions(this._hub);

  static const _meetingsKey = 'automations_meetings';

  /// The note made for each meeting (`uid|start`), so that what is done when the meeting is over reaches it.
  Map<String, String>? _meetings;

  Future<Map<String, String>> meetingNotes() async {
    if (_meetings != null) return _meetings!;
    try {
      return _meetings = {for (final e in (jsonDecode(await _hub.notes.settings.get(_meetingsKey) ?? '{}') as Map).entries) '${e.key}': '${e.value}'};
    } catch (_) {
      return _meetings = {};
    }
  }

  Future<String> addTask(Automation a, String title, FoundDate? found, TodoItem? todo, Map<String, Object?> data) async {
    // "improve the title": the language model rewrites the line, if it can
    String? smart;
    final smartTitle = _hub.smartTitle;
    if (found != null && a.params['smart'] == '1' && smartTitle != null) {
      // (a model that hangs or fails must not hold up the task)
      smart = await Future.sync(() => smartTitle(found.summary.isEmpty ? found.line : found.summary))
          .then<String?>((v) => v) // (a plain Future<String> from a caller would not take a null)
          .timeout(const Duration(seconds: 90), onTimeout: () => null)
          .catchError((Object _) => null);
    }
    final text = fillTemplate(a.params['title'] ?? '{title}', title: title, now: _hub.now(), found: found, summary: smart, todo: todo, vars: varsOf(data)).trim();
    if (text.isEmpty) return tr('The task has no text');
    // a found date is the day of the task; its time stands in the text, as tasks have no time
    final due = found != null
        ? found.date
        : todo?.due ?? (TaskDue.values.where((d) => d.name == a.params['due']).firstOrNull ?? TaskDue.none).from(_hub.now());
    // A line found in a note becomes one task however it got to be found: a line carried over into the next meeting note is the same
    // line, and the scan of that note must not make it again (the "already done" memory is per note, so it cannot tell).
    // (only when the task says which line it is for: a title that is the note's alone is the same for every line)
    final template = a.params['title'] ?? '{title}';
    if (todo != null && (template.contains('{summary}') || template.contains('{line}'))) {
      final wanted = _sameTask(text);
      final open = (await _hub.tasks.listTasks()).where((t) => !t.done && _sameTask(t.title) == wanted && _sameDay(t.dueDate, due));
      if (open.isNotEmpty) return tr('The task "{text}" is there already', {'text': text});
    }
    _hub.log.willUndo('task', {'id': await _hub.tasks.createTask(text, dueDate: due, auto: true)});
    if (due == null) return tr('Added the task "{text}"', {'text': text});
    final day = '${due.year}-${due.month.toString().padLeft(2, '0')}-${due.day.toString().padLeft(2, '0')}';
    return tr('Added the task "{text}" on {date}', {'text': text, 'date': day});
  }

  /// What tells two tasks apart by their words: no capitals, no marks, one space between words.
  static String _sameTask(String text) => text.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

  static bool _sameDay(DateTime? a, DateTime? b) => a == null || b == null ? a == b : a.year == b.year && a.month == b.month && a.day == b.day;

  /// One task a day, while flashcards are due: "Review 12 flashcards".
  Future<String> cardsDueTask(Automation a) async {
    final cards = _hub.cards;
    if (cards == null) return tr('Flashcards are not available here');
    final now = _hub.now();
    final n = await cards.dueCount(now: now);
    if (n == 0) return tr('No flashcards are due');
    final day = '${now.year}-${now.month}-${now.day}';
    if (!_hub.fired.add('${a.id}|cards|$day')) return tr('Today\'s task for the flashcards is there already');
    await _hub.saveFired();
    final text = (a.params['title'] ?? 'Review {n} flashcards').replaceAll('{n}', '$n').trim();
    await _hub.tasks.createTask(text, dueDate: DateTime(now.year, now.month, now.day), auto: true);
    return tr('Added the task "{text}"', {'text': text});
  }

  Future<String> remind(Automation a, String? noteId, String title, Map<String, Object?> data) async {
    final svc = _hub.reminders;
    if (svc == null) return tr('Reminders are not available here');
    final now = _hub.now();
    final at = switch (a.params['when']) {
      'inAnHour' => now.add(const Duration(hours: 1)),
      'thisEvening' => () {
          final evening = DateTime(now.year, now.month, now.day, 18);
          return evening.isAfter(now) ? evening : DateTime(now.year, now.month, now.day + 1, 18);
        }(),
      'inAWeek' => DateTime(now.year, now.month, now.day + 7, 9),
      _ => DateTime(now.year, now.month, now.day + 1, 9),
    };
    final text = fillTemplate(a.params['text'] ?? '{title}', title: title, now: now, vars: varsOf(data)).trim();
    await svc.ensurePermission();
    final made = await svc.reminders.add(kind: noteId == null ? ReminderKind.custom : ReminderKind.note, refId: noteId, title: text.isEmpty ? tr('Reminder') : text, at: at);
    _hub.log.willUndo('reminder', {'id': made});
    return tr('Reminder set for {when}', {'when': '${at.year}-${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')} ${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}'});
  }

  Future<String> meetingNote(Automation a, String title, Map<String, Object?> data) async {
    final notes = _hub.notes;
    final vars = varsOf(data);
    final name = fillTemplate(a.params['title'] ?? '{title} {day}', title: title, now: _hub.now(), vars: vars).trim();
    final folder = (a.params['folder'] ?? '').isEmpty ? null : a.params['folder'];
    final choice = a.params['template'] ?? '';
    String? id;
    if (choice.isNotEmpty) {
      final svc = _hub.templates;
      if (svc == null) return tr('Templates are not available here');
      final built = svc.builtIn.where((t) => t.id == choice).firstOrNull;
      id = choice.startsWith('saved:') ? await svc.createFromSaved(choice.substring(6), folderId: folder) : built == null ? null : await svc.createFrom(built, folderId: folder);
      if (id == null) return tr('The template is not there any more');
      await notes.renameNote(id, name.isEmpty ? title : name);
    } else {
      id = await notes.createNote(title: name.isEmpty ? title : name, folderId: folder);
    }
    _hub.log.willUndo('note', {'noteId': id});
    var open = <String>[];
    String? previousTitle;
    if (a.params['carry'] != 'no') {
      final previous = previousMeetingNote(await notes.listNotes(), title, exceptId: id);
      if (previous != null) {
        previousTitle = previous.title;
        final lines = (await notes.text.noteText(previous.id, limit: 30000)).split('\n');
        open = [for (final item in findTodos(lines, _hub.now())) todoText(item.line) ?? item.summary];
      }
    }
    final text = meetingNoteText(title: title, day: vars['day'] ?? '', start: vars['start'] ?? '', previous: previousTitle, open: open);
    await _hub.noteActions.writeBox(id, 'auto-meeting', text);
    final key = data['meeting'];
    if (key is String) {
      final all = await meetingNotes();
      all.remove(key);
      all[key] = id; // (the newest last)
      while (all.length > 200) {
        all.remove(all.keys.first);
      }
      await notes.settings.set(_meetingsKey, jsonEncode(all));
    }
    return open.isEmpty ? tr('Made the note "{title}"', {'title': name}) : trCount(open.length, 'Made the note "{title}" with 1 open line from last time', 'Made the note "{title}" with {n} open lines from last time').replaceAll('{title}', name);
  }
}
