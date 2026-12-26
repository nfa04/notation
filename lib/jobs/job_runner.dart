import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../ai/study_makers.dart';
import '../ai/text_provider.dart';
import '../data/settings_repository.dart';
import '../l10n/language.dart';
import '../util/user_message.dart';
import 'job.dart';

/// Where a job stands. [paused]: it has steps left that wait for the person ([JobRunner.resume]), because they stopped it or the app
/// was closed; nothing goes to an AI service by itself.
enum JobState { queued, running, paused, finished }

/// What [JobRunner.undo] did: how many results went, and which stayed and why.
class JobUndo {
  final int undone;
  final List<({String name, String why})> left;
  const JobUndo(this.undone, this.left);
}

/// Runs the jobs, one at a time, on the app-wide [StudyMakers]: they go on when the chat or note that started them is closed. One for
/// the app. They are kept in the settings of this device only (the key does not sync, see `syncedSetting`), after every step.
///
/// A note that is locked or deleted takes its words out of the jobs (see [StudyJob.hide]), and its open steps are skipped.
class JobRunner extends ChangeNotifier {
  static const settingsKey = 'study_jobs';

  /// How many jobs are kept; the oldest finished ones go first.
  static const _kept = 30;

  final StudyMakers makers;
  final SettingsRepository? settings;

  /// How long changes of notes are gathered before they are looked at (a note is saved again and again while it is written).
  final Duration gather;
  Timer? _gathering;

  /// [lockChanges] and [noteChanges] (the ids of what changed): when to look again whether the notes of the jobs may still be read.
  /// A lock is looked at at once; a change only when a job is about that note, and a moment later ([gather]).
  JobRunner({required this.makers, this.settings, Stream<void>? lockChanges, Stream<String>? noteChanges, this.gather = const Duration(milliseconds: 500)}) {
    _subs = [
      if (lockChanges != null) lockChanges.listen((_) => unawaited(check())),
      if (noteChanges != null) noteChanges.listen(_noteChanged),
    ];
    _loaded = _load().whenComplete(() => _loadedAll = true);
  }

  late final List<StreamSubscription<Object?>> _subs;
  late final Future<void> _loaded;
  bool _loadedAll = false;

  /// Done when the kept jobs are there.
  Future<void> get ready => _loaded;

  final List<StudyJob> _jobs = [];

  /// Kept jobs that could not be checked for locked notes yet: none of their words is shown until a check works (see [check]). They
  /// stay as they are in what is stored.
  final List<StudyJob> _held = [];
  List<StudyJob> get jobs => UnmodifiableListView(_jobs);

  final _finished = StreamController<StudyJob>.broadcast();

  /// A job that came to its end by itself (also with steps that failed or were skipped).
  Stream<StudyJob> get onFinished => _finished.stream;

  final List<StudyJob> _queue = [];
  StudyJob? _running;

  /// Steps of the running job that are run alone ([retry] of a paused job); null: all that wait.
  final Map<String, Set<JobStep>> _only = {};

  AiCancel? _cancel;
  JobStep? _step;
  bool _stopping = false, _closed = false, _sealed = false;
  Future<void>? _pumping;

  /// Done when the run of the running job is over.
  Completer<void>? _runOver;

  /// What the running step says it is doing (not kept: it may name a note).
  String progress = '';

  StudyJob? job(String id) => _jobs.where((j) => j.id == id).firstOrNull;

  JobState stateOf(String id) {
    final j = job(id);
    if (j == null) return JobState.finished;
    if (identical(_running, j) && !_stopping) return JobState.running;
    if (_queue.contains(j)) return JobState.queued;
    return j.steps.any((s) => s.state == JobStepState.waiting || s.state == JobStepState.running) ? JobState.paused : JobState.finished;
  }

