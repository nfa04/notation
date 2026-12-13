import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../data/settings_repository.dart';

/// The focus timer (Pomodoro style): stretches of work with short breaks, and a long break after a few. What it measures is time spent, not
/// recall: the minutes are kept per place (see [FocusPlace]) and the study plans read them as evidence of how long things take
/// (`StudyPlanner.speedOf`); the mastery measure (docs/mastery.md) never sees them.

/// How long the stretches and breaks are.
class FocusConfig {
  static const key = 'focus_config';

  final int focusMinutes, breakMinutes, longBreakMinutes;

  /// A long break comes after this many focus stretches.
  final int longEvery;

  const FocusConfig({this.focusMinutes = 25, this.breakMinutes = 5, this.longBreakMinutes = 15, this.longEvery = 4});

  FocusConfig copyWith({int? focusMinutes, int? breakMinutes, int? longBreakMinutes, int? longEvery}) => FocusConfig(
        focusMinutes: (focusMinutes ?? this.focusMinutes).clamp(1, 240),
        breakMinutes: (breakMinutes ?? this.breakMinutes).clamp(1, 120),
        longBreakMinutes: (longBreakMinutes ?? this.longBreakMinutes).clamp(1, 120),
        longEvery: (longEvery ?? this.longEvery).clamp(2, 12),
      );

  String toJson() => jsonEncode({'focus': focusMinutes, 'break': breakMinutes, 'long': longBreakMinutes, 'every': longEvery});

