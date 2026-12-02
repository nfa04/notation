import '../l10n/language.dart';
import 'automation.dart';
import 'automation_hub.dart';
import 'rule_writer.dart';
import 'todo_finder.dart';

/// What a rule would have touched, as far as can be told without running it.
class RulePreview {
  /// One sentence: how many notes (tasks, events) it would apply to now.
  final String headline;

  /// A few of them, by name.
  final List<String> examples;

  const RulePreview(this.headline, this.examples);
}

/// What helps to make a rule: writing rules from a description, and looking at what a rule would touch.
class RuleTools {
  final AutomationHub _hub;
  RuleTools(this._hub);

  /// Turns [request] (what the person wants, in their words) into rules that are switched off, for them to look at. Throws when the
  /// assistant cannot answer.
  Future<RuleDrafts> writeRules(String request) async {
    if (!_hub.assistantReady) throw StateError(tr('The assistant is not ready (see Settings)'));
    final answer = await _hub.ai!.generate(rulePrompt(request), maxTokens: 400);
    var n = 0;
    return parseRules(answer, folders: await _hub.notes.listFolders(), newId: () => '${_hub.now().microsecondsSinceEpoch}-${n++}');
  }

  /// What [a] would have touched, looking at what is there now: the notes it is for (those that are stale, for a rule about stale notes;
  /// the to-do lines of the notes, for one about to-do lines), the tasks done, the calendar events of the next day. Nothing is run.
  Future<RulePreview> preview(Automation a) async {
    final now = _hub.now();
    final e = a.event;
    if (e == AutomationEvent.appStarted) return RulePreview(tr('It runs every time the app starts.'), const []);
    if (e == AutomationEvent.taskCompleted) {
      final done = [for (final t in await _hub.tasks.listTasks()) if (t.done) t.title];
      return RulePreview(trCount(done.length, '{n} task is done now', '{n} tasks are done now'), done.take(3).toList());
    }
    if (e == AutomationEvent.calendarEventStarting || e == AutomationEvent.calendarEventEnded) {
      final source = _hub.upcoming;
      if (source == null) return RulePreview(tr('There is no calendar to look at.'), const []);
      final lead = Duration(minutes: (int.tryParse(a.params['minutes'] ?? '') ?? 10).clamp(1, 720));
      final events = [for (final x in await source(now, now.add(const Duration(days: 1)))) if (!x.allDay && nameMatches(a.contains, [x.title])) x];
      return RulePreview(
        trCount(events.length, '{n} event in the next day would be acted on, {lead} minutes before it starts', '{n} events in the next day would be acted on, {lead} minutes before each starts')
            .replaceAll('{lead}', '${lead.inMinutes}'),
        [for (final x in events.take(3)) x.title],
      );
    }
    if (!e.hasNote) return RulePreview(tr('It is not about a note: there is nothing to look at.'), const []);
    final notes = [
      for (final n in await _hub.notes.listNotes())
        if (n.lockMode == 0 && (a.folderId == null || n.folderId == a.folderId) && nameMatches(a.contains, [n.title])) n,
    ];
    if (e == AutomationEvent.noteStale) {
      final weeks = (int.tryParse(a.params['weeks'] ?? '') ?? 4).clamp(1, 520);
      final stale = {for (final s in await _hub.notes.staleNotes(now.subtract(Duration(days: 7 * weeks)))) s.id};
      final hit = [for (final n in notes) if (stale.contains(n.id)) n.title.isEmpty ? tr('Untitled') : n.title];
      return RulePreview(trCount(hit.length, '{n} note has not been opened for {weeks} weeks', '{n} notes have not been opened for {weeks} weeks').replaceAll('{weeks}', '$weeks'), hit.take(5).toList());
    }
    if (e == AutomationEvent.todoFound) {
      var lines = 0;
      final names = <String>[];
      for (final n in notes) {
        final found = findTodos((await _hub.notes.text.noteText(n.id, limit: 50000)).split('\n'), now).length;
        if (found > 0) {
          lines += found;
          names.add('${n.title.isEmpty ? tr('Untitled') : n.title} ($found)');
        }
      }
      return RulePreview(trCount(lines, '{n} to-do line is in your notes now', '{n} to-do lines are in your notes now'), names.take(5).toList());
    }
    final names = [for (final n in notes) n.title.isEmpty ? tr('Untitled') : n.title];
    return RulePreview(
      trCount(notes.length, 'It is for {n} note you have now', 'It is for {n} notes you have now'),
      names.take(5).toList(),
    );
  }
}