  Future<void> _load() async {
    try {
      final kept = await settings?.get(settingsKey);
      if (kept == null) return;
      for (final m in jsonDecode(kept) as List) {
        final j = StudyJob.fromJson(m);
        if (j == null) continue;
        // (the app was closed while it ran: it waits for the person)
        for (final s in j.steps) {
          if (s.state == JobStepState.running) s.state = JobStepState.waiting;
        }
        _held.add(j);
      }
      // (a note may have been locked while the app was closed: its words go from what is stored too)
      if (await _sift()) await _keep();
      _notify();
    } catch (e) {
      debugPrint('the kept jobs could not be read: $e');
    }
  }

  /// Puts [job] at the end of the queue; false when it is not taken (no steps, there already, the app is closing). Fails with a
  /// [StateError] when it cannot be seen whether its notes are locked: nothing of it is kept then.
  Future<bool> start(StudyJob job) async {
    await _loaded;
    if (_held.isNotEmpty) await check();
    bool refused() => _closed || job.steps.isEmpty || _jobs.any((j) => j.id == job.id);
    if (refused()) return false;
    // (before it is on the list: no word of a locked note is ever written down)
    final ids = job.noteIds;
    if (ids.isNotEmpty) {
      final ok = await _readable(ids);
      if (ok == null) throw StateError(tr('It could not be checked whether the notes are locked.'));
      job.hide(ids.difference(ok));
    }
    if (refused()) return false;
    _jobs.add(job);
    while (_jobs.length > _kept) {
      final old = _jobs.where((j) => stateOf(j.id) == JobState.finished && !identical(j, job)).firstOrNull;
      if (old == null) break;
      _jobs.remove(old);
    }
    _queue.add(job);
    await _keep();
    _notify();
    _pump();
    return true;
  }

  /// Stops a job; what is not done waits for [resume].
  Future<void> stop(String id) async {
    await _loaded;
    final j = job(id);
    if (j == null) return;
    _queue.remove(j);
    _only.remove(id);
    if (identical(_running, j)) {
      _stopping = true;
      _cancel?.cancel();
    }
    _notify();
    await _keep();
  }

  /// Goes on with what is not done: the steps that wait and those that failed.
  Future<void> resume(String id) async {
    await _loaded;
    final j = job(id);
    if (j == null || _closed) return;
    for (final s in j.steps) {
      if (s.state == JobStepState.failed) {
        s
          ..state = JobStepState.waiting
          ..problem = null;
      }
    }
    _only.remove(id);
    await _enqueue(j);
  }

  /// Runs step [step] of the job again; the other steps of a paused job stay as they are.
  Future<void> retry(String id, int step) async {
    await _loaded;
    final j = job(id);
    if (j == null || _closed || step < 0 || step >= j.steps.length) return;
    final s = j.steps[step];
    if (s.state == JobStepState.running || s.state == JobStepState.done || s.state == JobStepState.needsApproval) return;
    s
      ..state = JobStepState.waiting
      ..problem = null;
    final state = stateOf(id);
    if (state == JobState.running || state == JobState.queued) {
      _only[id]?.add(s);
    } else {
      (_only[id] ??= {}).add(s);
    }
    await _enqueue(j);
  }

  Future<void> _enqueue(StudyJob j) async {
    // (also while its stopped run has not come back yet: it then runs again after that)
    if (!_queue.contains(j) && (!identical(_running, j) || _stopping)) _queue.add(j);
    await _sift();
    await _keep();
    _notify();
    _pump();
  }

  /// The person approved the sessions step [step] proposed (the approval screen calls this after [StudyPlanner.approve]).
  Future<void> approved(String id, int step) async {
    await _loaded;
    final j = job(id);
    if (j == null || step < 0 || step >= j.steps.length || j.steps[step].state != JobStepState.needsApproval) return;
    j.steps[step].state = JobStepState.done;
    _notify();
    await _keep();
  }