  static FocusConfig fromJson(String? text) {
    if (text == null) return const FocusConfig();
    try {
      final j = jsonDecode(text);
      if (j is! Map) return const FocusConfig();
      int n(String k) => j[k] is num ? (j[k] as num).toInt() : 0;
      const d = FocusConfig();
      return d.copyWith(
        focusMinutes: n('focus') == 0 ? null : n('focus'),
        breakMinutes: n('break') == 0 ? null : n('break'),
        longBreakMinutes: n('long') == 0 ? null : n('long'),
        longEvery: n('every') == 0 ? null : n('every'),
      );
    } on FormatException {
      return const FocusConfig();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is FocusConfig && other.focusMinutes == focusMinutes && other.breakMinutes == breakMinutes && other.longBreakMinutes == longBreakMinutes && other.longEvery == longEvery;

  @override
  int get hashCode => Object.hash(focusMinutes, breakMinutes, longBreakMinutes, longEvery);
}

/// What a stretch of focus was for: a note (and the page, when known), the folder of a course, and, when it was started from a study plan,
/// the plan, its unit and the session.
class FocusPlace {
  final String? noteId;
  final int? page;
  final String? folderId;
  final String? planId, unitId, sessionKey;

  const FocusPlace({this.noteId, this.page, this.folderId, this.planId, this.unitId, this.sessionKey});

  bool get isNone => noteId == null && folderId == null && planId == null;

  Map<String, Object?> toJson() => {'n': ?noteId, 'p': ?page, 'f': ?folderId, 'pl': ?planId, 'u': ?unitId, 'k': ?sessionKey};

  static FocusPlace fromJson(Map j) {
    String? text(Object? v) => v is String ? v : null;
    return FocusPlace(noteId: text(j['n']), page: j['p'] is num ? (j['p'] as num).toInt() : null, folderId: text(j['f']), planId: text(j['pl']), unitId: text(j['u']), sessionKey: text(j['k']));
  }
}

/// One stretch of focus, as it was kept: when it began, how many minutes it lasted, where, and whether it ran to its end.
class FocusEntry {
  final String id;
  final DateTime start;
  final int minutes;
  final FocusPlace place;
  final bool completed;

  const FocusEntry({required this.id, required this.start, required this.minutes, this.place = const FocusPlace(), required this.completed});

  Map<String, Object?> toJson() => {'s': start.millisecondsSinceEpoch, 'm': minutes, 'c': completed ? 1 : 0, ...place.toJson()};

  static FocusEntry? fromJson(String id, Object? j) {
    if (j is! Map || j['s'] is! num || j['m'] is! num) return null;
    return FocusEntry(
      id: id,
      start: DateTime.fromMillisecondsSinceEpoch((j['s'] as num).toInt()),
      minutes: (j['m'] as num).toInt(),
      place: FocusPlace.fromJson(j),
      completed: j['c'] == 1,
    );
  }
}

/// The stretches of focus, kept in the settings as `focus:<id>`, one key each (so that two devices never overwrite each other and they
/// are synced like the study plans).
class FocusRepository extends ChangeNotifier {
  static const keyPrefix = 'focus:';

  final SettingsRepository settings;
  StreamSubscription<String>? _sync;

  FocusRepository(this.settings) {
    _sync = settings.changedBySync.listen((key) {
      if (key.startsWith(keyPrefix)) unawaited(load());
    });
  }

  List<FocusEntry> _entries = const [];

  /// Every kept stretch, the latest first.
  List<FocusEntry> get entries => _entries;

  Future<void> load() async {
    final all = await settings.allWhere((k) => k.startsWith(keyPrefix));
    final out = <FocusEntry>[];
    for (final e in all.entries) {
      try {
        final f = FocusEntry.fromJson(e.key.substring(keyPrefix.length), jsonDecode(e.value.value));
        if (f != null) out.add(f);
      } on FormatException {
        // (a broken line is left out)
      }
    }
    out.sort((a, b) => b.start.compareTo(a.start));
    _entries = out;
    notifyListeners();
  }

  Future<void> add(FocusEntry e) async {
    await settings.set('$keyPrefix${e.id}', jsonEncode(e.toJson()));
    _entries = [..._entries, e]..sort((a, b) => b.start.compareTo(a.start));
    notifyListeners();
  }

  /// The minutes of focus that began on the day of [day].
  int minutesOn(DateTime day) {
    var n = 0;
    for (final e in _entries) {
      if (e.start.year == day.year && e.start.month == day.month && e.start.day == day.day) n += e.minutes;
    }
    return n;
  }

  /// The minutes of the [days] days that end with [last], the oldest first.
  List<int> week(DateTime last, {int days = 7}) => [for (var i = days - 1; i >= 0; i--) minutesOn(DateTime(last.year, last.month, last.day - i))];

  /// The minutes spent on a note (all pages, or only [page] when it is given and the stretch named one).
  int minutesForNote(String noteId, {int? page}) {
    var n = 0;
    for (final e in _entries) {
      if (e.place.noteId != noteId) continue;
      if (page != null && e.place.page != null && e.place.page != page) continue;
      n += e.minutes;
    }
    return n;
  }

  /// The minutes spent in the session [sessionKey] of plan [planId].
  int minutesForSession(String planId, String sessionKey) {
    var n = 0;
    for (final e in _entries) {
      if (e.place.planId == planId && e.place.sessionKey == sessionKey) n += e.minutes;
    }
    return n;
  }

  /// The minutes spent on a unit of a plan.
  int minutesForUnit(String planId, String unitId) {
    var n = 0;
    for (final e in _entries) {
      if (e.place.planId == planId && e.place.unitId == unitId) n += e.minutes;
    }
    return n;
  }

  @override
  void dispose() {
    _sync?.cancel();
    super.dispose();
  }
}

enum FocusPhase { idle, focus, shortBreak, longBreak }

/// What ended: a stretch of focus (a break follows) or a break.
class FocusPhaseEnd {
  final FocusPhase ended;

  /// The break that begins now (idle when a break ended).
  final FocusPhase next;
  const FocusPhaseEnd(this.ended, this.next);
}

/// The state machine of the timer: focus, a break (long after every [FocusConfig.longEvery]-th stretch), pause and resume, abandoning.
/// It reads the time from [clock] and moves on when [tick] is called, so that a test drives it with a fake clock. A stretch that is
/// ended (to its end, or abandoned after at least a minute) is handed to [onLog].
class FocusTimer extends ChangeNotifier {
  final DateTime Function() clock;
  FocusConfig config;

  /// A stretch of focus was over (to its end or abandoned).
  void Function(FocusEntry entry)? onLog;

  /// A phase ran to its end.
  void Function(FocusPhaseEnd end)? onPhaseEnd;

  FocusTimer({DateTime Function()? clock, this.config = const FocusConfig()}) : clock = clock ?? DateTime.now;

  /// After this long without a timer the count towards the long break begins again.
  static const _forgetAfter = Duration(hours: 2);

  FocusPhase _phase = FocusPhase.idle;
  bool _paused = false;
  FocusPlace _place = const FocusPlace();
  DateTime? _began, _end, _lastEnd;
  Duration _left = Duration.zero, _length = Duration.zero;
  int _done = 0;
  int _seq = 0;

  FocusPhase get phase => _phase;
  bool get running => _phase != FocusPhase.idle;
  bool get paused => _paused;
  FocusPlace get place => _place;

  /// How many stretches of focus ran to their end since the last long break.
  int get completedInRound => _done;

  /// The length of the phase that goes on.
  Duration get length => _length;

  Duration get remaining {
    if (!running) return Duration.zero;
    if (_paused) return _left;
    final r = _end!.difference(clock());
    return r.isNegative ? Duration.zero : r;
  }

  /// Begins a stretch of focus for [place].
  void start([FocusPlace place = const FocusPlace()]) {
    if (running) return;
    final now = clock();
    if (_lastEnd != null && now.difference(_lastEnd!) > _forgetAfter) _done = 0;
    _place = place;
    _begin(FocusPhase.focus, Duration(minutes: config.focusMinutes));
  }

  void _begin(FocusPhase phase, Duration length, {DateTime? at}) {
    final now = at ?? clock();
    _phase = phase;
    _paused = false;
    _length = length;
    _began = now;
    _end = now.add(length);
    _left = length;
    notifyListeners();
  }

  void pause() {
    if (!running || _paused) return;
    _left = remaining;
    _paused = true;
    notifyListeners();
  }

  void resume() {
    if (!running || !_paused) return;
    _end = clock().add(_left);
    _paused = false;
    notifyListeners();
  }

  /// Moves on when the phase is over; called every second or so while it runs.
  void tick() {
    if (!running || _paused) return;
    if (clock().isBefore(_end!)) return;
    _finish();
  }

  /// Ends the phase. [quiet]: it ended while the app was closed, so the next phase begins when this one ended and nobody is told.
  void _finish({bool quiet = false}) {
    final ended = _phase;
    final at = quiet ? _end : null;
    if (ended == FocusPhase.focus) {
      _log(completed: true, minutes: _length.inMinutes);
      _done++;
      final long = _done >= config.longEvery;
      if (long) _done = 0;
      final next = long ? FocusPhase.longBreak : FocusPhase.shortBreak;
      _begin(next, Duration(minutes: long ? config.longBreakMinutes : config.breakMinutes), at: at);
      if (!quiet) onPhaseEnd?.call(FocusPhaseEnd(ended, next));
    } else {
      _idle(at: at);
      if (!quiet) onPhaseEnd?.call(FocusPhaseEnd(ended, FocusPhase.idle));
    }
  }

  /// What is needed to go on after a restart (see [restore]); null when nothing runs.
  Map<String, Object?>? toState() => !running
      ? null
      : {
          'phase': _phase.name,
          'began': _began!.millisecondsSinceEpoch,
          'end': _end!.millisecondsSinceEpoch,
          'paused': _paused,
          'left': _left.inMilliseconds,
          'length': _length.inMilliseconds,
          'done': _done,
          if (_lastEnd != null) 'lastEnd': _lastEnd!.millisecondsSinceEpoch,
          'place': _place.toJson(),
        };

  /// Takes up the state of [toState] again. Phases that ended in the meantime are logged as they would have been (a stretch that ran to
  /// its end counts completely) and left quietly: no sound for what is over.
  void restore(Object? state) {
    if (running || state is! Map) return;
    final phase = FocusPhase.values.where((p) => p.name == state['phase']).firstOrNull;
    if (phase == null || phase == FocusPhase.idle || state['began'] is! num || state['end'] is! num || state['length'] is! num) return;
    DateTime at(num ms) => DateTime.fromMillisecondsSinceEpoch(ms.toInt());
    _phase = phase;
    _began = at(state['began'] as num);
    _end = at(state['end'] as num);
    _length = Duration(milliseconds: (state['length'] as num).toInt());
    _paused = state['paused'] == true;
    _left = Duration(milliseconds: state['left'] is num ? (state['left'] as num).toInt() : 0);
    _done = state['done'] is num ? (state['done'] as num).toInt() : 0;
    _lastEnd = state['lastEnd'] is num ? at(state['lastEnd'] as num) : null;
    final p = state['place'];
    _place = p is Map ? FocusPlace.fromJson(p) : const FocusPlace();
    while (running && !_paused && !clock().isBefore(_end!)) {
      _finish(quiet: true);
    }
    notifyListeners();
  }

  void _idle({DateTime? at}) {
    _lastEnd = at ?? clock();
    _phase = FocusPhase.idle;
    _paused = false;
    _began = _end = null;
    _left = _length = Duration.zero;
    notifyListeners();
  }

  /// Stops the timer. A stretch of focus that is stopped keeps the whole minutes it lasted (and is marked as not completed).
  void stop() {
    if (!running) return;
    if (_phase == FocusPhase.focus) {
      final spent = _length - remaining;
      _log(completed: false, minutes: spent.inMinutes);
    }
    _idle();
  }

  /// Ends the break that goes on and begins the next stretch of focus for the same place.
  void skipBreak() {
    if (_phase != FocusPhase.shortBreak && _phase != FocusPhase.longBreak) return;
    final place = _place;
    _idle();
    start(place);
  }

  void _log({required bool completed, required int minutes}) {
    if (minutes < 1) return;
    onLog?.call(FocusEntry(id: _entryId(), start: _began!, minutes: minutes, place: _place, completed: completed));
  }

  String _entryId() => '${clock().millisecondsSinceEpoch.toRadixString(36)}-${(_seq++).toRadixString(36)}${math.Random().nextInt(1 << 30).toRadixString(36)}';
}

/// The timer with the log and a one-second heartbeat while it runs; made once in `main`.
class FocusService extends ChangeNotifier {
  final SettingsRepository settings;
  final FocusRepository log;
  final FocusTimer timer;
  Timer? _beat;

  /// Tells the person that a phase ended (a sound, a notification, a banner); set by the app.
  void Function(FocusPhaseEnd end)? announce;

  FocusService(this.settings, {FocusRepository? log, FocusTimer? timer, Duration beat = const Duration(seconds: 1)})
      : log = log ?? FocusRepository(settings),
        timer = timer ?? FocusTimer(),
        _beatEvery = beat {
    this.timer.onLog = (e) => unawaited(this.log.add(e));
    this.timer.onPhaseEnd = (e) => announce?.call(e);
    this.timer.addListener(_changed);
  }

  final Duration _beatEvery;

  FocusConfig get config => timer.config;

  /// Where the running timer is kept (on this device only: it is not in the synced keys).
  static const runningKey = 'focus_running';
  String? _saved;

  Future<void> load() async {
    timer.config = FocusConfig.fromJson(await settings.get(FocusConfig.key));
    await log.load();
    final saved = await settings.get(runningKey);
    if (saved != null && saved.isNotEmpty && !timer.running) {
      try {
        timer.restore(jsonDecode(saved));
      } on FormatException {
        // (a broken line: nothing runs)
      }
    }
    notifyListeners();
  }

  Future<void> setConfig(FocusConfig c) async {
    timer.config = c;
    await settings.set(FocusConfig.key, c.toJson());
    notifyListeners();
  }

  void start([FocusPlace place = const FocusPlace()]) => timer.start(place);

  void _save() {
    final state = timer.toState();
    final text = state == null ? '' : jsonEncode(state);
    if (text == _saved) return;
    _saved = text;
    unawaited(settings.set(runningKey, text));
  }

  void _changed() {
    _save();
    if (timer.running) {
      _beat ??= Timer.periodic(_beatEvery, (_) {
        timer.tick();
        notifyListeners();
      });
    } else {
      _beat?.cancel();
      _beat = null;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _beat?.cancel();
    timer.removeListener(_changed);
    timer.dispose();
    log.dispose();
    super.dispose();
  }
}
