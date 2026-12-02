import 'dart:async';
import 'dart:convert';

import '../l10n/language.dart';
import '../models/editor_handles.dart';
import 'automation.dart';
import 'automation_hub.dart';

/// One thing a rule did that can be taken back: what kind it is and what is needed to do that.
class UndoStep {
  final String kind;
  final Map<String, Object?> data;

  const UndoStep(this.kind, this.data);

  Map<String, Object?> toJson() => {'k': kind, 'd': data};

  static UndoStep? fromJson(Object? j) => j is Map && j['k'] is String ? UndoStep(j['k'] as String, {...((j['d'] as Map?) ?? const {}).cast<String, Object?>()}) : null;
}

/// One run of a rule, as the log keeps it: when, for which note, what it said, and how to take it back.
class RunRecord {
  final String ruleId;
  final DateTime at;
  final String? noteId;
  final String title;
  final String result;
  final List<UndoStep> steps;
  final bool undone;

  const RunRecord(this.ruleId, this.at, this.noteId, this.title, this.result, this.steps, {this.undone = false});

  bool get canUndo => steps.isNotEmpty && !undone;

  RunRecord asUndone() => RunRecord(ruleId, at, noteId, title, result, steps, undone: true);

  Map<String, Object?> toJson() => {
        'r': ruleId,
        't': at.millisecondsSinceEpoch,
        'n': noteId,
        'h': title,
        'x': result,
        if (steps.isNotEmpty) 'u': [for (final s in steps) s.toJson()],
        if (undone) 'z': true,
      };

  static RunRecord? fromJson(Object? j) {
    if (j is! Map || j['r'] is! String || j['t'] is! int) return null;
    return RunRecord(j['r'] as String, DateTime.fromMillisecondsSinceEpoch(j['t'] as int), j['n'] as String?, (j['h'] as String?) ?? '', (j['x'] as String?) ?? '',
        [for (final u in (j['u'] as List?) ?? const []) ?UndoStep.fromJson(u)],
        undone: j['z'] == true);
  }
}

const _undoKey = #automationUndo;
const _deferredKey = #automationDeferred;

/// Set while a chain runs: work that would be queued in the background is done on the spot, as the next step needs what it says.
const _inlineKey = #automationInline;

/// The run log (the last runs of every rule) and Take back (the undo of a run).
class RunLog {
  final AutomationHub _hub;
  RunLog(this._hub);

  static const _logKey = 'automations_log';
  static const _logPerRule = 20;
  static const _logTotal = 300;
  List<RunRecord> _log = [];

  /// Reads the log kept in the settings.
  Future<void> load() async {
    try {
      _log = [for (final j in jsonDecode(await _hub.notes.settings.get(_logKey) ?? '[]') as List) ?RunRecord.fromJson(j)];
    } catch (_) {
      _log = [];
    }
  }

  /// The last runs of rule [ruleId], the latest first.
  List<RunRecord> runsOf(String ruleId, {int limit = _logPerRule}) => [for (final r in _log.reversed) if (r.ruleId == ruleId) r].take(limit).toList();

  /// Notes that something done for the rule can be taken back, for the step to be told from inside the work.
  void willUndo(String kind, Map<String, Object?> data) => (Zone.current[_undoKey] as List<UndoStep>?)?.add(UndoStep(kind, data));

  /// Says that the work goes on in the background and notes what it came to itself, so that the run is not logged for what is said at
  /// once ("...in the background").
  void deferred() => (Zone.current[_deferredKey] as List<bool>?)?.add(true);

  /// Whether a chain is running: the work is done on the spot.
  bool get inline => Zone.current[_inlineKey] == true;

  /// Runs [body] as a chain does (see [inline]).
  R runInline<R>(R Function() body) => runZoned(body, zoneValues: {_inlineKey: true});

  /// Runs [body], and gives what it said, the steps it noted for taking it back and whether it left its work for the background. A
  /// failure is what it says; the steps noted before it stay.
  Future<(String, List<UndoStep>, bool)> recorded(Future<String> Function() body) async {
    final steps = <UndoStep>[];
    final later = <bool>[];
    String result;
    try {
      result = await runZoned(body, zoneValues: {_undoKey: steps, _deferredKey: later});
    } catch (e) {
      result = tr('Failed: {error}', {'error': '$e'.replaceFirst('Bad state: ', '')});
    }
    return (result, steps, later.isNotEmpty);
  }

  /// Puts a run in the log (the oldest go when there are too many).
  void record(Automation a, String result, {String? noteId, String title = '', List<UndoStep> steps = const []}) {
    _log.add(RunRecord(a.id, _hub.now(), noteId, title, result, steps));
    final mine = _log.where((r) => r.ruleId == a.id).length;
    if (mine > _logPerRule * 2) _log.remove(_log.firstWhere((r) => r.ruleId == a.id));
    while (_log.length > _logTotal) {
      _log.removeAt(0);
    }
    unawaited(_hub.notes.settings.set(_logKey, jsonEncode([for (final r in _log) r.toJson()])));
  }

  /// Takes back what a run did, as far as it can be: the steps in reverse. Says what came of it.
  Future<String> undo(RunRecord run) async {
    final i = _log.indexWhere((r) => identical(r, run));
    if (!run.canUndo || i < 0) return tr('There is nothing to take back');
    final said = <String>[];
    var failed = false;
    for (final step in run.steps.reversed) {
      try {
        said.add(await _undoStep(step));
      } catch (e) {
        failed = true;
        said.add(tr('Could not take it back: {error}', {'error': '$e'.replaceFirst('Bad state: ', '')}));
      }
    }
    // (a run that could not be taken back stays as it was, to try again)
    if (!failed) _log[i] = run.asUndone();
    _hub.changed();
    await _hub.notes.settings.set(_logKey, jsonEncode([for (final r in _log) r.toJson()]));
    return said.join(' ');
  }

  Future<String> _undoStep(UndoStep s) async {
    final d = s.data;
    final notes = _hub.notes;
    switch (s.kind) {
      case 'task':
        await _hub.tasks.deleteTask(d['id'] as String);
        return tr('The task is gone.');
      case 'tag':
        await _hub.tags?.remove([d['noteId'] as String], d['tag'] as String);
        return tr('The tag is taken off.');
      case 'star':
        await notes.setFavorite(d['noteId'] as String, false);
        return tr('The star is taken off.');
      case 'move':
        await notes.moveNote(d['noteId'] as String, d['from'] as String?);
        return tr('The note is back in its folder.');
      case 'note':
        await notes.trashNote(d['noteId'] as String);
        return tr('The note is in the trash.');
      case 'reminder':
        await _hub.reminders?.reminders.remove(d['id'] as String);
        return tr('The reminder is gone.');
      case 'cards':
        for (final id in (d['ids'] as List).cast<String>()) {
          await _hub.cards?.remove(id);
        }
        return tr('The flashcards are gone.');
      case 'title':
        final id = d['noteId'] as String;
        final open = _hub.openEditor?.call(id);
        if (open is TitleSetter) {
          (open as TitleSetter).setNoteTitle(d['was'] as String);
        } else if (open == null) {
          await notes.renameNote(id, d['was'] as String);
        } else {
          throw StateError(tr('the note is open'));
        }
        return tr('The title is back.');
      case 'box':
        final id = d['noteId'] as String;
        if (_hub.openEditor?.call(id) != null) throw StateError(tr('the note is open: close it first'));
        await notes.removeTextBox(id, d['page'] as int, d['id'] as String);
        return tr('The text box is gone.');
    }
    return tr('That cannot be taken back.');
  }
}