  /// Takes back everything the job made, as far as it was not used since; what it had not done yet is left out.
  Future<JobUndo> undo(String id) async {
    await _loaded;
    final j = job(id);
    if (j == null) return const JobUndo(0, []);
    await _halt(j);
    var undone = 0;
    final left = <({String name, String why})>[];
    for (final s in j.steps.reversed.toList()) {
      final made = s.made;
      if (made == null) {
        if (s.state == JobStepState.waiting || s.state == JobStepState.failed) s.state = JobStepState.skipped;
        continue;
      }
      try {
        if (await makers.undo(made)) {
          undone++;
          s
            ..made = null
            ..state = JobStepState.skipped
            ..problem = tr('Undone.');
          await _keep();
        } else {
          left.add((name: stepName(s), why: tr('It was changed or used since, so it stays.')));
        }
      } catch (e) {
        left.add((name: stepName(s), why: userMessage(e)));
      }
    }
    await _keep();
    _notify();
    return JobUndo(undone, left.reversed.toList());
  }

  /// Takes the job off the list; what it made stays.
  Future<void> dismiss(String id) async {
    await _loaded;
    final j = job(id);
    if (j == null) return;
    await _halt(j);
    _jobs.remove(j);
    _notify();
    await _keep();
  }

  Future<void> _halt(StudyJob j) async {
    _queue.remove(j);
    _only.remove(j.id);
    if (identical(_running, j)) {
      _stopping = true;
      _cancel?.cancel();
      await _runOver?.future;
    }
  }

  /// Stops what runs and keeps the jobs; called when the app closes, before the services below close.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _gathering?.cancel();
    _queue.clear();
    _stopping = true;
    _cancel?.cancel();
    // (a maker that does not listen to the cancel does not hold up the closing)
    await _pumping?.timeout(const Duration(seconds: 1), onTimeout: () {});
    await _loaded;
    await _keep();
    _sealed = true;
  }

  void _pump() {
    if (_pumping != null || _closed || _queue.isEmpty) return;
    _pumping = () async {
      try {
        while (_queue.isNotEmpty && !_closed) {
          final j = _queue.removeAt(0);
          _running = j;
          _stopping = false;
          final over = _runOver = Completer<void>();
          try {
            await _run(j);
          } catch (e) {
            debugPrint('a job stopped: $e');
          } finally {
            _running = null;
            _step = null;
            _cancel = null;
            progress = '';
            over.complete();
          }
          _notify();
        }
      } finally {
        _pumping = null;
      }
    }();
  }

  Future<void> _run(StudyJob j) async {
    while (!_stopping && !_closed) {
      final only = _only[j.id];
      final step = j.steps.where((s) => s.state == JobStepState.waiting && (only == null || only.contains(s))).firstOrNull;
      if (step == null) break;
      await _runStep(j, step);
    }
    if (_stopping || _closed || !_jobs.contains(j)) return;
    _only.remove(j.id);
    if (!_queue.contains(j) && !j.steps.any((s) => s.state == JobStepState.waiting)) _finished.add(j);
  }

  Future<void> _runStep(StudyJob j, JobStep step) async {
    _step = step;
    final cancel = _cancel = AiCancel();
    step.state = JobStepState.running;
    progress = '';
    _notify();
    try {
      // (asked afresh: a note may be locked or gone since the job was made)
      var call = step.call;
      if (call.noteIds.isNotEmpty) {
        final ids = await makers.readable(call.noteIds);
        if (ids.length < call.noteIds.length) await _sift();
        if (ids.isEmpty) {
          step
            ..state = JobStepState.skipped
            ..problem = tr('A note it is about is locked or was deleted.');
          return;
        }
        call = step.call;
        if (ids.length < call.noteIds.length) call = MakerCall(kind: call.kind, noteIds: ids, count: call.count, minutes: call.minutes, title: call.title, day: call.day);
      }
      if (cancel.cancelled || _stopping) {
        step.state = JobStepState.waiting;
        return;
      }
      await _keep();
      final made = await makers.make(call, cancel: cancel, onProgress: (said) {
        progress = said;
        _notify();
      });
      // (made although it was stopped: it is there, so it can be undone)
      step
        ..made = made
        ..problem = null
        ..state = made.kind == MadeKind.sessions ? JobStepState.needsApproval : JobStepState.done;
      // (a note may have been locked while it was written)
      await _sift();
    } catch (e) {
      final ids = step.call.noteIds;
      final left = ids.isEmpty ? ids : await _readable(ids);
      if (left == null) {
        // (whether it was a lock is not known: nothing is guessed)
        step
          ..state = JobStepState.failed
          ..problem = tr('It could not be checked whether the notes are locked.');
      } else if (ids.isNotEmpty && left.isEmpty) {
        step
          ..state = JobStepState.skipped
          ..problem = tr('A note it is about is locked or was deleted.');
        await _sift();
      } else if (cancel.cancelled) {
        step.state = JobStepState.waiting;
      } else {
        step
          ..state = JobStepState.failed
          ..problem = userMessage(e);
      }
    } finally {
      _step = null;
      progress = '';
      await _keep();
      _notify();
    }
  }

  /// Those of [ids] that may be read; null when that cannot be seen.
  Future<Set<String>?> _readable(Set<String> ids) async {
    try {
      return await makers.readable(ids);
    } catch (e) {
      debugPrint('whether the notes of a job may be read could not be seen: $e');
      return null;
    }
  }

  void _noteChanged(String id) {
    if (_closed || _gathering != null) return;
    // (nothing is known of the kept jobs before they are read)
    if (_loadedAll && !_jobs.followedBy(_held).any((j) => j.noteIds.contains(id))) return;
    _gathering = Timer(gather, () {
      _gathering = null;
      unawaited(check());
    });
  }

  Future<void>? _checking;
  bool _checkAgain = false;

  /// Looks again whether the notes of the jobs may still be read (a lock, a deletion).
  Future<void> check() {
    if (_checking != null) {
      _checkAgain = true;
      return _checking!;
    }
    return _checking = () async {
      try {
        await _loaded;
        do {
          _checkAgain = false;
          if (_closed) return;
          if (await _sift()) {
            await _keep();
            _notify();
          }
        } while (_checkAgain);
      } finally {
        _checking = null;
      }
    }();
  }

  /// Takes what is locked or deleted out of the jobs, and lets in those that were held back; true when a word or a step changed.
  Future<bool> _sift() async {
    final held = [..._held];
    final ids = {for (final j in _jobs.followedBy(held)) ...j.noteIds};
    var gone = <String>{};
    if (ids.isNotEmpty) {
      final ok = await _readable(ids);
      if (ok == null) return false;
      gone = ids.difference(ok);
    }
    var changed = false;
    if (gone.isNotEmpty) {
      for (final j in _jobs.followedBy(held)) {
        changed = j.hide(gone) || changed;
      }
    }
    // (checked: they come before the jobs started since, which is the order they are stored in)
    final back = [for (final j in held) if (_held.remove(j)) j];
    if (back.isNotEmpty) {
      _jobs.insertAll(0, back);
      _notify();
    }
    if (gone.isEmpty) return false;
    // (nothing is left that the running step may be about: it is not written on)
    final running = _step;
    if (running != null && running.call.noteIds.isNotEmpty && gone.containsAll(running.call.noteIds)) _cancel?.cancel();
    return changed;
  }

  Future<void> _writes = Future<void>.value();

  /// Keeps the jobs; one write at a time, each with what is there when it is its turn.
  Future<void> _keep() {
    final store = settings;
    if (store == null || _sealed) return Future<void>.value();
    return _writes = _writes.then((_) async {
      if (_sealed) return;
      try {
        await store.set(settingsKey, jsonEncode([for (final j in _held.followedBy(_jobs)) j.toJson()]));
      } catch (e) {
        debugPrint('the jobs could not be kept: $e');
      }
    });
  }

  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(close());
    unawaited(_finished.close());
    super.dispose();
  }
}
